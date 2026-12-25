"""Private Git host helper.
Credentials: forgejo.env, forgejo-agents-ssh and forgejo-known_hosts in the folder of the gitCredentialsFile setting.
Credentials: the folder holding the file named by the `gitCredentialsFile` setting (agents token), plus forgejo-agents-ssh (shared key) and forgejo-known_hosts beside it. See docs/SETTINGS.md.
Pushes go over SSH straight to the origin (Cloudflare caps HTTPS bodies at 100 MB). Nothing here prints a secret.

    python sf-git.py push  <repo dir> <org/repo> [--all] [--tags] [--set-upstream]   # creates the repo on first push (private)
    python sf-git.py clone <org/repo> <dest dir>
    python sf-git.py api   <METHOD> </api/v1/path> [json body]                        # e.g. api GET /api/v1/orgs/<org>/repos
    python sf-git.py env                                                              # prints the GIT_SSH_COMMAND to export for manual git use
"""
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

CNW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
TCPDRIP = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tcpdrip.py").replace("\\", "/")


def required_setting(name):
    script_dir = os.path.dirname(os.path.abspath(__file__))
    if script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    from aia_settings import get_setting
    value = get_setting(name)
    if not value:
        print("%s is required; see docs/SETTINGS.md" % name, file=sys.stderr)
        raise SystemExit(2)
    return value


def host_url():
    return required_setting("gitHostUrl").rstrip("/")


def ssh_url(target):
    return required_setting("gitSshUrlTemplate") % target


def credentials_dir():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    if script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    from aia_settings import get_setting
    credentials_file = get_setting("gitCredentialsFile")
    if not credentials_file:
        print("gitCredentialsFile is required; see docs/SETTINGS.md", file=sys.stderr)
        raise SystemExit(2)
    return os.path.dirname(os.path.abspath(os.path.expanduser(os.path.expandvars(credentials_file))))


def ssh_proxy_host():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    if script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    from aia_settings import get_setting
    proxy_host = get_setting("gitSshProxyHost")
    if not proxy_host:
        print("gitSshProxyHost is required; see docs/SETTINGS.md", file=sys.stderr)
        raise SystemExit(2)
    return proxy_host


def load_env(path):
    env = {}
    for line in open(path, encoding="utf-8"):
        m = re.match(r"^([A-Z0-9_]+)=(.*)$", line.strip())
        if m:
            env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


def ssh_command():
    keys = credentials_dir()
    k = keys.replace("\\", "/")
    py = sys.executable.replace("\\", "/")
    return ('ssh -i "%s/forgejo-agents-ssh" -o UserKnownHostsFile="%s/forgejo-known_hosts" -o StrictHostKeyChecking=yes '
            '-o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=40 '
            '-o ProxyCommand="%s -I %s %s 2200 1150"' % (k, k, py, TCPDRIP, ssh_proxy_host()))


def git(args, repo=None, timeout=3600):
    cmd = ["git"] + (["-C", repo] if repo else []) + args
    e = dict(os.environ, GIT_SSH_COMMAND=ssh_command(), GIT_TERMINAL_PROMPT="0")
    r = subprocess.run(cmd, capture_output=True, text=True, env=e, creationflags=CNW, timeout=timeout)
    return r.returncode, (r.stdout + r.stderr)[-3000:]


def https_env():
    """HTTPS auth for git without the token on a command line: GIT_ASKPASS answers both prompts from env vars."""
    import tempfile
    env = load_env(os.path.join(credentials_dir(), "forgejo.env"))
    askpass = os.path.join(tempfile.gettempdir(), "sf-askpass-%d.cmd" % os.getpid())
    with open(askpass, "w", encoding="ascii", newline="\r\n") as f:
        f.write("@echo off\r\necho %1 | findstr /i username >nul && (echo %SF_GIT_USER%) || (echo %SF_GIT_TOKEN%)\r\n")
    return dict(os.environ, GIT_ASKPASS=askpass, SF_GIT_USER=env["FORGEJO_AGENTS_USER"], SF_GIT_TOKEN=env["FORGEJO_AGENTS_TOKEN"],
                GIT_TERMINAL_PROMPT="0"), askpass


