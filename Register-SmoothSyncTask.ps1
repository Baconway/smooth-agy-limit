[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 1440)]
    [int]$IntervalMinutes = 3,
    [string]$TaskName = "AntigravitySmoothUsageSync",
    [string]$OutputPath = "",
    [ValidateSet("Accounts", "Combined")]
    [string]$Layout = "Accounts",
    [string]$NamePrefix = "Antigravity - ",
    [ValidateSet("Iso8601", "UnixSeconds")]
    [string]$ResetFormat = "Iso8601",
    [switch]$Uninstall,
    [switch]$SkipInitialSync
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $PSScriptRoot "antigravity-smooth.json"
}

if ($Uninstall) {
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        Write-Host "Scheduled task '$TaskName' is not registered."
        return
    }

    if ($PSCmdlet.ShouldProcess($TaskName, "Unregister Windows Scheduled Task")) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Unregistered scheduled task '$TaskName'."
    }
    return
}

$syncScript = Join-Path $PSScriptRoot "Sync-AntigravitySmooth.ps1"
if (-not (Test-Path -LiteralPath $syncScript -PathType Leaf)) {
    throw "Exporter script not found: $syncScript"
}

$fullOutput = [System.IO.Path]::GetFullPath($OutputPath)
$conhost = Join-Path $env:SystemRoot "System32\conhost.exe"
$psArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$syncScript`" -Once -OutputPath `"$fullOutput`" -Layout $Layout -NamePrefix `"$NamePrefix`" -ResetFormat $ResetFormat"

if (Test-Path -LiteralPath $conhost -PathType Leaf) {
    $execBin = $conhost
    $execArgs = "--headless powershell.exe $psArgs"
}
else {
    $execBin = "powershell.exe"
    $execArgs = "-WindowStyle Hidden $psArgs"
}

if ($PSCmdlet.ShouldProcess($TaskName, "Register scheduled task every $IntervalMinutes minutes -> $fullOutput")) {
    $action = New-ScheduledTaskAction -Execute $execBin -Argument $execArgs
    $triggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $triggerRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 2)

    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $action `
        -Trigger @($triggerLogon, $triggerRepeat) `
        -Settings $settings `
        -Description "Periodically retrieves Antigravity model usage limits and writes Smooth taskbar JSON." `
        -Force | Out-Null

    Write-Host "Registered scheduled task '$TaskName' (every $IntervalMinutes min, output: $fullOutput)."

    if (-not $SkipInitialSync) {
        & $syncScript -Once -OutputPath $fullOutput -Layout $Layout -NamePrefix $NamePrefix -ResetFormat $ResetFormat
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $fullOutput -PathType Leaf)) {
            Write-Host "Initial sync completed: $fullOutput"
        }
        else {
            Write-Warning "Scheduled task was registered, but the initial sync did not complete cleanly."
        }
    }
}
