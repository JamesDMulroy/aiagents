import ast
import pathlib


ROOT = pathlib.Path(__file__).parents[1]
_SUBPROCESS_CALLS = {
    "run",
    "Popen",
    "call",
    "check_call",
    "check_output",
}


def find_hits(root: pathlib.Path) -> list[tuple[str, int, str, str]]:
    hits = []
    for folder_name in ("bin", "src", "tools", "lib"):
        folder = root / folder_name
        if not folder.is_dir():
            continue
        for path in folder.rglob("*.py"):
            try:
                tree = ast.parse(path.read_text(encoding="utf-8"))
            except (OSError, SyntaxError, UnicodeError):
                continue
            relative = path.relative_to(root).as_posix()
            subprocess_names = {"subprocess"}
            imported_calls = set()
            console_names = set()
            for imported in ast.walk(tree):
                if isinstance(imported, ast.Import):
                    for alias in imported.names:
                        if alias.name == "subprocess":
                            subprocess_names.add(alias.asname or "subprocess")
                elif isinstance(imported, ast.ImportFrom) and imported.module == "subprocess":
                    for alias in imported.names:
                        if alias.name == "*":
                            imported_calls.update(_SUBPROCESS_CALLS)
                            console_names.add("CREATE_NEW_CONSOLE")
                        elif alias.name in _SUBPROCESS_CALLS:
                            imported_calls.add(alias.asname or alias.name)
                        elif alias.name == "CREATE_NEW_CONSOLE":
                            console_names.add(alias.asname or alias.name)
            for node in ast.walk(tree):
                letter = None
                creationflags = (
                    next(
                        (keyword.value for keyword in node.keywords if keyword.arg == "creationflags"),
                        None,
                    )
                    if isinstance(node, ast.Call)
                    else None
                )
                if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
                    if (
                        isinstance(node.func.value, ast.Name)
                        and node.func.value.id in subprocess_names
                        and node.func.attr in _SUBPROCESS_CALLS
                        and (
                            creationflags is None
                            or (isinstance(creationflags, ast.Constant) and creationflags.value == 0)
                        )
                        and not any(keyword.arg is None for keyword in node.keywords)
                    ):
                        letter = "a"
                    elif (
                        isinstance(node.func.value, ast.Name)
                        and node.func.value.id == "os"
                        and node.func.attr == "startfile"
                    ):
                        letter = "b"
                elif (
                    isinstance(node, ast.Call)
                    and isinstance(node.func, ast.Name)
                    and node.func.id in imported_calls
                    and (
                        creationflags is None
                        or (isinstance(creationflags, ast.Constant) and creationflags.value == 0)
                    )
                    and not any(keyword.arg is None for keyword in node.keywords)
                ):
                    letter = "a"
                elif isinstance(node, ast.Attribute) and node.attr == "CREATE_NEW_CONSOLE":
                    letter = "c"
                elif (
                    isinstance(node, ast.Name)
                    and isinstance(node.ctx, ast.Load)
                    and node.id in console_names
                ):
                    letter = "c"
                if letter is not None:
                    statement = ast.unparse(node).splitlines()[0][:80]
                    hits.append((relative, node.lineno, letter, statement))
    return hits


def _allow_entries() -> set[str]:
    fixture = pathlib.Path(__file__).parent / "fixtures" / "silent-launch-py-allow.txt"
    entries = set()
    for line in fixture.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            entries.add(line.split(" #", 1)[0])
    return entries


def test_all_hits_are_allowed():
    allowed = _allow_entries()
    hits = find_hits(ROOT)
    new_hits = [hit for hit in hits if "|".join((hit[0], hit[2], hit[3])) not in allowed]
    assert not new_hits, "\n".join(f"{path}:{line}:{letter}  {statement}" for path, line, letter, statement in new_hits)


def test_allow_list_has_no_stale_entries():
    actual = {"|".join((path, letter, statement)) for path, _line, letter, statement in find_hits(ROOT)}
    assert _allow_entries() <= actual


def test_find_hits_detects_each_rule(tmp_path):
    source = (
        "import os\nimport subprocess\n"
        "subprocess.run(['x'])\n"
        "subprocess.run(['x'], creationflags=0x08000000)\n"
        "os.startfile('x')\n"
        "subprocess.CREATE_NEW_CONSOLE\n"
    )
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text(source, encoding="utf-8")
    hits = find_hits(tmp_path)
    assert [hit[2] for hit in hits] == ["a", "b", "c"]


def test_find_hits_keys_are_stable_with_leading_blank_lines(tmp_path):
    source = (
        "import os\nimport subprocess\n"
        "subprocess.run(['x'])\n"
        "subprocess.run(['x'], creationflags=0x08000000)\n"
        "os.startfile('x')\n"
        "subprocess.CREATE_NEW_CONSOLE\n"
    )
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text(source, encoding="utf-8")
    original = {"|".join((hit[0], hit[2], hit[3])) for hit in find_hits(tmp_path)}
    path.write_text("\n\n\n" + source, encoding="utf-8")
    shifted = {"|".join((hit[0], hit[2], hit[3])) for hit in find_hits(tmp_path)}
    assert shifted == original


def test_find_hits_detects_renamed_subprocess(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("import subprocess as sp\nsp.run(['x'])\n", encoding="utf-8")
    assert [hit[2] for hit in find_hits(tmp_path)] == ["a"]


def test_find_hits_detects_direct_subprocess_import(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("from subprocess import Popen as P\nP(['x'])\n", encoding="utf-8")
    assert [hit[2] for hit in find_hits(tmp_path)] == ["a"]
    path.write_text(
        "from subprocess import Popen as P\nP(['x'], creationflags=0x08000000)\n",
        encoding="utf-8",
    )
    assert find_hits(tmp_path) == []


def test_find_hits_detects_zero_creationflags(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("import subprocess\nsubprocess.run(['x'], creationflags=0)\n", encoding="utf-8")
    assert [hit[2] for hit in find_hits(tmp_path)] == ["a"]


def test_find_hits_ignores_local_run(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("def run(value):\n    pass\nrun(['x'])\n", encoding="utf-8")
    assert find_hits(tmp_path) == []


def test_find_hits_detects_subprocess_star_import(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("from subprocess import *\nrun(['x'])\n", encoding="utf-8")
    assert [hit[2] for hit in find_hits(tmp_path)] == ["a"]
    path.write_text(
        "from subprocess import *\nrun(['x'], creationflags=0x08000000)\n",
        encoding="utf-8",
    )
    assert find_hits(tmp_path) == []


def test_find_hits_ignores_other_module_star_import(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("from os.path import *\nrun(['x'])\n", encoding="utf-8")
    assert find_hits(tmp_path) == []


def test_find_hits_detects_imported_console_flag_name(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("from subprocess import CREATE_NEW_CONSOLE as C\nx = C\n", encoding="utf-8")
    assert [hit[2] for hit in find_hits(tmp_path)] == ["c"]


def test_find_hits_ignores_local_console_flag_name(tmp_path):
    path = tmp_path / "bin" / "sample.py"
    path.parent.mkdir()
    path.write_text("CREATE_NEW_CONSOLE = 1\nx = CREATE_NEW_CONSOLE\n", encoding="utf-8")
    assert find_hits(tmp_path) == []
