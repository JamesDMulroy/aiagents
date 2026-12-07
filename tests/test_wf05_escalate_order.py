from pathlib import Path
import re


QUEUE_SOURCE = Path(__file__).parents[1] / "bin" / "queue.ps1"


def test_escalate_documents_ordered_to_model_steps():
    source = QUEUE_SOURCE.read_text(encoding="utf-8")

    assert re.search(
        r'Escalate\s+\("to:model"\s+steps\s+tried\s+in\s+order\s+after\s+a\s+failure\)',
        source,
        re.IGNORECASE,
    )


def test_failure_advances_from_current_step_to_next_escalation_entry():
    source = QUEUE_SOURCE.read_text(encoding="utf-8")
    get_step = re.search(
        r"function\s+Get-Step\b(?P<body>.*?)\n}\s*\nfunction\s+Invoke-Piece",
        source,
        re.DOTALL,
    )
    complete = re.search(
        r"function\s+Complete-Piece\b(?P<body>.*?)\n}\s*\n(?:function|\$)",
        source,
        re.DOTALL,
    )

    assert get_step, "Get-Step body not found"
    assert complete, "Complete-Piece body not found"
    step_body = get_step.group("body")
    failure_body = complete.group("body")

    # Step zero is the original worker; incrementing the current index selects
    # the next escalation item, whose array index is step - 1.
    assert re.search(r"@\(\$P\.escalate\)\[\s*\[Math\]::Min\(\$P\.step,\s*@\(\$P\.escalate\)\.Count\)\s*-\s*1\s*\]", step_body)
    assert re.search(
        r"default\s*\{(?P<failure>.*?)\n\s*}\s*\n\s*}\s*\n\s*Save-Piece",
        failure_body,
        re.DOTALL,
    )
    failure = re.search(
        r"default\s*\{(?P<failure>.*?)\n\s*}\s*\n\s*}\s*\n\s*Save-Piece",
        failure_body,
        re.DOTALL,
    ).group("failure")
    assert re.search(r"\$P\.stepFails\s+-ge\s+2\s+-and\s+\$moreSteps", failure)
    assert re.search(r"\$P\.step\+\+", failure)
