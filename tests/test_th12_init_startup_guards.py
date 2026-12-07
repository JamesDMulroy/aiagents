from pathlib import Path


INIT_SCRIPT = Path(__file__).parents[1] / "bin" / "aipwsh-init.ps1"


def test_init_has_worker_startup_guards_before_interactive_initialization():
    source = INIT_SCRIPT.read_text(encoding="utf-8")

    assert "$env:AIAGENTS_SILENT" in source
    assert "$env:CLAUDECODE" in source
    assert "$env:CODEX_SANDBOX" in source
    assert "-match '^-(NonI|noni)'" in source
    assert "[Console]::IsInputRedirected" in source
    assert "[Console]::IsOutputRedirected" in source

    same_pid_guard = "if ($global:AiShellInitializedPid -eq $PID) { return }"
    assert same_pid_guard in source
    guard_index = source.index(same_pid_guard)
    assert guard_index < source.index(". (Join-Path $env:AIAGENTS_HOME 'bin\\aipwsh-profiles.ps1')")
    assert guard_index < source.index("Initialize-AiShellPanel")
