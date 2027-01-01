[CmdletBinding()]
param(
    [string]$OutputPath = "",
    [switch]$Once,
    [ValidateRange(0, 86400)]
    [int]$IntervalSeconds = 0,
    [ValidateSet("Accounts", "Combined")]
    [string]$Layout = "Accounts",
    [string]$NamePrefix = "Antigravity - ",
    [string]$CombinedName = "Antigravity",
    [ValidateSet("Iso8601", "UnixSeconds")]
    [string]$ResetFormat = "Iso8601",
    [string]$AgyPath = "",
    [ValidateRange(5, 300)]
    [int]$TimeoutSeconds = 30,
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $PSScriptRoot "antigravity-smooth.json"
}

function Resolve-AgyExecutable {
    param(
        [string]$ExplicitPath = ""
    )

    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        if (Test-Path -LiteralPath $ExplicitPath -PathType Leaf) {
            return (Resolve-Path -LiteralPath $ExplicitPath).Path
        }
        throw "Specified agy executable not found: $ExplicitPath"
    }

    foreach ($cmdName in @("agy.exe", "agy")) {
        $cmd = Get-Command $cmdName -ErrorAction SilentlyContinue
        if ($null -ne $cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
            return $cmd.Source
        }
    }

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates += Join-Path $env:LOCALAPPDATA "agy\bin\agy.exe"
    }
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $candidates += Join-Path $env:USERPROFILE "AppData\Local\agy\bin\agy.exe"
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    throw "Could not locate agy.exe in PATH or %LOCALAPPDATA%\agy\bin\agy.exe. Specify -AgyPath explicitly."
}

function Invoke-AgyUsage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ExecutablePath,
        [int]$TimeoutSec = 30
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExecutablePath
    $psi.Arguments = "usage --json"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($null -eq $proc) {
            throw "Failed to start process: $ExecutablePath"
        }

        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $exited = $proc.WaitForExit($TimeoutSec * 1000)
        if (-not $exited) {
            try { $proc.Kill() } catch {}
            throw "agy usage --json timed out after $TimeoutSec seconds."
        }

        $proc.WaitForExit()
        $stdout = $outTask.GetAwaiter().GetResult()
        $stderr = $errTask.GetAwaiter().GetResult()
        $exitCode = $proc.ExitCode
    }
    finally {
        if ($null -ne $proc) {
            $proc.Dispose()
        }
    }

    if ($exitCode -ne 0) {
        throw "agy usage --json exited with code $exitCode. Stderr: $($stderr.Trim())"
    }

    if ([string]::IsNullOrWhiteSpace($stdout)) {
        throw "agy usage --json returned empty output."
    }

    $parsed = $stdout | ConvertFrom-Json
    if ($null -eq $parsed -or $parsed.PSObject.Properties.Match('status').Count -eq 0 -or $parsed.status -ne 'SUCCESS') {
        $statusVal = if ($null -ne $parsed -and $parsed.PSObject.Properties.Match('status').Count -gt 0) { [string]$parsed.status } else { "<missing>" }
        throw "agy usage --json did not return SUCCESS status (got: $statusVal)."
    }

    if ($null -eq $parsed.command -or $null -eq $parsed.command.data -or $null -eq $parsed.command.data.groups) {
        throw "agy usage --json response is missing command.data.groups."
    }

    return $parsed
}

function Get-WindowMetadata {
    param(
        [AllowNull()]
        [string]$WindowCode = "",
        [AllowNull()]
        [string]$BucketName = ""
    )

    $w = if ($null -eq $WindowCode) { "" } else { $WindowCode.Trim().ToLowerInvariant() }

    switch ($w) {
        "5h"      { return @{ Label = "5h"; Minutes = 300; SortMinutes = 300 } }
        "weekly"  { return @{ Label = "Weekly"; Minutes = 10080; SortMinutes = 10080 } }
        "daily"   { return @{ Label = "Daily"; Minutes = 1440; SortMinutes = 1440 } }
        "monthly" { return @{ Label = "Monthly"; Minutes = 43200; SortMinutes = 43200 } }
    }

    if ($w -match '^(\d+)m$') {
        $n = [int]$Matches[1]
        return @{ Label = "${n}m"; Minutes = $n; SortMinutes = $n }
    }
    if ($w -match '^(\d+)h$') {
        $n = [int]$Matches[1]
        $m = $n * 60
        return @{ Label = "${n}h"; Minutes = $m; SortMinutes = $m }
    }
    if ($w -match '^(\d+)d$') {
        $n = [int]$Matches[1]
        $m = $n * 1440
        return @{ Label = "${n}d"; Minutes = $m; SortMinutes = $m }
    }

    $fallbackLabel = ""
    if (-not [string]::IsNullOrWhiteSpace($BucketName)) {
        $fallbackLabel = ($BucketName -replace '\s*Limit Remaining\s*$', '').Trim()
    }
    if ([string]::IsNullOrWhiteSpace($fallbackLabel) -and -not [string]::IsNullOrWhiteSpace($WindowCode)) {
        $fallbackLabel = $WindowCode.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($fallbackLabel)) {
        $fallbackLabel = "Quota"
    }

    return @{ Label = $fallbackLabel; Minutes = $null; SortMinutes = [int]::MaxValue }
}

