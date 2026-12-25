"""jimmy cannot open files, so the gate puts the text of the repo files a brief names into its prompt."""
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
BRIEF = 'docs/tools/alpha.md (NEW). Read bin/alpha.ps1 first, then bin/alpha.ps1 again. Not here: bin/missing.ps1, ../outside/secret.ps1.'


def reference(tmp_path, brief=BRIEF, skip='docs/tools/alpha.md', max_chars=12000):
    project = tmp_path / 'project'
    (project / 'bin').mkdir(parents=True, exist_ok=True)
    (project / 'docs/tools').mkdir(parents=True, exist_ok=True)
    (project / 'bin/alpha.ps1').write_text('param([int] $Count = 3)\n', encoding='utf-8')
    (project / 'bin/check.ps1').write_text('exit 0\n', encoding='utf-8')
    (project / 'docs/tools/alpha.md').write_text('old page\n', encoding='utf-8')
    (tmp_path / 'outside').mkdir(exist_ok=True)
    (tmp_path / 'outside/secret.ps1').write_text('outside the project\n', encoding='utf-8')
    script = tmp_path / 'call.ps1'
    script.write_text(
        "param($Dir, $Brief, $Skip, $MaxChars)\n"
        f". '{ROOT / 'bin/jimmy-reference.ps1'}'\n"
        "try { Get-JimmyReference -Dir $Dir -Brief $Brief -Skip ($Skip -split ',') -MaxChars $MaxChars } catch { \"REFUSED: $($_.Exception.Message)\"; exit 2 }\n",
        encoding='utf-8')
    done = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(script), str(project), brief, skip, str(max_chars)],
        capture_output=True, text=True, encoding='utf-8', creationflags=NO_WINDOW)
    return done.returncode, done.stdout


def test_a_named_file_of_the_project_is_given_once_with_its_text(tmp_path):
    code, text = reference(tmp_path)
    assert code == 0
    assert text.count('Contents of bin/alpha.ps1') == 1
    assert 'param([int] $Count = 3)' in text


def test_the_file_to_write_a_missing_file_and_a_file_outside_the_project_are_left_out(tmp_path):
    code, text = reference(tmp_path)
    assert code == 0
    assert 'old page' not in text and 'missing.ps1' not in text and 'outside the project' not in text


def test_a_skipped_file_such_as_the_check_script_is_left_out(tmp_path):
    code, text = reference(tmp_path, brief=BRIEF + ' Check: pwsh -File bin/check.ps1', skip='docs/tools/alpha.md,bin/check.ps1')
    assert code == 0 and 'Contents of bin/check.ps1' not in text and 'Contents of bin/alpha.ps1' in text


def test_a_brief_that_names_no_file_gives_nothing(tmp_path):
    code, text = reference(tmp_path, brief='Write a short page about queues.')
    assert code == 0 and text.strip() == ''


def test_more_text_than_the_limit_is_refused_and_names_the_file(tmp_path):
    code, text = reference(tmp_path, max_chars=10)
    assert code == 2 and 'bin/alpha.ps1' in text and '10' in text


def test_the_gate_puts_the_reference_in_the_prompt_of_a_new_conversation():
    source = (ROOT / 'bin/piece.ps1').read_text(encoding='utf-8')
    assert "jimmy-reference.ps1" in source
    assert 'Get-JimmyReference -Dir $Dir -Brief $Brief' in source
    prompt_line = next(line for line in source.splitlines() if '$task.prompt = $Brief.Trim() +' in line)
    assert '$jimmyReference' in prompt_line
