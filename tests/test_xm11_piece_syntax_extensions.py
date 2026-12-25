from pathlib import Path
import re


def test_piece_syntax_precheck_extensions_and_lead_check_order():
    source = (Path(__file__).resolve().parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    syntax_function = re.search(
        r"function\s+Test-PieceFileSyntax\b(?P<body>.*?)\n}\s*\n",
        source,
        re.DOTALL,
    )
    assert syntax_function, "Test-PieceFileSyntax function not found"
    body = syntax_function.group("body")

    for extension in (".ps1", ".psm1", ".psd1"):
        assert re.search(rf"'{re.escape(extension)}'", body)
    assert re.search(r"\$extension\s+-eq\s+'\.py'", body)
    assert re.search(r"\$extension\s+-eq\s+'\.json'", body)

    lead_check = re.search(
        r"if\s*\(\$syntaxMessages\.Count\)\s*\{.*?\}\s*elseif\s*\(\$Check\)",
        source,
        re.DOTALL,
    )
    assert lead_check, "lead check must run only after the syntax failure branch"
