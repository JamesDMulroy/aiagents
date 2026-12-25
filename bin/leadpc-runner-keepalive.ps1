. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')
$tunnelServer = Get-AiSetting -Name 'tunnelServer' -Default ''
$gitCredentialsFile = Get-AiSetting -Name 'gitCredentialsFile' -Default ''
$runnerSpoolDir = Get-AiSetting -Name 'runnerSpoolDir' -Default ''
$runnerSpoolOwner = Get-AiSetting -Name 'runnerSpoolOwner' -Default ''
$runnerCloneBase = Get-AiSetting -Name 'runnerCloneBase' -Default ''
$runnerDefaultRepo = Get-AiSetting -Name 'runnerDefaultRepo' -Default ''
foreach ($settingName in 'tunnelServer', 'gitCredentialsFile', 'runnerSpoolDir', 'runnerSpoolOwner', 'runnerCloneBase') { if (-not (Get-Variable -Name $settingName -ValueOnly)) { Write-Output "Required setting $settingName is empty; see docs/SETTINGS.md"; exit 2 } }
$root = Get-AiSetting -Name 'runnerWorkDir' -Default (Join-Path $env:LOCALAPPDATA 'AIAgents\runner'); New-Item -ItemType Directory -Force $root | Out-Null
Start-Transcript -Path (Join-Path $root 'runner.log') -Append | Out-Null
$tokFile = $gitCredentialsFile
$pieceScript = if ($env:AIAGENTS_PIECE_SCRIPT) { $env:AIAGENTS_PIECE_SCRIPT } else { Join-Path $PSScriptRoot 'piece.ps1' }
function Get-Tok { ((Get-Content $tokFile | Where-Object { $_ -like 'FORGEJO_ADMIN_TOKEN=*' }) -split '=',2)[1].Trim().Trim('"') }
$running = @{}
while ($true) {
  foreach ($id in @($running.Keys)) { if ($running[$id].HasExited) {
      $d = "$root\$id"; $res = (Get-Content "$d.out" -Tail 1 -ErrorAction SilentlyContinue)
      git -C $d add -N . 2>$null; git -C $d diff | & ssh -o BatchMode=yes $tunnelServer "cat > $runnerSpoolDir/leadpc-done/$id.patch"
      "RESULT=$res" | & ssh -o BatchMode=yes $tunnelServer "cat > $runnerSpoolDir/leadpc-done/$id.result; chown $runnerSpoolOwner $runnerSpoolDir/leadpc-done/$id.*"
      Remove-Item -Recurse -Force $d, "$d.out", "$d.brief" -ErrorAction SilentlyContinue; $running.Remove($id) } }
  $cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
  $freeGB = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
  if ($running.Count -lt 2 -and $cpu -lt 90 -and $freeGB -gt 4) {
    $next = & ssh -o BatchMode=yes $tunnelServer "ls -tr $runnerSpoolDir/leadpc/*.job 2>/dev/null | head -1"
    if ($next) {
      $id = [IO.Path]::GetFileNameWithoutExtension($next.Trim())
      $job = & ssh -o BatchMode=yes $tunnelServer "cat $runnerSpoolDir/leadpc/$id.job; rm -f $runnerSpoolDir/leadpc/$id.job"
      $v = @{ ACCT='cj'; MODEL='luna'; REPO=$runnerDefaultRepo; BRANCH='main'; FILES=''; CHECK='exit 0' }
      foreach ($l in $job) { if ($l -match "^([A-Z]+)=(.*)$") { $v[$matches[1]] = $matches[2].Trim().Trim("'").Trim('"') } }
      if ($v.ACCT -notin 'cj','cf') { $v.ACCT = 'cj' }
      $d = "$root\$id"; $t = Get-Tok
      # The token travels in the environment, never on a command line other processes can read.
      $env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'http.extraHeader'; $env:GIT_CONFIG_VALUE_0 = "Authorization: token $t"; $t = $null
      try { git clone -q -b $v.BRANCH "$($runnerCloneBase.TrimEnd('/'))/$($v.REPO).git" $d 2>$null }
      finally { Remove-Item Env:GIT_CONFIG_COUNT, Env:GIT_CONFIG_KEY_0, Env:GIT_CONFIG_VALUE_0 -ErrorAction SilentlyContinue }
      & ssh -o BatchMode=yes $tunnelServer "cat $runnerSpoolDir/leadpc/$id.brief; rm -f $runnerSpoolDir/leadpc/$id.brief" | Set-Content "$d.brief" -Encoding utf8
      & ssh -o BatchMode=yes $tunnelServer "test -f $runnerSpoolDir/leadpc/$id.input && cat $runnerSpoolDir/leadpc/$id.input && rm -f $runnerSpoolDir/leadpc/$id.input" | Set-Content "$d\INPUT.md" -Encoding utf8
      $chk = $v.CHECK.Replace('"','\"'); $a = "-NoProfile -File `"$pieceScript`" -To $($v.ACCT) -Model $($v.MODEL) -Dir `"$d`" -Files `"$($v.FILES)`" -Check `"$chk`" -BriefFile `"$d.brief`""
      $running[$id] = Start-Process pwsh -ArgumentList $a -WindowStyle Hidden -PassThru -RedirectStandardOutput "$d.out"
    }
  }
  Start-Sleep -Seconds 30
}
