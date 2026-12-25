from pathlib import Path


SOURCE = Path(__file__).parents[1] / "src" / "usage.ps1"


def _register_subscription_body() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    start = source.index("function Register-AiSubscription")
    end = source.index("function _ai-pctcol", start)
    return source[start:end]


def test_register_ai_subscription_guards_empty_and_seeded_providers():
    body = _register_subscription_body()

    assert "$seed = @(_ai-subs-seed)" in body
    assert "if (-not $Provider -or $seed -contains $Provider -or -not (_ai-subs-allowed $Provider $seed)) { return }" in body


def test_register_ai_subscription_appends_only_new_providers():
    body = _register_subscription_body()

    assert "if ($cur -notcontains $Provider) {" in body
    assert "$cur += $Provider" in body
