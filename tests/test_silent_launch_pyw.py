import ast
import pathlib


ROOT = pathlib.Path(__file__).parents[1]
_SUBPROCESS_CALLS = {"run", "Popen", "call", "check_call", "check_output"}
ALLOW = {
    ("bin/open-aipwsh.pyw", "d"): "started by pythonw with CREATE_NO_WINDOW",
}


def find_hits(root: pathlib.Path) -> list[tuple[str, int, str, str]]:
    hits = []
    for folder_name in ("bin", "src", "tools", "lib", "statusline"):
        folder = root / folder_name
        if not folder.is_dir():
            continue
        for path in sorted(folder.rglob("*.py")) + sorted(folder.rglob("*.pyw")):
            try:
                tree = ast.parse(path.read_text(encoding="utf-8"))
            except (OSError, SyntaxError, UnicodeError):
                continue
            relative = path.relative_to(root).as_posix()
            pyw = path.suffix == ".pyw"
            subprocess_names = {"subprocess"}
            webbrowser_names = {"webbrowser"}
            imported_calls = set()
            browser_calls = set()
            os_names = {"os"}
            for imported in ast.walk(tree):
                if isinstance(imported, ast.Import):
                    for alias in imported.names:
                        if alias.name == "subprocess":
                            subprocess_names.add(alias.asname or "subprocess")
                        elif alias.name == "webbrowser":
                            webbrowser_names.add(alias.asname or "webbrowser")
                        elif alias.name == "os":
                            os_names.add(alias.asname or "os")
                elif isinstance(imported, ast.ImportFrom):
                    if imported.module == "subprocess":
                        for alias in imported.names:
                            if alias.name in _SUBPROCESS_CALLS:
                                imported_calls.add(alias.asname or alias.name)
                    elif imported.module == "webbrowser":
                        for alias in imported.names:
                            if alias.name in {"open", "open_new", "open_new_tab"}:
                                browser_calls.add(alias.asname or alias.name)
            for node in ast.walk(tree):
                letter = None
                if isinstance(node, ast.Call):
                    creationflags = next(
                        (keyword for keyword in node.keywords if keyword.arg == "creationflags"),
                        None,
                    )
                    has_kwargs = any(keyword.arg is None for keyword in node.keywords)
                    if pyw and not has_kwargs and creationflags is None:
                        if (
                            isinstance(node.func, ast.Attribute)
                            and isinstance(node.func.value, ast.Name)
                            and node.func.value.id in subprocess_names
                            and node.func.attr in _SUBPROCESS_CALLS
                        ) or (
                            isinstance(node.func, ast.Name)
                            and node.func.id in imported_calls
                        ):
                            letter = "a"
                    if letter is None and isinstance(node.func, ast.Attribute):
                        if isinstance(node.func.value, ast.Name):
                            if (
                                node.func.value.id in webbrowser_names
                                and node.func.attr in {"open", "open_new", "open_new_tab"}
                            ) or (
                                node.func.value.id in os_names
                                and node.func.attr in {"system", "popen"}
                            ):
                                letter = "b"
                        if node.func.attr in {"open", "open_new", "open_new_tab"} and isinstance(
                            node.func, ast.Attribute
                        ):
                            if isinstance(node.func.value, ast.Name) and node.func.value.id in webbrowser_names:
                                letter = "b"
                    if letter is None and isinstance(node.func, ast.Call):
                        pass
                    if letter is None and isinstance(node.func, ast.Name) and node.func.id in browser_calls:
                        letter = "b"
                if letter is None and isinstance(node, ast.Attribute) and node.attr in {
                    "ShellExecute",
                    "ShellExecuteW",
                    "ShellExecuteExW",
                }:
                    letter = "c"
                if letter is None and isinstance(node, ast.Constant) and isinstance(node.value, str):
                    if node.value.casefold() in {"wt.exe", "explorer.exe"}:
                        letter = "d"
                if letter is not None:
                    statement = ast.unparse(node).splitlines()[0][:80]
                    hits.append((relative, node.lineno, letter, statement))
    return hits


def test_real_tree_has_no_unallowlisted_hits():
    hits = find_hits(ROOT)
    assert [(path, letter) for path, _line, letter, _statement in hits if (path, letter) not in ALLOW] == []


def test_allowlist_has_no_stale_entries():
    hit_keys = {(path, letter) for path, _line, letter, _statement in find_hits(ROOT)}
    assert set(ALLOW) <= hit_keys


def test_find_hits_samples(tmp_path):
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin" / "sample.py").write_text("import webbrowser\nwebbrowser.open('x')\n", encoding="utf-8")
    (tmp_path / "bin" / "sample.pyw").write_text("import subprocess\nsubprocess.run(['x'])\n", encoding="utf-8")
    (tmp_path / "bin" / "sample2.py").write_text("import subprocess\nsubprocess.run(['x'])\n", encoding="utf-8")
    (tmp_path / "bin" / "sample3.pyw").write_text(
        "import ctypes\nctypes.windll.shell32.ShellExecuteW(0, 'open', 'x', None, None, 1)\n",
        encoding="utf-8",
    )
    (tmp_path / "bin" / "sample4.pyw").write_text(
        "import subprocess\nsubprocess.run(['x'], creationflags=0x08000000)\n", encoding="utf-8"
    )
    hits = find_hits(tmp_path)
    assert [(path, letter) for path, _line, letter, _statement in hits] == [
        ("bin/sample.py", "b"),
        ("bin/sample.pyw", "a"),
        ("bin/sample3.pyw", "c"),
    ]
