from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_oc_run_refuses_direct_prompt_runs_with_piece_gate_message_and_code():
    script = (ROOT / "bin" / "oc-run.ps1").read_text(encoding="utf-8")

    prompt_branch = script.split("if ($Prompt -or $PromptFile) {", 1)[1].split("}", 1)[0]

    assert "headless runs now go through the piece gate" in prompt_branch
    assert "piece.ps1" in prompt_branch
    assert "exit 2" in prompt_branch


def test_ai_routing_guide_requires_piece_gate_for_headless_coding_runs():
    guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert "How to call each AI headless: through the piece gate" in guide
    assert "Every coding piece for **oc, cj or cf** goes through one script." in guide
    assert "piece.ps1" in guide
