#!/usr/bin/env python3
"""Git tools for the orch gateway: browse, search and commit to the bare repositories on this host directly,
without a shell round trip. The repositories are the ones the company Git host serves.

Settings in /etc/orch/config.json: repo_roots ["/srv/git/repos"] (required; each holds <owner>/<name>.git),
repo_user "git" (git runs as this user when the gateway is root; "" = as the gateway itself),
repo_author_email "orch@localhost", repo_commit_protected ["main", "master"] (branches repo_commit refuses:
those take reviewed merges only; [] = none).
"""
import asyncio, os, shutil, tempfile
from pathlib import Path


def register(mcp, cfg: dict, audit, who):
    roots = [Path(p) for p in cfg.get("repo_roots", [])]
    user = cfg.get("repo_user", "git")
    email = cfg.get("repo_author_email", "orch@localhost")
    cap = int(cfg.get("max_return_chars", 20000))
    protected = {str(b).lower() for b in cfg.get("repo_commit_protected", ["main", "master"])}
    as_user = ["runuser", "-u", user, "--"] if user and hasattr(os, "geteuid") and os.geteuid() == 0 else []
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": tempfile.gettempdir()}

    def find(repo: str) -> Path:
        """Path of '<owner>/<name>'. Only names found by scanning the roots are accepted."""
        known = {f"{d.parent.name}/{d.name[:-4]}": d for r in roots if r.is_dir() for d in r.glob("*/*.git")}
        key = repo.strip().strip("/").removesuffix(".git")
        if key not in known:
            raise ValueError(f"no repository {repo!r}; known: {sorted(known)}")
        return known[key]

    def ref_ok(ref: str) -> str:
        ref = ref.strip() or "HEAD"
        if ref.startswith("-") or any(c in ref for c in " \t\n:"):
            raise ValueError(f"bad ref {ref!r}")
        return ref

    def trusted() -> list[str]:
        """Git trusts only the served repositories, never every folder on the host."""
        return [x for r in roots if r.is_dir() for d in sorted(r.glob("*/*.git")) for x in ("-c", f"safe.directory={d}")]

    async def git(*args, timeout: int = 60) -> tuple[int, bytes]:
        p = await asyncio.create_subprocess_exec(
            *as_user, "git", *trusted(), *args, env=env, cwd="/", stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        try:
            out, _ = await asyncio.wait_for(p.communicate(), timeout)
        except asyncio.TimeoutError:
            p.kill()
            return 124, b"git: timed out"
        return p.returncode, out

    def text(out: bytes, offset: int = 0) -> dict:
        s = out.decode("utf-8", "replace")
        part = s[offset:offset + cap]
        more = offset + len(part) < len(s)
        return {"text": part, **({"truncated": True, "next_offset": offset + len(part), "total_chars": len(s)} if more else {})}

    @mcp.tool()
    async def repos() -> list:
        """List the Git repositories on the company Git host with default branch and latest commit. Use the
        repo_* tools to read code; they are much faster than run()."""
        audit("repos")
        rows = []
        for r in roots:
            for d in sorted(r.glob("*/*.git")) if r.is_dir() else []:
                _, head = await git("--git-dir", str(d), "symbolic-ref", "--short", "HEAD")
                _, last = await git("--git-dir", str(d), "log", "-1", "--date=short", "--format=%h %ad %s")
                rows.append({"repo": f"{d.parent.name}/{d.name[:-4]}", "default_branch": head.decode().strip(),
                             "last_commit": last.decode("utf-8", "replace").strip()[:160]})
        return rows

    @mcp.tool()
    async def repo_branches(repo: str) -> dict:
        """Branches and tags of a repository, newest first."""
        audit("repo_branches", repo=repo)
        _, out = await git("--git-dir", str(find(repo)), "for-each-ref", "--sort=-committerdate",
                           "--format=%(refname:short) %(objectname:short) %(committerdate:short) %(subject)",
                           "refs/heads", "refs/tags")
        return text(out)

    @mcp.tool()
    async def repo_tree(repo: str, path: str = "", ref: str = "", recursive: bool = False, offset: int = 0) -> dict:
        """List a folder of a repository at a ref (branch, tag or commit; default: the default branch).
        Each line: type, size, path. recursive=True lists everything below the folder."""
        audit("repo_tree", repo=repo, path=path, ref=ref)
        code, out = await git("--git-dir", str(find(repo)), "ls-tree", *(["-r"] if recursive else []),
                              "--format=%(objecttype) %(objectsize) %(path)", f"{ref_ok(ref)}:{path.strip('/')}")
        return text(out, offset) if code == 0 else {"error": out.decode("utf-8", "replace")[:500]}

    @mcp.tool()
    async def repo_file(repo: str, path: str, ref: str = "", offset: int = 0, max_bytes: int = 60000) -> dict:
        """Read a file of a repository at a ref (up to 200000 bytes per call, from byte `offset`)."""
        audit("repo_file", repo=repo, path=path, ref=ref)
        code, out = await git("--git-dir", str(find(repo)), "cat-file", "blob", f"{ref_ok(ref)}:{path.strip('/')}")
        if code != 0:
            return {"error": out.decode("utf-8", "replace")[:500]}
        return {"path": path, "size": len(out),
                "content": out[offset:offset + min(int(max_bytes), 200000)].decode("utf-8", "replace")}

    @mcp.tool()
    async def repo_search(repo: str, query: str, path: str = "", ref: str = "", regex: bool = False,
                          ignore_case: bool = True, max_results: int = 100) -> dict:
        """Search the code of a repository at a ref. Returns `path:line:text` lines. query is plain text unless
        regex=True (extended regex). path limits the search to a folder or a pattern such as `*.py`."""
        audit("repo_search", repo=repo, query=query[:200], path=path, ref=ref)
        if not query or len(query) > 300:
            return {"error": "query must be 1 to 300 characters"}
        r = ref_ok(ref)
        code, out = await git("--git-dir", str(find(repo)), "grep", "-n", "-I", "-E" if regex else "-F",
                              *(["-i"] if ignore_case else []), "-e", query, r, *(["--", path] if path else []), timeout=45)
        if code not in (0, 1):
            return {"error": out.decode("utf-8", "replace")[:500]}
        lines = [ln[len(r) + 1:][:300] for ln in out.decode("utf-8", "replace").splitlines()]
        n = min(int(max_results), 500)
        return {"matches": len(lines), "lines": lines[:n], **({"truncated": True} if len(lines) > n else {})}

    @mcp.tool()
    async def repo_log(repo: str, ref: str = "", path: str = "", limit: int = 30) -> dict:
        """Commit history of a repository (optionally of one file or folder): hash, date, author, subject."""
        audit("repo_log", repo=repo, ref=ref, path=path)
        code, out = await git("--git-dir", str(find(repo)), "log", "-n", str(min(int(limit), 300)), "--date=short",
                              "--format=%h %ad %an: %s", ref_ok(ref), *(["--", path] if path else []))
        return text(out) if code == 0 else {"error": out.decode("utf-8", "replace")[:500]}

    @mcp.tool()
    async def repo_show(repo: str, commit: str, path: str = "", offset: int = 0) -> dict:
        """One commit: message, changed files and the diff (optionally only for `path`). To compare two refs pass
        `a..b` as commit. Long diffs are cut; continue with next_offset."""
        audit("repo_show", repo=repo, commit=commit, path=path)
        c = ref_ok(commit)
        verb = ["diff", "--stat", "--patch"] if ".." in c else ["show", "--stat", "--patch", "--format=fuller"]
        code, out = await git("--git-dir", str(find(repo)), *verb, c, *(["--", path] if path else []))
        return text(out, offset) if code == 0 else {"error": out.decode("utf-8", "replace")[:500]}

    @mcp.tool()
    async def repo_commit(repo: str, branch: str, message: str, files: dict = {}, delete: list = []) -> dict:
        """Commit to a repository and push, in one step. files: {path: full new text content}; delete: [paths].
        The branch is created from the default branch if it does not exist. For large changes, builds or tests,
        clone the repository with run() instead. Returns the new commit hash."""
        bare = find(repo)
        audit("repo_commit", repo=repo, branch=branch, files=sorted(files), delete=list(delete), message=message[:200])
        if branch.startswith("-") or (await git("check-ref-format", "--branch", branch))[0] != 0:
            return {"error": f"bad branch name {branch!r}"}
        _, head = await git("--git-dir", str(bare), "symbolic-ref", "--short", "HEAD")
        if branch.lower() in protected | {head.decode("utf-8", "replace").strip().lower()}:
            return {"error": f"{branch!r} takes reviewed merges only; commit to another branch (for example staging)"}
        if not message.strip() or not (files or delete):
            return {"error": "a message and at least one file or deletion are required"}
        tmp = Path(tempfile.mkdtemp(prefix="orch-commit-"))
        try:
            if as_user:
                shutil.chown(tmp, user)
            work = tmp / "w"
            exists = (await git("--git-dir", str(bare), "rev-parse", "--verify", "-q", f"refs/heads/{branch}"))[0] == 0
            code, out = await git("clone", "-q", "--depth", "1", *(["--branch", branch] if exists else []),
                                  f"file://{bare}", str(work), timeout=300)
            if code == 0 and not exists:
                code, out = await git("-C", str(work), "checkout", "-q", "-b", branch)
            if code != 0:
                return {"error": out.decode("utf-8", "replace")[:800]}
            root = work.resolve()
            for rel, content in files.items():
                target = (root / rel.strip("/")).resolve()
                if root not in target.parents or ".git" in Path(rel).parts:
                    return {"error": f"bad path {rel!r}"}
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(content, encoding="utf-8", newline="")
            for rel in delete:
                target = (root / str(rel).strip("/")).resolve()
                if root not in target.parents or ".git" in Path(str(rel)).parts:
                    return {"error": f"bad path {rel!r}"}
                if target.is_dir():
                    shutil.rmtree(target)
                else:
                    target.unlink(missing_ok=True)
            await git("-C", str(work), "add", "-A")
            if (await git("-C", str(work), "diff", "--cached", "--quiet"))[0] == 0:
                return {"error": "nothing changed: the files already have this content"}
            code, out = await git("-C", str(work), "-c", f"user.name=ChatGPT orchestrator ({who()})",
                                  "-c", f"user.email={email}", "commit", "-q", "-m", message)
            if code == 0:
                code, out = await git("-C", str(work), "push", "-q", "origin", f"HEAD:refs/heads/{branch}", timeout=300)
            if code != 0:
                return {"error": out.decode("utf-8", "replace")[:800]}
            _, sha = await git("-C", str(work), "rev-parse", "HEAD")
            _, stat = await git("-C", str(work), "show", "--stat", "--format=", "HEAD")
            return {"repo": repo, "branch": branch, "commit": sha.decode().strip(), "created_branch": not exists,
                    "changes": stat.decode("utf-8", "replace")[:2000]}
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
