from pathlib import Path
import re


def test_piece_checks_python_syntax_before_running_check():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    syntax_function = re.search(
        r"function\s+Test-PieceFileSyntax\b(?P<body>.*?)\n}\s*\n",
        source,
        flags=re.DOTALL | re.IGNORECASE,
    )
    assert syntax_function, "missing Test-PieceFileSyntax function"

    python_branch = re.search(
        r"if\s*\(\s*\$extension\s*-eq\s*['\"]\.py['\"]\s*\)\s*\{(?P<body>.*?)\n\s*}\s*\n\s*if\s*\(\s*\$extension",
        syntax_function.group("body"),
        flags=re.DOTALL | re.IGNORECASE,
    )
    assert python_branch, "missing .py syntax branch"
    assert re.search(r"\bast\.parse\s*\(", python_branch.group("body"))
    assert re.search(r"\bcompile\s*\(", python_branch.group("body"))

    syntax_gate = re.search(
        r"if\s*\(\s*\$syntaxMessages\.Count\s*\)\s*\{(?P<failure>.*?)\}\s*elseif\s*\(\s*\$Check\s*\)",
        source,
        flags=re.DOTALL | re.IGNORECASE,
    )
    assert syntax_gate, "syntax messages must gate the -Check branch"
    assert re.search(r"\$result\s*=\s*['\"]fail['\"]", syntax_gate.group("failure"))
