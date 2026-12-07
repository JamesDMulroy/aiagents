param(
    [string] $Settings,
    [string] $QueueName,
    [string] $PieceId,
    [string] $ItemId,
    [string] $Stage,
    [string] $LogFile
)

function Split-StageHookCommand {
    param([string] $CommandLine)

    $parts = [System.Collections.Generic.List[string]]::new()
    $value = [System.Text.StringBuilder]::new()
    $quoted = $false
    foreach ($character in $CommandLine.ToCharArray()) {
        if ($character -eq '"') {
            $quoted = -not $quoted
        } elseif ([char]::IsWhiteSpace($character) -and -not $quoted) {
            if ($value.Length -gt 0) {
                [void] $parts.Add($value.ToString())
                [void] $value.Clear()
            }
        } else {
            [void] $value.Append($character)
        }
    }
    if ($value.Length -gt 0) {
        [void] $parts.Add($value.ToString())
    }
    return $parts
}

function Write-StageHookFailure {
    param(
        [string] $Path,
        [string] $StageName,
        [string] $Piece,
        [string] $Reason
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $directory = [System.IO.Path]::GetDirectoryName($fullPath)
    if ($directory) {
        [void] [System.IO.Directory]::CreateDirectory($directory)
    }
    $line = '{0} stage-hook: failed {1} {2} {3}{4}' -f [DateTime]::UtcNow.ToString('o'), $StageName, $Piece, $Reason, [Environment]::NewLine
    [System.IO.File]::AppendAllText($fullPath, $line)
}

try {
    if (-not [System.IO.File]::Exists($Settings)) {
        exit 0
    }

    $configuration = Get-Content -LiteralPath $Settings -Raw | ConvertFrom-Json
    $commandLine = [string] $configuration.onStage
    if ([string]::IsNullOrWhiteSpace($commandLine)) {
        exit 0
    }

    $timeoutSeconds = 60
    if ($null -ne $configuration.onStageTimeoutSec) {
        $timeoutSeconds = [double] $configuration.onStageTimeoutSec
    }
    $command = @(Split-StageHookCommand $commandLine)
    if ($command.Count -eq 0) {
        exit 0
    }

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $command[0]
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    for ($index = 1; $index -lt $command.Count; $index++) {
        [void] $startInfo.ArgumentList.Add([string] $command[$index])
    }
    foreach ($argument in @($QueueName, $PieceId, $ItemId, $Stage)) {
        [void] $startInfo.ArgumentList.Add([string] $argument)
    }

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            Write-StageHookFailure $LogFile $Stage $PieceId 'could not start'
            exit 0
        }

        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        $milliseconds = [int] [Math]::Max(0, [Math]::Min([int]::MaxValue, $timeoutSeconds * 1000))
        if (-not $process.WaitForExit($milliseconds)) {
            if (-not $process.HasExited) {
                $process.Kill()
            }
            $process.WaitForExit()
            [void] $output.Result
            [void] $errors.Result
            Write-StageHookFailure $LogFile $Stage $PieceId 'timed out'
        } else {
            [void] $output.Result
            [void] $errors.Result
            if ($process.ExitCode -ne 0) {
                Write-StageHookFailure $LogFile $Stage $PieceId ('exit code {0}' -f $process.ExitCode)
            }
        }
    } finally {
        $process.Dispose()
    }
} catch {
    try {
        Write-StageHookFailure $LogFile $Stage $PieceId $_.Exception.Message
    } catch {
    }
}

exit 0
