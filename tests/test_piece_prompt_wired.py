from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_gate_uses_shared_prompt_builder():
    source = (ROOT / 'bin' / 'piece.ps1').read_text(encoding='utf-8')

    assert re.search(r"(?m)^\s*\.\s+\(Join-Path\s+\$PSScriptRoot\s+'piece-prompt\.ps1'\)", source)
    prompt_lines = re.findall(r'(?m)^\s*\$prompt\s*=.*$', source)
    assert len(prompt_lines) == 1
    assert all(re.search(rf'-{name}\s+', prompt_lines[0]) for name in
                ('Dir', 'Files', 'Check', 'ExecutionProse', 'Brief'))
    assert 'New-PiecePrompt' in prompt_lines[0]
    assert 'You are a worker doing ONE small' not in source
    assert '$header' not in source

    execution_start = source.index('$executionFile = $env:AIAGENTS_WORKER_EXECUTION_FILE')
    prompt_start = source.index(prompt_lines[0])
    assert 'Configured worker execution instructions file was not found' in source[execution_start:prompt_start]


def test_prompt_builder_is_loaded_for_prose_pieces():
    source = (ROOT / 'bin' / 'piece.ps1').read_text(encoding='utf-8')
    helper_line = next(index for index, line in enumerate(source.splitlines()) if 'piece-prompt.ps1' in line)
    check_line = next(index for index, line in enumerate(source.splitlines()) if 'IsNullOrWhiteSpace($Check)' in line)
    assert helper_line < check_line
