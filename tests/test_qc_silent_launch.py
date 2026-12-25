"""QC must never launch a console process outside its hidden-process boundary."""
import os, shutil, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def test_no_direct_console_commands(tmp_path):
    # Parse executable command AST nodes, not prose/comments or substring matches.
    script = tmp_path / 'inspect.ps1'
    script.write_text('''param($Source)
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$bad=@($ast.FindAll({param($a) $a -is [Management.Automation.Language.CommandAst] -and $a.GetCommandName() -match '^(pwsh|powershell|cmd|python|node)(\\.exe)?$'},$true))
if($bad.Count){throw ($bad.Extent.Text -join "`n")}
''',encoding='utf-8')
    result=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/qc-tick.ps1')],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert result.returncode == 0, result.stderr

def test_generated_qc_check_uses_explicit_interpreters(tmp_path):
    script=tmp_path/'generated-check.ps1'
    script.write_text(r'''param($Source,$Validator)
$ErrorActionPreference='Stop'
. $Validator
$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$null,[ref]$null)
$helper=$ast.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Invoke-QcHiddenPwsh'},$true)
Invoke-Expression $helper.Extent.Text
$snapshotBase64='e30='
$assignment=$ast.Find({param($a) $a -is [Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$check'},$true)
if(-not $assignment){throw 'QC check builder missing'}
Invoke-Expression $assignment.Extent.Text
Assert-CheckCommandSafe $check
''',encoding='utf-8')
    result=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),
        str(ROOT/'bin/qc-tick.ps1'),str(ROOT/'bin/check-command.ps1')],capture_output=True,text=True,
        creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert result.returncode==0,result.stdout+result.stderr


def test_top_level_review_processes_have_lifetime_ownership():
    source = (ROOT / 'bin/qc-tick.ps1').read_text(encoding='utf-8')
    assert source.index('Protect-AiCommand $startInfo') < source.index('$process.Start()')
    launches = [line for line in source.splitlines() if 'Invoke-QcHiddenPwsh -' in line
                and '$check =' not in line]
    assert launches and all('Invoke-QcHiddenPwsh -UseBroker ' in line for line in launches)