function Convert-ResetTimestamp {
    param(
        [AllowNull()]
        [string]$ResetTime = $null,
        [ValidateSet("Iso8601", "UnixSeconds")]
        [string]$Format = "Iso8601"
    )

    if ([string]::IsNullOrWhiteSpace($ResetTime)) {
        return $null
    }

    $trimmed = $ResetTime.Trim()
    $dto = [DateTimeOffset]::Parse(
        $trimmed,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AssumeUniversal
    )

    if ($Format -eq "UnixSeconds") {
        return [int64]$dto.ToUnixTimeSeconds()
    }

    return $trimmed
}

function ConvertTo-SmoothPayload {
    param(
        [Parameter(Mandatory = $true)]
        $UsageResponse,
        [ValidateSet("Accounts", "Combined")]
        [string]$Layout = "Accounts",
        [string]$NamePrefix = "Antigravity - ",
        [string]$CombinedName = "Antigravity",
        [ValidateSet("Iso8601", "UnixSeconds")]
        [string]$ResetFormat = "Iso8601"
    )

    if ($null -eq $UsageResponse.command -or $null -eq $UsageResponse.command.data -or $null -eq $UsageResponse.command.data.groups) {
        throw "Usage response is missing command.data.groups."
    }

    $groups = @($UsageResponse.command.data.groups)
    if ($groups.Count -eq 0) {
        throw "Usage response contains no quota groups."
    }

    $accountsList = New-Object System.Collections.Generic.List[object]
    $combinedWindowsList = New-Object System.Collections.Generic.List[object]

    foreach ($group in $groups) {
        $groupName = if ($group.PSObject.Properties.Match('name').Count -gt 0 -and -not [string]::IsNullOrWhiteSpace([string]$group.name)) {
            [string]$group.name
        }
        else {
            "Models"
        }

        $buckets = if ($group.PSObject.Properties.Match('buckets').Count -gt 0 -and $null -ne $group.buckets) {
            @($group.buckets)
        }
        else {
            @()
        }

        $indexed = New-Object System.Collections.Generic.List[object]
        $idx = 0
        foreach ($bucket in $buckets) {
            $rem = if ($bucket.PSObject.Properties.Match('remaining_fraction').Count -gt 0 -and $null -ne $bucket.remaining_fraction) {
                [double]$bucket.remaining_fraction
            }
            else {
                1.0
            }

            $clamped = [Math]::Min(1.0, [Math]::Max(0.0, $rem))
            $usedPct = [int][Math]::Round((1.0 - $clamped) * 100.0)

            $winCode = if ($bucket.PSObject.Properties.Match('window').Count -gt 0) { [string]$bucket.window } else { "" }
            $bName = if ($bucket.PSObject.Properties.Match('name').Count -gt 0) { [string]$bucket.name } else { "" }
            $meta = Get-WindowMetadata -WindowCode $winCode -BucketName $bName

            $label = if ($Layout -eq "Combined" -and $groups.Count -gt 1) {
                "$groupName - $($meta.Label)"
            }
            else {
                $meta.Label
            }

            $winObj = [ordered]@{
                label = $label
                used  = $usedPct
                of    = 100
            }

            $rawReset = if ($bucket.PSObject.Properties.Match('reset_time').Count -gt 0 -and $null -ne $bucket.reset_time) {
                [string]$bucket.reset_time
            }
            else {
                $null
            }

            $formattedReset = Convert-ResetTimestamp -ResetTime $rawReset -Format $ResetFormat
            if ($null -ne $formattedReset) {
                $winObj["resets_at"] = $formattedReset
            }

            if ($null -ne $meta.Minutes) {
                $winObj["minutes"] = [int]$meta.Minutes
            }

            $indexed.Add([pscustomobject]@{
                SortMinutes   = $meta.SortMinutes
                OriginalIndex = $idx
                Window        = $winObj
            })
            $idx++
        }

        $sorted = @($indexed | Sort-Object -Property SortMinutes, OriginalIndex)
        $groupWindows = New-Object System.Collections.Generic.List[object]
        foreach ($item in $sorted) {
            $groupWindows.Add($item.Window)
        }

        if ($Layout -eq "Accounts") {
            $accountsList.Add([ordered]@{
                name    = "$NamePrefix$groupName"
                windows = $groupWindows.ToArray()
            })
        }
        else {
            foreach ($w in $groupWindows) {
                $combinedWindowsList.Add($w)
            }
        }
    }

    if ($Layout -eq "Accounts") {
        return [ordered]@{
            accounts = $accountsList.ToArray()
        }
    }

    return [ordered]@{
        name    = $CombinedName
        windows = $combinedWindowsList.ToArray()
    }
}

