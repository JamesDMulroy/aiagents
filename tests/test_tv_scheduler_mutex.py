from pathlib import Path


def test_scheduler_uses_global_mutex_name_variable():
    source = (Path(__file__).parents[1] / "src" / "scheduler.ps1").read_text(
        encoding="utf-8-sig"
    )

    assert "$script:AiSchedMutexName = 'Global\\AIAgentsScheduler'" in source
    assert "New-Object System.Threading.Mutex($false, $script:AiSchedMutexName)" in source
