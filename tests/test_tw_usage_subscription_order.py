from pathlib import Path


SOURCE = (Path(__file__).parents[1] / "src" / "usage.ps1").read_text(encoding="utf-8-sig")


def test_subscription_seed_precedes_persisted_values_and_preserves_order():
    seed_start = SOURCE.index("function _ai-subs-seed")
    get_start = SOURCE.index("function Get-AiSubscriptions")
    get_end = SOURCE.index("function Register-AiSubscription")
    seed = SOURCE[seed_start:get_start]
    function = SOURCE[get_start:get_end]

    assert "@((Get-AiAccount) | ForEach-Object { $_.Provider })" in seed
    assert function.index("foreach ($s in (_ai-subs-seed))") < function.index(
        "Get-Content -LiteralPath $script:AiSubsFile"
    )
    assert function.count("$order.Contains") >= 2
    assert "$order.ToArray()" in function