function ConvertTo-SmoothJson {
    param(
        [Parameter(Mandatory = $true)]
        $UsageResponse,
        [ValidateSet("Accounts", "Combined")]
        [string]$Layout = "Accounts",
        [string]$NamePrefix = "Antigravity - ",
        [string]$CombinedName = "Antigravity",
        [ValidateSet("Iso8601", "UnixSeconds")]
        [string]$ResetFormat = "Iso8601"
    )

    $payload = ConvertTo-SmoothPayload -UsageResponse $UsageResponse -Layout $Layout -NamePrefix $NamePrefix -CombinedName $CombinedName -ResetFormat $ResetFormat
    return [string]($payload | ConvertTo-Json -Depth 10)
}

function Write-Utf8NoBomAtomic {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $dir = [System.IO.Path]::GetDirectoryName($fullPath)
    if (-not [string]::IsNullOrEmpty($dir) -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $suffix = [Guid]::NewGuid().ToString("N").Substring(0, 8)
    $tempPath = "$fullPath.$PID.$suffix.tmp"

    try {
        [System.IO.File]::WriteAllText($tempPath, $Content, $utf8NoBom)
        Move-Item -LiteralPath $tempPath -Destination $fullPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-SyncCycle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,
        [ValidateSet("Accounts", "Combined")]
        [string]$Layout = "Accounts",
        [string]$NamePrefix = "Antigravity - ",
        [string]$CombinedName = "Antigravity",
        [ValidateSet("Iso8601", "UnixSeconds")]
        [string]$ResetFormat = "Iso8601",
        [string]$AgyPath = "",
        [int]$TimeoutSeconds = 30,
        [scriptblock]$Fetcher = $null
    )

    try {
        if ($null -ne $Fetcher) {
            $usage = & $Fetcher
        }
        else {
            $exe = Resolve-AgyExecutable -ExplicitPath $AgyPath
            $usage = Invoke-AgyUsage -ExecutablePath $exe -TimeoutSec $TimeoutSeconds
        }

        $json = ConvertTo-SmoothJson -UsageResponse $usage -Layout $Layout -NamePrefix $NamePrefix -CombinedName $CombinedName -ResetFormat $ResetFormat
        Write-Utf8NoBomAtomic -Path $OutputPath -Content ($json + [Environment]::NewLine)

        return [pscustomobject]@{
            Success = $true
            Json    = $json
        }
    }
    catch {
        Write-Warning "[$(Get-Date -Format o)] Antigravity Smooth sync failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success = $false
            Json    = $null
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($IntervalSeconds -gt 0 -and -not $Once) {
        while ($true) {
            $res = Invoke-SyncCycle `
                -OutputPath $OutputPath `
                -Layout $Layout `
                -NamePrefix $NamePrefix `
                -CombinedName $CombinedName `
                -ResetFormat $ResetFormat `
                -AgyPath $AgyPath `
                -TimeoutSeconds $TimeoutSeconds

            if ($PassThru -and $res.Success) {
                Write-Output $res.Json
            }

            Start-Sleep -Seconds $IntervalSeconds
        }
    }
    else {
        $res = Invoke-SyncCycle `
            -OutputPath $OutputPath `
            -Layout $Layout `
            -NamePrefix $NamePrefix `
            -CombinedName $CombinedName `
            -ResetFormat $ResetFormat `
            -AgyPath $AgyPath `
            -TimeoutSeconds $TimeoutSeconds

        if ($PassThru -and $res.Success) {
            Write-Output $res.Json
        }

        if (-not $res.Success) {
            exit 1
        }
    }
}