def git_https(args, repo, env, timeout=3600):
    r = subprocess.run(["git", "-C", repo] + args, capture_output=True, text=True, env=env, creationflags=CNW, timeout=timeout)
    return r.returncode, (r.stdout + r.stderr).replace(env["SF_GIT_TOKEN"], "<token>")[-3000:]


def incr_bytes(repo, old, new):
    """On-disk size of the objects reachable from `new` but not from `old` (or from nothing)."""
    rng = ("%s..%s" % (old, new)) if old else new
    lst = subprocess.run(["git", "-C", repo, "rev-list", "--objects", rng], capture_output=True, text=True, creationflags=CNW).stdout
    ids = "\n".join(l.split(" ")[0] for l in lst.splitlines() if l.strip())
    sizes = subprocess.run(["git", "-C", repo, "cat-file", "--batch-check=%(objectsize:disk)"], input=ids, capture_output=True, text=True, creationflags=CNW).stdout
    return sum(int(x) for x in sizes.split() if x.isdigit())


def push_chunked(repo, target, max_mb):
    url = "%s/%s.git" % (host_url(), target)
    env, askpass = https_env()
    limit = max_mb * 1024 * 1024
    try:
        rc, out = git(["remote", "get-url", "origin"], repo)
        if rc != 0:
            git(["remote", "add", "origin", url], repo)
        else:
            git(["remote", "set-url", "origin", url], repo)
        branches = [b.strip().lstrip("* ").strip() for b in subprocess.run(["git", "-C", repo, "branch", "--format=%(refname:short)"], capture_output=True, text=True, creationflags=CNW).stdout.splitlines() if b.strip()]
        pushed_total = 0
        for br in branches:
            remote = subprocess.run(["git", "-C", repo, "ls-remote", "origin", "refs/heads/" + br], capture_output=True, text=True, env=env, creationflags=CNW).stdout.split()
            last = remote[0] if remote else None
            commits = subprocess.run(["git", "-C", repo, "rev-list", "--reverse", "--first-parent", ("%s..%s" % (last, br)) if last else br], capture_output=True, text=True, creationflags=CNW).stdout.split()
            if not commits:
                print("%s: up to date" % br); continue
            # grow a slice until its increment would exceed the limit, then push the previous commit
            i, prev = 0, None
            while i < len(commits):
                lo, hi, best = i, len(commits) - 1, None
                # binary search the furthest commit whose increment from `last` fits
                while lo <= hi:
                    mid = (lo + hi) // 2
                    if incr_bytes(repo, last, commits[mid]) <= limit:
                        best, lo = mid, mid + 1
                    else:
                        hi = mid - 1
                if best is None:
                    best = i  # a single commit over the limit: push it alone and hope (LFS later)
                c = commits[best]
                rc, out = git_https(["push", "origin", "%s:refs/heads/%s" % (c, br)], repo, env)
                print("%s: pushed up to %s (%d/%d) rc=%d" % (br, c[:10], best + 1, len(commits), rc), flush=True)
                if rc != 0:
                    print(out); return rc
                last, i = c, best + 1
        rc, out = git_https(["push", "origin", "--all"], repo, env); print(out[-800:])
        if rc != 0:
            return rc
        rc, out = git_https(["push", "origin", "--tags"], repo, env); print(out[-800:])
        return rc
    finally:
        try:
            os.remove(askpass)
        except OSError:
            pass


