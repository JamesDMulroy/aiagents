"""Generic Jimmy parallel dispatcher.

Usage:
    python jimmy-dispatch.py <tasks.json> <out_root> [--rounds 5]

Default mode is "converse": one conversation per piece. Every failure (parse
error, stub, failed "check" command) goes back to Jimmy in the SAME thread as
the next user turn, and Jimmy repairs its own code. Don't hand-repair Jimmy
output: give each task a "check" (compile + its test) and let it converse.
To keep talking to a thread yourself, pass "thread": "<out_root>/.tmp/
jimmy_threads/<file>.json" plus "prompt": "<your next message>".
Extra task keys: "check" (shell cmd, {file} = written path), "rounds", "thread".

tasks.json schema (list of objects):
    [
      {
        "path": "ml/foo/bar.py",       # relative to out_root
        "system": "...",                # optional system prompt override
        "prompt": "...",                # user prompt body
        "max_tokens": 4000,             # optional, default 4000
        "model": "gpt-4o-mini",         # optional, default gpt-4o-mini
        "language": "python"            # optional, default python
      },
      ...
    ]

Writes each result to <out_root>/<path>. Strips markdown fences from code; a text or
Markdown file keeps the fences inside it (only one fence around the whole reply is removed).
ASCII-only check, stub detection, parse check for python files.
Reports written / failed / parse-fail.
"""
from __future__ import annotations
import threading
import json
import os
import sys
import time
import re
import ast
import urllib.request
import urllib.error
from concurrent.futures import ThreadPoolExecutor, as_completed

JIMMY_URL = os.environ.get("JIMMY_API_URL")
if not JIMMY_URL:
    raise RuntimeError("Missing JIMMY_API_URL environment variable (the chat completions address)")
JIMMY_KEY = os.environ.get("JIMMY_API_KEY")
if not JIMMY_KEY:
    raise RuntimeError("Missing JIMMY_API_KEY environment variable")

DEFAULT_SYSTEM_PY = (
    "You are a senior Python ML engineer. Output ONLY raw Python source for ONE file. "
    "NO markdown fences, NO commentary, NO explanations. The first character must be "
    "a comment hash, an import, a string literal triple-quote, or 'from'. STRICT ASCII "
    "ONLY: every character must have code point < 128. No smart quotes, no em-dashes, "
    "no non-Latin glyphs. Real working logic only -- NO 'raise NotImplementedError', "
    "NO 'pass  # TODO', NO placeholder stubs. Self-contained: never import sibling "
    "files that don't exist; either use stdlib + numpy/torch/scipy or define helpers "
    "inline. Code must end with a real closing line and end-of-file newline."
)
PROSE_LANGUAGES = {"markdown", "md", "text", "txt", "prose"}
DEFAULT_SYSTEM_PROSE = "Write the requested text only. No code unless the prompt asks for code. No preamble."


def _is_prose(job):
    return str(job.get("language", "python")).lower() in PROSE_LANGUAGES


def initial_messages(job):
    return [
        {"role": "system", "content": job.get("system") or (DEFAULT_SYSTEM_PROSE if _is_prose(job) else DEFAULT_SYSTEM_PY)},
        {"role": "user", "content": job["prompt"]},
    ]


def call_jimmy(job, max_retries=3, timeout=180, messages=None):
    body_obj = {
        "model": job.get("model", "gpt-4o-mini"),
        "messages": messages or initial_messages(job),
        "max_tokens": job.get("max_tokens", 4000),
        "temperature": job.get("temperature", 0.2),
    }
    body = json.dumps(body_obj).encode()
    t0 = time.time()
    last_err = None
    for attempt in range(max_retries):
        try:
            req = urllib.request.Request(
                JIMMY_URL,
                data=body,
                headers={
                    "Authorization": f"Bearer {JIMMY_KEY}",
                    "Content-Type": "application/json",
                    "User-Agent": "vp-dispatch/1.0",
                    "Accept": "application/json",
                },
                method="POST",
            )
            with _JIMMY_SLOTS:  # chatjimmy.ai answers 502 beyond ~2 calls in flight (2026-11-20); cap all threads
                with urllib.request.urlopen(req, timeout=timeout) as r:
                    data = json.loads(r.read())
            content = data["choices"][0]["message"]["content"]
            return job, content, time.time() - t0, None
        except urllib.error.HTTPError as e:
            last_err = f"HTTP {e.code}"
            if e.code in (429, 500, 502, 503, 504):
                time.sleep(2 ** attempt)
                continue
            return job, None, time.time() - t0, last_err
        except Exception as e:
            last_err = f"{type(e).__name__}: {e}"
            time.sleep(2 ** attempt)
    return job, None, time.time() - t0, last_err


