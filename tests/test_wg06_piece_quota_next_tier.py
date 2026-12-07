from pathlib import Path


def test_quota_refusal_names_next_tier_for_selected_worker():
    source = (Path(__file__).resolve().parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert "$next = @{ oc = 'cf or cj'; cc = 'cj or cf'; cf = 'cj'; cj = 'cf' }[$To]" in source
    assert 'if ($rows) { Refuse ("$To $($rows[0].What) quota is at $($rows[0].Pct)% (resets in $($rows[0].Left)). Use $next.' in source