def api(method, path, body=None):
    env = load_env(os.path.join(KEYS, "forgejo.env"))
    req = urllib.request.Request(host_url() + path, data=json.dumps(body).encode() if body is not None else None, method=method,
                                 headers={"Authorization": "token " + env["FORGEJO_AGENTS_TOKEN"], "Content-Type": "application/json",
                                          "User-Agent": "Mozilla/5.0 (sf-git helper)"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:500].decode(errors="replace")


def ci_log_args(args):
    """Check the ci-log arguments: list|steps|show, org/repo, then a task number or 'latest'. Anything else stops here,
    because the three values end up in a command the server runs."""
    args = [a for a in args if a != "--full"]
    if len(args) < 2:
        raise SystemExit("usage: sf-git.py ci-log list|steps|show <org/repo> [task-id|latest] [--full]")
    sub, target, task = args[0], args[1], args[2] if len(args) > 2 else "latest"
    if sub not in ("list", "steps", "show"):
        raise SystemExit("ci-log: the first word must be list, steps or show")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*", target) or ".." in target:
        raise SystemExit("ci-log: the repository must look like org/repo")
    if not re.fullmatch(r"latest|[0-9]{1,12}", task):
        raise SystemExit("ci-log: the task must be a number or 'latest'")
    return sub, target, task


def main():
    if len(sys.argv) < 2:
        print(__doc__); return 2
    cmd = sys.argv[1]
    if cmd == "env":
        print("GIT_SSH_COMMAND=" + ssh_command()); return 0
    if cmd == "push":
        repo, target, flags = sys.argv[2], sys.argv[3], sys.argv[4:]
        url = ssh_url(target)
        rc, out = git(["remote", "get-url", "origin"], repo)
        if rc != 0:
            git(["remote", "add", "origin", url], repo)
        elif out.strip() != url:
            git(["remote", "set-url", "origin", url], repo)
        base = ["push"] + (["-u"] if "--set-upstream" in flags else []) + ["origin"]
        runs = []
        if "--all" in flags:
            runs.append(base + ["--all"])
        if "--tags" in flags:
            runs.append(["push", "origin", "--tags"])  # git refuses --all together with --tags
        if not runs:
            runs.append(base + ["HEAD"])
        rc = 0
        for args in runs:
            rc, out = git(args, repo)
            print(out)
            if rc != 0:
                break
        return rc
    if cmd == "push-chunked":
        # Big histories: the WireGuard drip path moves ~3 KB/s and Cloudflare caps one HTTPS request at 100 MB, so push the
        # history over HTTPS in slices of at most --max-mb, each a fast-forward of the branch, then the remaining refs and tags.
        repo, target = sys.argv[2], sys.argv[3]
        max_mb = int(sys.argv[sys.argv.index("--max-mb") + 1]) if "--max-mb" in sys.argv else 80
        return push_chunked(repo, target, max_mb)
    if cmd == "ci-log":
        # Forgejo 15 has no API for job logs; the server exposes a restricted ssh account `ci-logs` (WireGuard only, agents key)
        # whose only command reads Forgejo's log storage: ci-log list|steps|show <org/repo> [task-id|latest]
        sub, target, task = ci_log_args(sys.argv[2:])
        k = KEYS.replace("\\", "/")
        host = ssh_proxy_host()
        # An argument list, never a shell line: nothing the caller types is read by a shell on this machine.
        argv = ["ssh", "-i", k + "/forgejo-agents-ssh", "-o", 'UserKnownHostsFile="%s/forgejo-known_hosts"' % k,
                "-o", "StrictHostKeyChecking=yes", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=40",
                "-o", 'ProxyCommand="%s" -I "%s" %s 22 1150' % (sys.executable.replace("\\", "/"), TCPDRIP, host),
                "ci-logs@" + host, "ci-log", sub, target, task]
        r = subprocess.run(argv, capture_output=True, text=True, encoding="utf-8", errors="replace", creationflags=CNW, timeout=300)
        out = r.stdout or ""
        if sub == "show" and "--full" not in sys.argv:
            lines = [l for l in out.splitlines() if "Updating files:" not in l]
            out = "\n".join(lines[-200:])
        print(out + (("\n" + r.stderr[-800:]) if r.returncode else ""))
        return r.returncode
    if cmd == "clone":
        rc, out = git(["clone", ssh_url(sys.argv[2]), sys.argv[3]])
        print(out); return rc
    if cmd == "api":
        status, data = api(sys.argv[2], sys.argv[3], json.loads(sys.argv[4]) if len(sys.argv) > 4 else None)
        print(status); print(json.dumps(data, indent=1)[:60000] if not isinstance(data, str) else data); return 0 if status < 300 else 1
    print(__doc__); return 2


if __name__ == "__main__":
    sys.exit(main())
