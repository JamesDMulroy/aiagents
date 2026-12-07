from pathlib import Path


SOURCE = (Path(__file__).parents[1] / "src" / "schedule.ps1").read_text(
    encoding="utf-8-sig"
)


def _function_body(name: str) -> str:
    start = SOURCE.index(f"function {name}")
    next_function = SOURCE.find("function ", start + len(f"function {name}"))
    return SOURCE[start:] if next_function == -1 else SOURCE[start:next_function]


def test_job_set_forces_property_updates():
    body = _function_body("_ai-job-set")
    assert "Add-Member" in body
    assert "-Force" in body


def test_job_get_checks_property_before_returning_value():
    body = _function_body("_ai-job-get")
    assert "$Job.PSObject.Properties[$Field]" in body
    assert "$Job.$Field" in body
    assert "return $null" in body
