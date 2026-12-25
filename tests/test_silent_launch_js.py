from pathlib import Path
import re


ALLOW = {}

_METHODS = "spawn|spawnSync|exec|execSync|execFile|execFileSync|fork"


def _aliases(text):
    objects = set()
    functions = set()
    module = r"['\"](?:node:)?child_process['\"]"
    for match in re.finditer(rf"(?:const|let|var)\s+(\w+)\s*=\s*(?:require\({module}\)|await\s+import\({module}\))", text):
        objects.add(match.group(1))
    for match in re.finditer(rf"import\s+\*\s+as\s+(\w+)\s+from\s+{module}", text):
        objects.add(match.group(1))
    for match in re.finditer(rf"import\s+(\w+)\s+from\s+{module}", text):
        objects.add(match.group(1))
    patterns = (
        rf"import\s*{{([^}}]*)}}\s*from\s*{module}",
        rf"(?:const|let|var)\s*{{([^}}]*)}}\s*=\s*(?:require\({module}\)|await\s+import\({module}\))",
    )
    for pattern in patterns:
        for match in re.finditer(pattern, text):
            for item in match.group(1).split(","):
                renamed = re.fullmatch(r"\s*(\w+)\s*(?:as|:)\s*(\w+)\s*", item)
                if renamed:
                    functions.add(renamed.group(2))
    object_names = {"child_process", "cp", *objects}
    source = rf"(?:require\(\s*{module}\s*\)|(?:{'|'.join(map(re.escape, object_names))})\.\w+|\w+)"
    wrapped = rf"(?:\w+\.)?promisify\(\s*{source}\s*\.\s*({_METHODS})\s*\)"
    for match in re.finditer(rf"(?:const|let|var)\s+(\w+)\s*=\s*{wrapped}", text):
        functions.add(match.group(1))
    return objects, functions


def _callee_pattern(text, alias_text=None):
    objects, functions = _aliases(text if alias_text is None else alias_text)
    receivers = "|".join(re.escape(name) for name in {"child_process", "cp", *objects})
    methods = "|".join([_METHODS, *(re.escape(name) for name in functions)])
    return re.compile(
        rf"(?<![\w$.])(?:(?:{receivers})\.|require\(\s*\)\.)?"
        rf"(?:{methods})\s*\("
    )


def _strip(text):
    chars = list(text)
    index = 0
    quote = None
    while index < len(text):
        char = text[index]
        next_char = text[index + 1] if index + 1 < len(text) else ""
        if quote:
            if char == "\\":
                if index + 1 < len(text) and text[index + 1] != "\n":
                    chars[index + 1] = " "
                chars[index] = " "
                index += 2
                continue
            chars[index] = "\n" if char == "\n" else " "
            if char == quote:
                quote = None
            index += 1
            continue
        if char in "'\"`":
            quote = char
            chars[index] = " "
            index += 1
            continue
        if char == "/" and next_char not in "/*":
            previous = next((text[pos] for pos in range(index - 1, -1, -1) if not text[pos].isspace()), "")
            if previous in "=(:,[!&|?{;":
                match = re.search(r"(?<!\\)/", text[index + 1:])
                index += match.end() + 1 if match else len(text)
                continue
        if char == "/" and next_char in "/*":
            end = text.find("\n", index) if next_char == "/" else text.find("*/", index + 2)
            end = len(text) if end < 0 else end + (0 if next_char == "/" else 2)
            chars[index:end] = ["\n" if masked == "\n" else " " for masked in text[index:end]]
            index = end
            continue
        index += 1
    return "".join(chars)


def _matching_close(text, opening):
    depth = 0
    index = opening
    while index < len(text):
        char = text[index]
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return index
        index += 1
    return None


def find_hits(root):
    root = Path(root)
    hits = []
    for directory in ("bin", "src", "tools", "lib", "statusline"):
        base = root / directory
        if not base.is_dir():
            continue
        for path in base.rglob("*"):
            if path.suffix not in {".cjs", ".js", ".mjs"}:
                continue
            text = path.read_text(encoding="utf-8")
            if "child_process" not in text:
                continue
            clean = _strip(text)
            for match in _callee_pattern(clean, text).finditer(clean):
                if clean[match.start():].startswith("require"):
                    original = text[match.start():match.end()]
                    if not re.match(r"require\(\s*['\"](?:node:)?child_process['\"]\s*\)\.", original):
                        continue
                line_start = clean.rfind("\n", 0, match.start()) + 1
                if clean[line_start:].lstrip().startswith("//"):
                    continue
                close = _matching_close(clean, match.end() - 1)
                if close is None:
                    continue
                call_text = clean[match.start() : close + 1]
                if re.search(r"windowsHide\s*:\s*true\b", call_text):
                    continue
                after = close + 1
                while after < len(clean) and clean[after].isspace():
                    after += 1
                if after < len(clean) and clean[after] == "{":
                    prefix = clean[line_start:match.start()].strip()
                    if re.search(r"\b(?:class|const|let|var)\b.*\{\s*$", prefix):
                        continue
                line = clean.count("\n", 0, match.start()) + 1
                line_end = clean.find("\n", match.start())
                if line_end < 0:
                    line_end = len(clean)
                statement = " ".join(text[match.start():line_end].split())[:80]
                hits.append((path.relative_to(root).as_posix(), line, "a", statement))
    return hits


def test_real_tree_has_no_unallowed_hits():
    root = Path(__file__).parents[1]
    assert [hit for hit in find_hits(root) if (hit[0], hit[2]) not in ALLOW] == []


def test_allow_list_has_no_stale_entries():
    root = Path(__file__).parents[1]
    hits = {(hit[0], hit[2]) for hit in find_hits(root)}
    assert set(ALLOW) <= hits