# Calls in flight to Jimmy across every thread. The 200-thread pools stay (they queue here);
# raise JIMMY_PARALLEL only after checking the backend takes more without 502s.
_JIMMY_SLOTS = threading.BoundedSemaphore(int(os.environ.get("JIMMY_PARALLEL", "2")))


_FENCE_FULL = re.compile(r"```(?:[a-zA-Z0-9_+-]+)?\s*\n?(.*?)\n?```", re.DOTALL)


_FENCE_AROUND_ALL = re.compile(r"\A```[a-zA-Z0-9_+-]*[ \t]*\n(.*)\n```\Z", re.DOTALL)


def strip_outer_fence(text: str) -> str:
    """For a text or Markdown file: the fences inside the reply are part of the file."""
    s = text.strip()
    around = _FENCE_AROUND_ALL.match(s)
    if around and "```" not in around.group(1):
        s = around.group(1).strip()
    return s


def strip_fences(text: str) -> str:
    s = text.strip()
    # Try full fenced block first (handles ``` python ... ``` and ``` ... ```).
    matches = _FENCE_FULL.findall(s)
    if matches:
        s = max(matches, key=len).strip()
    else:
        # Half-open: leading fence only.
        if s.startswith("```"):
            nl = s.find("\n")
            if nl > 0:
                s = s[nl + 1:]
            else:
                s = s[3:]
        # Trailing fence only.
        if s.rstrip().endswith("```"):
            s = s.rstrip()[:-3]
        s = s.strip()
    # Remove a leading empty triple-quoted docstring like '"""\n"""real docstring..."""'
    # (Jimmy occasionally emits a stray empty docstring before the real one.)
    if s.startswith('"""\n"""'):
        s = s[4:]  # drop the empty pair, keep the second opening triple-quote
    elif s.startswith("'''\n'''"):
        s = s[4:]
    return s.strip()


def is_ascii(text: str) -> bool:
    try:
        text.encode("ascii")
        return True
    except UnicodeEncodeError:
        return False


def is_valid_utf8(text: str) -> bool:
    try:
        text.encode("utf-8")
        return True
    except UnicodeEncodeError:
        return False


STUB_PATTERNS = [
    re.compile(r"raise\s+NotImplementedError", re.IGNORECASE),
    re.compile(r"#\s*TODO[: ]"),
    re.compile(r"pass\s*#\s*stub", re.IGNORECASE),
    re.compile(r"#\s*placeholder", re.IGNORECASE),
]


def looks_stub(text: str):
    for p in STUB_PATTERNS:
        if p.search(text):
            return p.pattern
    if len(text.splitlines()) < 12:
        return "too_short"
    return None


# Prompt-echo detector (added 2026-05-07). Catches Jimmy regurgitating
# system-prompt fragments verbatim into the output body. The 11-leak incident
# in the dual-doc tornado motivated this guard.
PROMPT_ECHO_PATTERNS = [
    # "Here is the rewritten X..." — Jimmy preamble paraphrase
    re.compile(r"^Here (?:is|are)\s+(?:a|the|an)?\s*\w*\s*(?:rewritten|revised|reformatted|brief overview|list|FAQ|glossary|note)\b", re.IGNORECASE | re.MULTILINE),
    # Direct system-prompt echo phrases
    re.compile(r"\bdo NOT mention any of these brand names\b", re.IGNORECASE),
    re.compile(r"\bUse generic descriptors only\.?\s*$", re.MULTILINE | re.IGNORECASE),
    re.compile(r"^\s*\*?\*?(?:Single Markdown|STRICT ASCII|Customer audience\.|Internal audience\.)", re.MULTILINE),
    re.compile(r"\bbrand names:\s*Canva\b", re.IGNORECASE),
    re.compile(r"\bno fences\)\.?\s*STRICT ASCII", re.IGNORECASE),
    # Anything mentioning the strict-ASCII / no-fences instructions
    re.compile(r"in (?:strict\s+)?Markdown format,?\s+with\s+no\s+fences\s+and\s+strict\s+ASCII", re.IGNORECASE),
    re.compile(r"\bwithout (?:any\s+)?brand names\b", re.IGNORECASE),
]


