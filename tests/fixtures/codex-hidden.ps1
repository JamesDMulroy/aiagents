param([Parameter(Mandatory)][string]$Source)
$ErrorActionPreference='Stop'
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$functions=@($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Parent -is [Management.Automation.Language.NamedBlockAst]},$true))
$hidden=$functions|Where-Object Name -eq 'Invoke-CodexHiddenNative'
if(!$hidden){throw 'Hidden native runner missing; unsafe baseline runtime refused'}
if($hidden.Extent.Text -notmatch 'CreateNoWindow\s*=\s*\$true' -or $hidden.Extent.Text -notmatch 'UseShellExecute\s*=\s*\$false'){throw 'Hidden creation contract missing; runtime refused'}
$root=Split-Path -Parent $Source
$bin=Join-Path $root 'bin';$null=New-Item -ItemType Directory -Path $bin
$modulePath=Join-Path $bin 'candidate.psm1'
[IO.File]::WriteAllText($modulePath,(($functions|ForEach-Object {$_.Extent.Text}) -join "`n"))
$module=Import-Module -Name $modulePath -PassThru -Force
$python=(Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$probe=Join-Path $root 'probe.json'
$savedHome=$env:CODEX_HOME
try {
 $env:CODEX_HOME='test account home'
 $program='import ctypes,json,os,sys; d={"console":ctypes.windll.kernel32.GetConsoleWindow(),"argv":sys.argv[2:],"stdin":sys.stdin.read(),"home":os.environ.get("CODEX_HOME")};open(sys.argv[1],"w",encoding="utf-8").write(json.dumps(d));print("NATIVE_STDOUT");print("NATIVE_STDERR",file=sys.stderr);sys.exit(7)'
 Invoke-CodexHiddenNative -FilePath $python -ArgumentList @('-I','-c',$program,$probe,'one two','quoted"arg','trailing\','') -InputText "first`nsecond"
 if($LASTEXITCODE -ne 7){throw 'Native exit code lost'}
 $data=[IO.File]::ReadAllText($probe)|ConvertFrom-Json
 if($data.console -ne 0){throw 'Child attached to console'}
 if(($data.argv|ConvertTo-Json -Compress) -cne (@('one two','quoted"arg','trailing\','')|ConvertTo-Json -Compress)){throw 'Native argument boundaries changed'}
 if($data.stdin -cne "first`nsecond" -or $data.home -cne 'test account home'){throw 'Native input or inherited home changed'}
 $caught=$false
 try{Invoke-CodexHiddenNative -FilePath (Join-Path $root 'missing-owned-exe.exe') -ArgumentList @()}catch{$caught=$true}
 if(!$caught){throw 'Failed native launch must throw'}
 # Do not launch the real Codex CLI or shim. Exercise routing with module-local
 # mocks after the native boundary itself has passed an actual Windows probe.
 $shims=Join-Path $root 'shims';$null=New-Item -ItemType Directory -Path $shims
 [IO.File]::WriteAllText((Join-Path $shims 'ai_gate_check.py'),'# never executed')
 & $module {
  $script:Calls=[Collections.Generic.List[object]]::new()
  $script:GateCode=0;$script:CliCode=9;$script:ThrowCli=$false
  function script:Get-CodexExePath { 'never-launch-this-codex.exe' }
  function script:Invoke-CodexHiddenNative {
   param([string]$FilePath,[object[]]$ArgumentList=@(),[AllowNull()][string]$InputText)
   $script:Calls.Add(@{exe=$FilePath;argv=@($ArgumentList);home=$env:CODEX_HOME;input=$InputText})
   if($FilePath -eq 'never-launch-this-codex.exe'){
    if($script:ThrowCli){throw 'owned test CLI failure'}
    $global:LASTEXITCODE=$script:CliCode
   }else{$global:LASTEXITCODE=$script:GateCode}
  }
  $env:AIAGENTS_SILENT='1';$env:CODEX_HOME='outer-home'
  _codex-run -CodexHome 'inner-home' -CodexArgs @('exec','--json','prompt with spaces')
  if($script:Calls.Count -ne 2){throw 'Automation must route BOTH gate and CLI through hidden boundary'}
  if($script:Calls[0].argv[0] -cne '-I' -or $script:Calls[0].argv[2] -cne 'codex'){throw 'Shim argument contract changed'}
  if($script:Calls[1].home -cne 'inner-home' -or $env:CODEX_HOME -cne 'outer-home' -or $LASTEXITCODE -ne 9){throw 'CLI code or account restoration lost'}
  if($script:Calls[1].argv -notcontains '--no-daemon' -or $script:Calls[1].argv -notcontains '--dangerously-bypass-approvals-and-sandbox' -or $script:Calls[1].argv -notcontains 'prompt with spaces'){throw 'Existing defaults or argument boundaries changed'}
  $script:Calls.Clear();$script:GateCode=2
  _codex-run -CodexHome 'inner-home' -CodexArgs @('exec','x')
  if($script:Calls.Count -ne 1 -or $LASTEXITCODE -ne 2 -or $env:CODEX_HOME -cne 'outer-home'){throw 'Gate refusal must prevent CLI launch and preserve account'}
  $script:Calls.Clear();$script:GateCode=0;$script:ThrowCli=$true;$caught=$false
  try{_codex-run -CodexHome 'inner-home' -CodexArgs @('exec','x')}catch{$caught=$true}
  if(!$caught -or $env:CODEX_HOME -cne 'outer-home'){throw 'Failed CLI launch must restore account'}
 }
 'PASS: native no-console, exact argv/stdin/env, exit/failure, hidden shim+CLI routing, refusal and account restoration'
}finally{
 if($null -eq $savedHome){Remove-Item Env:CODEX_HOME -ErrorAction SilentlyContinue}else{$env:CODEX_HOME=$savedHome}
 Remove-Module $module -Force
}
