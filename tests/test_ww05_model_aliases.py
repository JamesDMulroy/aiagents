from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_cj_cf_model_aliases_resolve_to_gpt_models():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    match = re.search(
        r"function\s+Resolve-PieceDefaults\s*\{(?P<body>.*?)(?=\nfunction\s+|\nif\s*\()",
        source,
        re.DOTALL | re.IGNORECASE,
    )
    assert match, "Resolve-PieceDefaults function was not found"
    body = match.group("body")

    aliases = {
        "luna": "gpt-6-luna",
        "sol": "gpt-6.1-sol",
        "astra": "gpt-6-astra",
        "reserve": "gpt-reserve",
    }
    for alias, model in aliases.items():
        assert re.search(
            rf"'{re.escape(alias)}'\s*\{{\s*'{re.escape(model)}'\s*\}}",
            body,
            re.IGNORECASE,
        ), f"{alias} must resolve to {model} for cj/cf"