def test_find_hits_samples(tmp_path):
    def scan(name, source):
        sample_root = tmp_path / name
        base = sample_root / "bin"
        base.mkdir(parents=True, exist_ok=True)
        (base / name).write_text(source, encoding="utf-8")
        return find_hits(sample_root)

    assert len(scan("plain.cjs", "const {spawn}=require('node:child_process'); spawn('x',[],{stdio:'pipe'});")) == 1
    assert scan("hidden.cjs", "const {spawn}=require('node:child_process'); spawn('x',[],{windowsHide:true});") == []
    assert len(scan("sync.cjs", "const cp=require('node:child_process'); cp.execFileSync('x');")) == 1
    assert scan("multiline.cjs", "const {spawn}=require('node:child_process'); spawn('x',[],\n  {cwd: r, windowsHide: true});") == []
    assert scan("pty.cjs", "const child_process=require('node:child_process'); pty.spawn('x',[],{});") == []
    assert scan("unrelated.cjs", "spawn('x',[],{});") == []
    assert len(scan("require-spawn.cjs", "require('child_process').spawn('x',[],{});")) == 1
    assert len(scan("require-sync.cjs", "require(\"node:child_process\").execSync('x');")) == 1
    assert scan("require-hidden.cjs", "require('child_process').spawn('x',[],{windowsHide: true});") == []
    assert len(scan("alias.cjs", "const proc=require('node:child_process'); proc.spawn('x',[],{});") ) == 1
    assert len(scan("destructure.cjs", "const {spawn: run}=require('child_process'); run('x',[]);") ) == 1
    assert scan("receiver.cjs", "pty.spawn('x',[],{}); other.exec('x');") == []
    assert len(scan("import-as.mjs", "import {spawn as run} from 'child_process'; run('x');")) == 1
    assert scan("import-as-hidden.mjs", "import {spawn as run} from 'child_process'; run('x', [], {windowsHide: true});") == []
    assert len(scan("import-multi.mjs", 'import {exec, spawnSync as go} from "node:child_process"; go(\'x\');')) == 1
    assert scan("import-multi-hidden.mjs", 'import {exec, spawnSync as go} from "node:child_process"; go(\'x\', [], {windowsHide: true});') == []
    assert len(scan("destructure-multi.cjs", "const {exec, spawn: run} = require('child_process'); run('x');")) == 1
    assert scan("destructure-multi-hidden.cjs", "const {exec, spawn: run} = require('child_process'); run('x', [], {windowsHide: true});") == []
    assert len(scan("destructure-alias.cjs", "const {spawn: a, execFile: b} = require('node:child_process'); b('x');")) == 1
    assert scan("destructure-alias-hidden.cjs", "const {spawn: a, execFile: b} = require('node:child_process'); b('x', [], {windowsHide: true});") == []
    assert len(scan("dynamic-module.mjs", "const cpx = await import('node:child_process'); cpx.spawn('x');")) == 1
    assert scan("dynamic-module-hidden.mjs", "const cpx = await import('node:child_process'); cpx.spawn('x', [], {windowsHide: true});") == []
    assert len(scan("dynamic-destructure.mjs", "const {spawn: run} = await import('child_process'); run('x');")) == 1
    assert scan("dynamic-destructure-hidden.mjs", "const {spawn: run} = await import('child_process'); run('x', [], {windowsHide: true});") == []
    assert scan("method.cjs", "class P { spawn(x) { return 1 } }\nconst cp = require('child_process');") == []
    assert len(scan("call-block.cjs", "const {spawn} = require('child_process');\nif (spawn('x')) { ok(); }") ) == 1
    src = "const cp = require('child_process');\n"
    assert scan("pty-require.cjs", src + "require('node-pty').spawn('x',[],{});") == []
    assert len(scan("direct.cjs", src + "require('child_process').spawn('x',[],{});")) == 1
    assert len(scan("direct-node.cjs", src + 'require("node:child_process").execSync("x");')) == 1
    assert len(scan("return.cjs", "const {spawn} = require('child_process');\nfunction f() { return spawn('x'); }") ) == 1
    assert len(scan("promisify.cjs", "const run = promisify(require('child_process').exec);\nrun('x');")) == 1
    assert len(scan("promisify-alias.cjs", src + "const go = util.promisify(cp.execFile);\ngo('x');")) == 1
    assert scan("promisify-hidden.cjs", src + "const go = util.promisify(cp.execFile);\ngo('x', [], {windowsHide: true});") == []


def test_comments_and_regex_samples(tmp_path):
    def scan(name, source):
        sample_root = tmp_path / name
        base = sample_root / "bin"
        base.mkdir(parents=True, exist_ok=True)
        (base / name).write_text(source, encoding="utf-8")
        return find_hits(sample_root)

    assert len(scan("comment-option.cjs", "const {spawn}=require('node:child_process'); spawn('x', [], { /* windowsHide: true */ stdio: 'pipe' })")) == 1
    assert len(scan("comment-line.cjs", "const {spawn}=require('node:child_process'); spawn('x', [], {\n// windowsHide: true\n})")) == 1
    assert scan("trailing-comment.cjs", "const {spawn}=require('node:child_process'); spawn('x', [], {windowsHide: true}) // ok") == []
    assert len(scan("regex.cjs", "const {spawn}=require('node:child_process'); const m = /['\"]/.test(s); spawn('x', [], {})")) == 1
    assert len(scan("regex-quote.cjs", "const {execSync}=require('node:child_process'); execSync(s.replace(/\"/g, ''))")) == 1
    assert len(scan("string-option.cjs", "const {spawn}=require('node:child_process'); spawn('x', ['windowsHide: true'])")) == 1
