param([Parameter(Mandatory)][string]$Source)
$ErrorActionPreference='Stop'
function Parse-Source([string]$Path) {
 $tokens=$null;$errors=$null
 $ast=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$errors)
 if($errors.Count){throw ($errors|Out-String)}
 $ast
}
$newAst=Parse-Source $Source
$newFunction=$newAst.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-Dirty'},$true)
if(!$newFunction){throw 'Missing Get-Dirty function'}
$body=$newFunction.Extent.Text
$commands=@($newFunction.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst]},$true))
if(@($commands|Where-Object {$_.GetCommandName() -in @('git','git.exe','Start-Process')}).Count){throw 'Unsafe bare native launch remains; runtime probes refused'}
if($body -notmatch 'CreateNoWindow\s*=\s*\$true' -or $body -notmatch 'UseShellExecute\s*=\s*\$false' -or $body -notmatch 'RedirectStandardOutput\s*=\s*\$true' -or $body -notmatch 'RedirectStandardError\s*=\s*\$true'){throw 'Hidden redirected native launch contract missing; runtime probes refused'}
Invoke-Expression $body
function Invoke-TestGit([string]$Directory,[string[]]$Arguments) {
 $exe=(Get-Command git.exe -CommandType Application -All -ErrorAction Stop | Where-Object { $_.Source } | Select-Object -First 1).Source   
 $psi=[Diagnostics.ProcessStartInfo]::new($exe)
 $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
 foreach($arg in @('-C',$Directory)+$Arguments){$psi.ArgumentList.Add($arg)}
 $p=[Diagnostics.Process]::Start($psi)
 try{$o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync();$p.WaitForExit();if($p.ExitCode){throw $e.Result};$o.Result}finally{$p.Dispose()}
}
$scratch=Join-Path (Split-Path -Parent $Source) 'behavior fixture'
if(Test-Path -LiteralPath $scratch){throw 'Fresh fixture required'}
$null=New-Item -ItemType Directory -Path $scratch
$Dir=$scratch
if(@(Get-Dirty).Count -ne 0){throw 'Non-repo must return empty array'}
$null=Invoke-TestGit $scratch @('init','--quiet')
if(@(Get-Dirty).Count -ne 0){throw 'Clean repo must return empty array'}
[IO.File]::WriteAllText((Join-Path $scratch 'one file.txt'),'first')
[IO.File]::WriteAllText((Join-Path $scratch 'two.txt'),'second')
$actual=@(Get-Dirty)
if($actual.Count -ne 2 -or !($actual -match 'one file.txt') -or !($actual -match 'two.txt')){throw ('Porcelain lines changed: '+($actual|ConvertTo-Json -Compress))}
$bad=Join-Path (Split-Path -Parent $Source) 'invalid repo'
$null=New-Item -ItemType Directory -Path $bad -Force
[IO.File]::WriteAllText((Join-Path $bad '.git'), ('gitdir: '+(Join-Path $bad 'missing-git-dir')))
$Dir=$bad;$caught=$false
try{Get-Dirty|Out-Null}catch{$caught=$true;if($_.Exception.Message -notmatch '(?i)(git|repository|fatal)'){throw 'Git error lost diagnostic context'}}
if(!$caught){throw 'Git failure silently swallowed'}
'PASS: hidden launch controls, non-repo, clean repo, spaced filename lines and failure diagnostics'