def looks_prompt_echo(text: str):
    for p in PROMPT_ECHO_PATTERNS:
        if p.search(text):
            return p.pattern
    return None


def _process_one(job, content, elapsed, err, out_root):
    """Validate one Jimmy result. Return ('ok', rel, full, clean, loc, elapsed) or ('rej', rel, reason)."""
    rel = job["path"]
    if os.path.isabs(rel):
        abs_norm = os.path.abspath(rel).replace("\\", "/")
        ok_prefix = os.path.abspath(out_root).replace("\\", "/") + "/"
        if not abs_norm.startswith(ok_prefix):
            return ("rej", rel, "guard:absolute_path_outside_out_root")
        bad = ("/functions.md", "/features.md", "/next.md", "/aesthetics.md",
               "/plan.md", "/changelog.md", "/readme.md", "/claude.md")
        if any(seg in abs_norm.lower() for seg in bad):
            return ("rej", rel, "guard:would_overwrite_canonical_source_doc")
    full = os.path.join(out_root, rel.replace("/", os.sep))
    raw_dir = os.path.join(out_root, ".tmp", "jimmy_raw")
    os.makedirs(raw_dir, exist_ok=True)
    raw_path = os.path.join(raw_dir, rel.replace("/", "__").replace("\\", "__") + ".raw.txt")
    if content is not None:
        with open(raw_path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
    if err or content is None:
        return ("rej", rel, f"http: {err}")
    clean = strip_outer_fence(content) if _is_prose(job) else strip_fences(content)
    if not clean:
        return ("rej", rel, "empty")
    if not is_valid_utf8(clean):
        return ("rej", rel, "non-utf8")
    if not _is_prose(job):
        stub = looks_stub(clean)
        if stub and not (stub == "too_short" and job.get("check")):
            return ("rej", rel, f"stub:{stub}")
        echo = looks_prompt_echo(clean)
        if echo:
            return ("rej", rel, f"prompt_echo:{echo[:40]}")
    if rel.endswith(".py"):
        try:
            ast.parse(clean)
        except SyntaxError as se:
            return ("rej", rel, f"parse:{se.lineno}:{se.msg}")
    loc = clean.count("\n") + 1
    return ("ok", rel, full, clean, loc, elapsed)


def _write_clean(full_path, clean):
    os.makedirs(os.path.dirname(full_path), exist_ok=True)
    with open(full_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(clean.rstrip() + "\n")


def _dispatch_jobs(jobs):
    """Run jobs via ThreadPoolExecutor. Returns list of (job, content, elapsed, err)."""
    results = []
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=200) as ex:
        futs = [ex.submit(call_jimmy, j) for j in jobs]
        for i, f in enumerate(as_completed(futs), 1):
            results.append(f.result())
            if i % 10 == 0:
                print(f"[dispatch] {i}/{len(jobs)} done ({time.time() - t0:.1f}s)")
    return results


def _prepare_jobs(jobs, ctx_pack=None, temperature=None):
    """Return new list with ctx_pack prepended to system and temperature applied."""
    out = []
    for j in jobs:
        nj = dict(j)
        if ctx_pack:
            base = nj.get("system") or DEFAULT_SYSTEM_PY
            nj["system"] = ctx_pack.rstrip() + "\n\n" + base
        if temperature is not None and "temperature" not in nj:
            nj["temperature"] = temperature
        out.append(nj)
    return out


def run_round(jobs, round_num, out_root, ctx_pack=None, temperature=None):
    """Dispatch one round. Returns dict: written/rejected/clean_by_path/elapsed_s."""
    prepared = _prepare_jobs(jobs, ctx_pack=ctx_pack, temperature=temperature)
    print(f"[dispatch] round {round_num}: {len(prepared)} jobs -> {out_root}")
    t0 = time.time()
    raw = _dispatch_jobs(prepared)
    written, rejected, clean_by_path = [], [], {}
    for job, content, elapsed, err in raw:
        res = _process_one(job, content, elapsed, err, out_root)
        if res[0] == "ok":
            _, rel, full, clean, loc, el = res
            _write_clean(full, clean)
            written.append((rel, loc, el))
            clean_by_path[rel] = clean
        else:
            rejected.append((res[1], res[2]))
    return {
        "written": written, "rejected": rejected,
        "clean_by_path": clean_by_path, "elapsed_s": time.time() - t0,
    }


def _load_validator(lang):
    """Import jimmy_orch.validators.<lang> and return its group_errors function."""
    import importlib
    mod_name = f"jimmy_orch.validators.{lang}"
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    return importlib.import_module(mod_name).group_errors


def _build_round2_jobs(prior_jobs, errors_by_file, clean_by_path):
    """Build round-N jobs for files that failed validation."""
    by_path = {j["path"]: j for j in prior_jobs}
    new_jobs = []
    for path, errs in errors_by_file.items():
        orig = by_path.get(path)
        if orig is None:
            for jp, j in by_path.items():
                if jp.endswith(path) or path.endswith(jp):
                    orig = j
                    path = jp
                    break
        if orig is None:
            continue
        prior = clean_by_path.get(path, "")
        err_lines = "\n".join(
            f"  line {e.get('line')}, col {e.get('col')}: {e.get('code') or ''} {e.get('message','')}".rstrip()
            for e in errs
        )
        nj = dict(orig)
        nj["prompt"] = (
            f"{orig['prompt']}\n\n"
            f"---\nPrior attempt (failed validation):\n{prior}\n\n"
            f"---\nValidator errors for this file:\n{err_lines}\n\n"
            f"Fix the errors above. Output the COMPLETE corrected file. "
            f"Same constraints as before (ASCII, no fences, real logic)."
        )
        new_jobs.append(nj)
    return new_jobs


def run_batch_validate(jobs, out_root, validate_cmd, lang, temps, ctx_pack=None):
    """Run round 1, validate, build round-2 from failures, repeat up to round 3."""
    import subprocess
    grouper = _load_validator(lang)
    history = {"rounds": [], "all_paths": [j["path"] for j in jobs]}
    cur_jobs = jobs
    last_clean = {}
    last_written_set = set()
    for rnum, temp in enumerate(temps, start=1):
        if not cur_jobs:
            break
        r = run_round(cur_jobs, rnum, out_root, ctx_pack=ctx_pack, temperature=temp)
        last_clean.update(r["clean_by_path"])
        for rel, _, _ in r["written"]:
            last_written_set.add(rel)
        print(f"[batch-validate] running validate: {validate_cmd}")
        proc = subprocess.run(validate_cmd, shell=True, capture_output=True, text=True, cwd=out_root,
                              creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        candidate_files = list(last_written_set)
        errors_by_file = grouper(combined, candidate_files)
        history["rounds"].append({
            "round": rnum, "dispatched": len(cur_jobs),
            "written": len(r["written"]), "rejected": len(r["rejected"]),
            "validate_exit": proc.returncode,
            "files_with_errors": len(errors_by_file),
            "elapsed_s": r["elapsed_s"],
        })
        if not errors_by_file or proc.returncode == 0:
            history["pass_round"] = rnum
            break
        cur_jobs = _build_round2_jobs(cur_jobs, errors_by_file, last_clean)
    history["deferred"] = sorted(set(p for p in (errors_by_file or {}).keys()))
    return history


FEEDBACK_TAIL = (
    "Fix it and send the COMPLETE corrected file again. Raw source only: "
    "no markdown fences, no explanation."
)
FEEDBACK_TAIL_PROSE = (
    "Fix it and send the COMPLETE corrected file again: only the file, no explanation "
    "before or after it. Write in your own words; do not copy the reference text into the file."
)
_FATAL_PREFIXES = ("http:", "guard:")


def _describe_rejection(reason):
    if reason.startswith("parse:"):
        return f"It does not parse ({reason[6:]})."
    if reason.startswith("stub:"):
        return f"It still contains a stub or placeholder ({reason[5:]}). Write the real logic."
    if reason.startswith("prompt_echo:"):
        return "You echoed my instructions into the file. Output only the file contents."
    if reason == "empty":
        return "You sent nothing."
    return f"It was rejected: {reason}."


def run_check(cmd, full_path, out_root, timeout):
    import subprocess
    cmd = cmd.replace("{file}", os.path.abspath(full_path))
    try:
        proc = subprocess.run(
            cmd, shell=True, capture_output=True, text=True, cwd=os.path.abspath(out_root), timeout=timeout,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except subprocess.TimeoutExpired:
        return False, f"`{cmd}` timed out after {timeout}s (infinite loop or hang?)."
    out = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
    root = os.path.abspath(out_root) + os.sep
    out, cmd = out.replace(root, ""), cmd.replace(root, "")
    if len(out) > 4000:
        out = "...\n" + out[-4000:]
    return proc.returncode == 0, f"`{cmd}` exited {proc.returncode}:\n{out}"


def _thread_path(out_root, rel):
    return os.path.join(out_root, ".tmp", "jimmy_threads",
                        rel.replace("/", "__").replace("\\", "__") + ".json")


def converse_one(job, out_root, rounds, check_timeout):
    """Hold one conversation with Jimmy per piece: on every failure, send the
    error back in the same thread and ask for a repair, up to `rounds` replies.

    A task may carry "check" (shell command run in out_root; {file} = written
    path; exit 0 = pass) and "thread" (path to a saved thread JSON to continue,
    with "prompt" as the next user turn). Every thread is saved under
    <out_root>/.tmp/jimmy_threads so the orchestrator can continue it later.
    """
    rel = job["path"]
    if job.get("thread"):
        with open(job["thread"], "r", encoding="utf-8") as fh:
            messages = json.load(fh)["messages"]
        messages.append({"role": "user", "content": job["prompt"]})
    else:
        messages = initial_messages(job)
    rounds = job.get("rounds", rounds)
    status, detail, t0 = "failed", "", time.time()
    for rnd in range(1, rounds + 1):
        _, content, elapsed, err = call_jimmy(job, messages=messages)
        res = _process_one(job, content, elapsed, err, out_root)
        if res[0] == "rej" and res[2].startswith(_FATAL_PREFIXES):
            detail = res[2]
            break
        messages.append({"role": "assistant", "content": content})
        if res[0] == "rej":
            detail = _describe_rejection(res[2])
            m = re.match(r"parse:(\d+):", res[2])
            if m:
                lines, n = strip_fences(content).splitlines(), int(m.group(1))
                shown = "\n".join(f"{i + 1:4d}| {lines[i]}" for i in range(max(0, n - 3), min(len(lines), n + 2)))
                detail += f"\nAround line {n}:\n{shown}"
        else:
            _, _, full, clean, loc, _ = res
            _write_clean(full, clean)
            if not job.get("check"):
                status, detail = "ok", f"{loc} LOC"
                break
            passed, detail = run_check(job["check"], full, out_root, check_timeout)
            if passed:
                status, detail = "ok", f"{loc} LOC, check passed"
                break
            detail = "It failed the check. " + detail
        messages.append({"role": "user", "content": f"{detail}\n\n{FEEDBACK_TAIL_PROSE if _is_prose(job) else FEEDBACK_TAIL}"})
    tp = _thread_path(out_root, rel)
    os.makedirs(os.path.dirname(tp), exist_ok=True)
    with open(tp, "w", encoding="utf-8", newline="\n") as fh:
        json.dump({"path": rel, "status": status, "rounds_used": rnd,
                   "messages": messages}, fh, indent=1)
    return {"path": rel, "status": status, "rounds": rnd, "detail": detail,
            "thread": tp, "elapsed_s": round(time.time() - t0, 1)}


def run_converse(jobs, out_root, rounds, check_timeout, ctx_pack=None, temperature=None):
    prepared = _prepare_jobs(jobs, ctx_pack=ctx_pack, temperature=temperature)
    print(f"[converse] {len(prepared)} threads, up to {rounds} replies each -> {out_root}")
    results = []
    with ThreadPoolExecutor(max_workers=200) as ex:
        futs = [ex.submit(converse_one, j, out_root, rounds, check_timeout) for j in prepared]
        for f in as_completed(futs):
            r = f.result()
            results.append(r)
            mark = "OK" if r["status"] == "ok" else "XX"
            print(f"  {mark}  {r['path']}  (round {r['rounds']}) {r['detail'].splitlines()[0][:150] if r['detail'] else ''}")
    ok = sum(1 for r in results if r["status"] == "ok")
    first = sum(1 for r in results if r["status"] == "ok" and r["rounds"] == 1)
    print(f"\n[converse] PASSED {ok}/{len(results)} ({first} first try, {ok - first} after repair)")
    return results


def _parse_args(argv):
    import argparse
    p = argparse.ArgumentParser(prog="jimmy-dispatch.py")
    p.add_argument("tasks_path")
    p.add_argument("out_root")
    p.add_argument("--mode", choices=["converse", "single-pass", "batch-validate"], default="converse")
    p.add_argument("--rounds", type=int, default=5, help="max Jimmy replies per thread (converse)")
    p.add_argument("--check-timeout", type=int, default=120, help="seconds per task check command (converse)")
    p.add_argument("--validate", default=None, help="shell command to run after round 1 (batch-validate)")
    p.add_argument("--validate-lang", default="tsc", help="error grouper module name under jimmy_orch.validators")
    p.add_argument("--context-pack", default=None, help="path to a markdown context pack to prepend to every system prompt")
    p.add_argument("--temperature-r1", type=float, default=0.2)
    p.add_argument("--temperature-r2", type=float, default=0.1)
    p.add_argument("--temperature-r3", type=float, default=0.05)
    return p.parse_args(argv)


def _load_jobs(tasks_path):
    with open(tasks_path, "r", encoding="utf-8-sig") as fh:
        jobs = json.load(fh)
    return [jobs] if isinstance(jobs, dict) else jobs


def main():
    args = _parse_args(sys.argv[1:])
    tasks_path = args.tasks_path
    out_root = args.out_root
    jobs = _load_jobs(tasks_path)
    ctx_pack = None
    if args.context_pack:
        with open(args.context_pack, "r", encoding="utf-8") as fh:
            ctx_pack = fh.read()
    if args.mode == "converse":
        results = run_converse(jobs, out_root, args.rounds, args.check_timeout,
                               ctx_pack=ctx_pack, temperature=args.temperature_r1)
        summary_path = tasks_path + ".result.json"
        with open(summary_path, "w", encoding="utf-8") as fh:
            json.dump(results, fh, indent=2)
        print(f"[dispatch] summary -> {summary_path}")
        sys.exit(0 if all(r["status"] == "ok" for r in results) else 1)
    if args.mode == "batch-validate":
        if not args.validate:
            print("--mode batch-validate requires --validate <cmd>", file=sys.stderr)
            sys.exit(2)
        temps = [args.temperature_r1, args.temperature_r2, args.temperature_r3]
        history = run_batch_validate(jobs, out_root, args.validate, args.validate_lang, temps, ctx_pack=ctx_pack)
        summary_path = tasks_path + ".result.json"
        with open(summary_path, "w", encoding="utf-8") as fh:
            json.dump(history, fh, indent=2)
        print(f"[dispatch] summary -> {summary_path}")
        sys.exit(0 if history.get("pass_round") else 1)
    # single-pass (default)
    r = run_round(jobs, 1, out_root, ctx_pack=ctx_pack, temperature=args.temperature_r1)
    written = r["written"]
    rejected = r["rejected"]
    elapsed_total = r["elapsed_s"]
    print(f"\n[dispatch] WRITTEN: {len(written)}/{len(jobs)} in {elapsed_total:.1f}s")
    for rel, loc, t in sorted(written):
        print(f"  OK  {rel}  ({loc} LOC, {t:.1f}s)")
    if rejected:
        print(f"\n[dispatch] REJECTED: {len(rejected)}")
        for rel, reason in sorted(rejected):
            print(f"  XX  {rel}  -- {reason}")
    summary = {
        "total": len(jobs),
        "written": len(written),
        "rejected": len(rejected),
        "elapsed_s": elapsed_total,
        "rejected_items": rejected,
    }
    summary_path = tasks_path + ".result.json"
    with open(summary_path, "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2)
    print(f"[dispatch] summary -> {summary_path}")
    sys.exit(0 if not rejected else 1)


if __name__ == "__main__":
    main()
