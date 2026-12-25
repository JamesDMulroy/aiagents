"""QC must have complete evidence even when the CLI preview is intentionally small."""
import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize('absolute_brief', [True, False])
def test_full_pack_preserves_brief_file_and_check_log(tmp_path, absolute_brief):
    project = tmp_path / 'project'
    project.mkdir()
    brief = project / 'brief.md'
    brief.write_text('BRIEF_START\n' + 'requirement\n' * 100 + 'BRIEF_END', encoding='utf-8')
    (project / 'result.md').write_text('FILE_START\n' + 'evidence\n' * 100 + 'FILE_END', encoding='utf-8')
    log = tmp_path / 'check.log'
    log.write_text('LOG_START\n' + 'validation\n' * 30 + 'LOG_END', encoding='utf-8')
    queue = tmp_path / 'queue'
    (queue / 'done').mkdir(parents=True)
    record = dict(id='review-one', seq=1, dir=str(project), files=['result.md'],
                  briefFile=str(brief) if absolute_brief else 'brief.md', check='exact-check-command',
                  attempts=1, history=[dict(to='test', model='test', log=str(log))])
    (queue / 'done' / 'review-one.json').write_text(json.dumps(record), encoding='utf-8')
    pwsh = shutil.which('pwsh')
    assert pwsh, 'PowerShell is required for the real queue CLI test'
    result = subprocess.run([pwsh, '-NoProfile', '-NonInteractive', '-File', str(ROOT / 'bin/queue.ps1'),
                             'pack', '-Queue', str(queue), '-Id', 'review-one', '-Full'],
                            capture_output=True, text=True,
                            creationflags=subprocess.CREATE_NO_WINDOW if os.name == 'nt' else 0)
    assert result.returncode == 0, result.stderr
    for marker in ('BRIEF_START', 'BRIEF_END', 'FILE_START', 'FILE_END', 'LOG_START', 'LOG_END',
                   'result.md', 'exact-check-command'):
        assert marker in result.stdout, marker
    assert '[cut]' not in result.stdout


@pytest.mark.parametrize('deletion_state', ['unstaged', 'staged', 'committed', 'unknown'])
def test_full_pack_preserves_intentional_git_deletion(tmp_path, deletion_state):
    project = tmp_path / 'project'
    project.mkdir()
    flags = subprocess.CREATE_NO_WINDOW if os.name == 'nt' else 0
    def git(*args):
        result = subprocess.run(['git', '-C', str(project), *args], capture_output=True, text=True, creationflags=flags)
        assert result.returncode == 0, result.stderr
        return result.stdout
    git('init')
    target = project / 'obsolete.txt'
    target.write_text('obsolete behavior\n', encoding='utf-8')
    git('add', 'obsolete.txt')
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-m', 'fixture')
    target.unlink()
    if deletion_state in ('staged', 'committed'):
        git('add', '-u')
    if deletion_state == 'committed':
        git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-m', 'remove obsolete behavior')
    brief = project / 'brief.md'
    brief.write_text('Remove obsolete.txt intentionally.', encoding='utf-8')
    log = tmp_path / 'check.log'
    log.write_text('deletion validated; exit 0', encoding='utf-8')
    queue = tmp_path / 'queue'
    (queue / 'done').mkdir(parents=True)
    record = dict(id='delete-one', seq=1, dir=str(project), files=['obsolete.txt'],
                  briefFile=str(brief), check='verify-deletion', attempts=1,
                  history=[dict(to='test', model='test', log=str(log))])
    if deletion_state == 'unknown':
        record['files'] = ['never-existed.txt']
    (queue / 'done' / 'delete-one.json').write_text(json.dumps(record), encoding='utf-8')
    result = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File',
                             str(ROOT / 'bin/queue.ps1'), 'pack', '-Queue', str(queue),
                             '-Id', 'delete-one', '-Full'], capture_output=True, text=True, creationflags=flags)
    if deletion_state == 'unknown':
        # An absent listed file is named in the pack as absent; it no longer aborts the pack.
        assert result.returncode == 0, result.stderr
        assert 'absent file (never-existed.txt)' in result.stdout
        assert 'deleted file mode' not in result.stdout
        return
    assert result.returncode == 0, result.stderr
    assert 'deleted file mode' in result.stdout
    assert '-obsolete behavior' in result.stdout
    assert 'deletion validated; exit 0' in result.stdout
