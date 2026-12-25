"""The emitted worker prompt must permit its silent test plumbing without opening files."""
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def emitted_header(tmp_path, monkeypatch, files, *, create_instructions=True, configured=True, expected_exit=0):
    instructions = tmp_path / 'execution.txt'
    if create_instructions:
        instructions.write_text('LOCAL_EXECUTION_SENTINEL: use the configured hidden adapter.', encoding='utf-8')
    if configured:
        monkeypatch.setenv('AIAGENTS_WORKER_EXECUTION_FILE', str(instructions))
    else:
        monkeypatch.delenv('AIAGENTS_WORKER_EXECUTION_FILE', raising=False)
        monkeypatch.setenv('LOCALAPPDATA', str(tmp_path))
    script = r'''
$ErrorActionPreference = 'Stop'
$source = Get-Content -LiteralPath $env:PIECE_SOURCE -Raw
$begin = $source.IndexOf('# ---- the brief the worker sees')
$end = $source.IndexOf('# ---- scope baseline', $begin)
if ($begin -lt 0 -or $end -le $begin) { throw 'worker prompt region not found' }
$Dir = $env:PIECE_TEST_DIR
$Files = @($env:PIECE_TEST_FILES | ConvertFrom-Json)
$Check = 'python -m pytest tests/test_example.py -q'
$Brief = 'TASK_SENTINEL'
. (Join-Path (Split-Path $env:PIECE_SOURCE) 'piece-prompt.ps1')
Invoke-Expression $source.Substring($begin, $end - $begin)
[Console]::Write($prompt)
'''
    env = dict(os.environ, PIECE_SOURCE=str(ROOT / 'bin/piece.ps1'),
               PIECE_TEST_DIR=str(tmp_path), PIECE_TEST_FILES=json.dumps(files))
    result = subprocess.run([shutil.which('pwsh') or 'pwsh.exe', '-NoProfile',
                             '-NonInteractive', '-Command', script],
                            env=env, capture_output=True, text=True,
                            creationflags=subprocess.CREATE_NO_WINDOW if os.name == 'nt' else 0)
    assert result.returncode == expected_exit, result.stdout + result.stderr
    return result.stdout + result.stderr


def test_worker_receives_explicit_interpreters_and_local_execution_settings(tmp_path, monkeypatch):
    prompt = emitted_header(tmp_path, monkeypatch, ['src/example.py'])
    assert 'pwsh -NoProfile -NonInteractive -File' in prompt
    assert 'python.exe' in prompt
    assert 'LOCAL_EXECUTION_SENTINEL' in prompt
    assert prompt.index('LOCAL_EXECUTION_SENTINEL') < prompt.index('TASK_SENTINEL')
    assert 'shell association' in prompt.lower()


def test_worker_may_create_ignored_execution_artifacts_without_expanding_source_scope(tmp_path, monkeypatch):
    prompt = emitted_header(tmp_path, monkeypatch, ['src/example.py'])
    assert '.tmp' in prompt
    assert 'request' in prompt.lower() and 'log' in prompt.lower()
    assert 'gitignored' in prompt.lower()
    assert 'src/example.py' in prompt
    assert 'Never stop a process you did not start' in prompt


def test_test_repair_scope_does_not_forbid_editing_the_explicitly_assigned_test(tmp_path, monkeypatch):
    prompt = emitted_header(tmp_path, monkeypatch, ['tests/test_example.py'])
    assert 'Do not create, edit or skip the test.' not in prompt
    assert 'unless' in prompt.lower() and 'listed' in prompt.lower()
    assert 'skip' in prompt.lower()


def test_explicit_missing_execution_file_fails_closed(tmp_path, monkeypatch):
    output = emitted_header(tmp_path, monkeypatch, ['src/example.py'],
                            create_instructions=False, expected_exit=1)
    assert 'Configured worker execution instructions file was not found' in output
    assert 'TASK_SENTINEL' not in output


def test_unconfigured_private_file_is_optional_for_public_installation(tmp_path, monkeypatch):
    prompt = emitted_header(tmp_path, monkeypatch, ['src/example.py'],
                            create_instructions=False, configured=False)
    assert 'TASK_SENTINEL' in prompt
    assert 'explicit interpreters' in prompt
    assert 'Never open a visible window' in prompt

def test_gate_owns_check_execution_instead_of_prompting_a_bare_native_launch(tmp_path, monkeypatch):
    prompt = emitted_header(tmp_path, monkeypatch, ['src/example.py'])
    assert 'When done, run:' not in prompt
    assert 'The gate runs the check named below' in prompt
    assert 'Do not launch the check yourself' in prompt
    assert 'python -m pytest tests/test_example.py -q' in prompt
