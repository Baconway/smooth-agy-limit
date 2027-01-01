Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$syncScript = Join-Path $repoRoot "Sync-AntigravitySmooth.ps1"
$registerScript = Join-Path $repoRoot "Register-SmoothSyncTask.ps1"

. $syncScript

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Condition,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param(
        $Expected,
        $Actual,
        [Parameter(Mandatory = $true)]
        [string]$Message
    )
    if ($Expected -ne $Actual) {
        throw "Assertion failed: $Message (expected: '$Expected', actual: '$Actual')"
    }
}

function Invoke-Test {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [scriptblock]$Body
    )
    try {
        & $Body
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        Write-Host "[FAIL] $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

$liveSampleJson = @'
{
  "conversation_id": "",
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Gemini Models",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 0.65232176,
              "reset_time": "2027-01-06T11:30:59Z"
            },
            {
              "id": "gemini-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 0.96993333,
              "reset_time": "2027-01-01T11:06:15Z"
            }
          ]
        },
        {
          "name": "Claude and GPT models",
          "buckets": [
            {
              "id": "3p-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 1
            },
            {
              "id": "3p-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 1
            }
          ]
        }
      ]
    }
  }
}
'@
$liveSample = $liveSampleJson | ConvertFrom-Json

Invoke-Test "Live multi-group payload transforms into Accounts layout with sorted windows" {
    $json = ConvertTo-SmoothJson -UsageResponse $liveSample
    $parsed = $json | ConvertFrom-Json

    Assert-True ($parsed.accounts -is [array]) "accounts must be a JSON array"
    Assert-Equal 2 $parsed.accounts.Count "accounts count"

    $gemini = $parsed.accounts[0]
    Assert-Equal "Antigravity - Gemini Models" $gemini.name "Gemini account name"
    Assert-True ($gemini.windows -is [array]) "Gemini windows must be an array"
    Assert-Equal 2 $gemini.windows.Count "Gemini windows count"

    Assert-Equal "5h" $gemini.windows[0].label "Gemini first window should be 5h"
    Assert-Equal 3 $gemini.windows[0].used "Gemini 5h used%"
    Assert-Equal 100 $gemini.windows[0].of "Gemini 5h of"
    Assert-Equal 300 $gemini.windows[0].minutes "Gemini 5h minutes"
    Assert-Equal "2027-01-01T11:06:15Z" $gemini.windows[0].resets_at "Gemini 5h resets_at"

    Assert-Equal "Weekly" $gemini.windows[1].label "Gemini second window should be Weekly"
    Assert-Equal 35 $gemini.windows[1].used "Gemini weekly used%"
    Assert-Equal 100 $gemini.windows[1].of "Gemini weekly of"
    Assert-Equal 10080 $gemini.windows[1].minutes "Gemini weekly minutes"
    Assert-Equal "2027-01-06T11:30:59Z" $gemini.windows[1].resets_at "Gemini weekly resets_at"

    $thirdParty = $parsed.accounts[1]
    Assert-Equal "Antigravity - Claude and GPT models" $thirdParty.name "Claude/GPT account name"
    Assert-Equal 0 $thirdParty.windows[0].used "Claude/GPT 5h used%"
    Assert-Equal 100 $thirdParty.windows[0].of "Claude/GPT 5h of"
    Assert-Equal 300 $thirdParty.windows[0].minutes "Claude/GPT 5h minutes"
    Assert-Equal 0 $thirdParty.windows[0].PSObject.Properties.Match('resets_at').Count "Untouched 5h omits resets_at"
    Assert-Equal 0 $thirdParty.windows[1].used "Claude/GPT weekly used%"
    Assert-Equal 10080 $thirdParty.windows[1].minutes "Claude/GPT weekly minutes"
    Assert-Equal 0 $thirdParty.windows[1].PSObject.Properties.Match('resets_at').Count "Untouched weekly omits resets_at"
}

Invoke-Test "Single-group and single-window remain JSON arrays in PowerShell 5.1" {
    $single = (@'
{
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Only Group",
          "buckets": [
            { "window": "5h", "remaining_fraction": 0.5 }
          ]
        }
      ]
    }
  }
}
'@ | ConvertFrom-Json)

    $json = ConvertTo-SmoothJson -UsageResponse $single
    $parsed = $json | ConvertFrom-Json
    Assert-True ($parsed.accounts -is [array]) "single account must serialize as array"
    Assert-Equal 1 $parsed.accounts.Count "single account count"
    Assert-True ($parsed.accounts[0].windows -is [array]) "single window must serialize as array"
    Assert-Equal 1 $parsed.accounts[0].windows.Count "single window count"
    Assert-Equal 50 $parsed.accounts[0].windows[0].used "single window used%"
}

Invoke-Test "Fraction clamping handles out-of-range values" {
    $edge = (@'
{
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Edge",
          "buckets": [
            { "window": "15m", "remaining_fraction": -0.15 },
            { "window": "1h", "remaining_fraction": 0.0 },
            { "window": "2h", "remaining_fraction": 1.25 }
          ]
        }
      ]
    }
  }
}
'@ | ConvertFrom-Json)

    $parsed = (ConvertTo-SmoothJson -UsageResponse $edge) | ConvertFrom-Json
    Assert-Equal 100 $parsed.accounts[0].windows[0].used "negative remaining clamps to 100 used"
    Assert-Equal 100 $parsed.accounts[0].windows[1].used "zero remaining equals 100 used"
    Assert-Equal 0 $parsed.accounts[0].windows[2].used "over-1 remaining clamps to 0 used"
}

Invoke-Test "Combined layout and empty NamePrefix work as expected" {
    $combined = (ConvertTo-SmoothJson -UsageResponse $liveSample -Layout "Combined" -CombinedName "AGY") | ConvertFrom-Json
    Assert-Equal "AGY" $combined.name "Combined name"
    Assert-True ($combined.windows -is [array]) "Combined windows array"
    Assert-Equal 4 $combined.windows.Count "Combined windows count"
    Assert-Equal "Gemini Models - 5h" $combined.windows[0].label "Combined label 0"
    Assert-Equal "Claude and GPT models - Weekly" $combined.windows[3].label "Combined label 3"

    $noPrefix = (ConvertTo-SmoothJson -UsageResponse $liveSample -Layout "Accounts" -NamePrefix "") | ConvertFrom-Json
    Assert-Equal "Gemini Models" $noPrefix.accounts[0].name "Empty prefix yields raw group name"
}

Invoke-Test "UnixSeconds reset format converts RFC 3339 timestamps to epoch seconds" {
    $parsed = (ConvertTo-SmoothJson -UsageResponse $liveSample -ResetFormat "UnixSeconds") | ConvertFrom-Json
    $expected = [DateTimeOffset]::Parse("2027-01-01T11:06:15Z", [System.Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds()
    Assert-Equal $expected $parsed.accounts[0].windows[0].resets_at "UnixSeconds resets_at"
}

Invoke-Test "Extended and unknown window durations parse cleanly" {
    $m15 = Get-WindowMetadata -WindowCode "15m"
    Assert-Equal 15 $m15.Minutes "15m minutes"

    $h24 = Get-WindowMetadata -WindowCode "24h"
    Assert-Equal 1440 $h24.Minutes "24h minutes"

    $d30 = Get-WindowMetadata -WindowCode "30d"
    Assert-Equal 43200 $d30.Minutes "30d minutes"

    $daily = Get-WindowMetadata -WindowCode "daily"
    Assert-Equal 1440 $daily.Minutes "daily minutes"

    $monthly = Get-WindowMetadata -WindowCode "monthly"
    Assert-Equal 43200 $monthly.Minutes "monthly minutes"

    $custom = Get-WindowMetadata -WindowCode "custom" -BucketName "Burst Limit Remaining"
    Assert-Equal "Burst" $custom.Label "custom fallback label"
    Assert-Equal $null $custom.Minutes "custom minutes omitted"
}

Invoke-Test "BOM-free atomic write succeeds and failed sync preserves prior valid file" {
    $tmpDir = Join-Path $PSScriptRoot ".tmp-test"
    $testOut = Join-Path $tmpDir "antigravity-smooth.json"
    try {
        $okRes = Invoke-SyncCycle -OutputPath $testOut -Fetcher { $liveSample }
        Assert-True $okRes.Success "initial sync should succeed"
        Assert-True (Test-Path -LiteralPath $testOut -PathType Leaf) "output file created"

        $bytes = [System.IO.File]::ReadAllBytes($testOut)
        Assert-True ($bytes.Length -gt 10) "output file non-empty"
        $hasBom = ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Assert-True (-not $hasBom) "output file must not contain UTF-8 BOM"

        $priorContent = [System.IO.File]::ReadAllText($testOut)
        $failRes = Invoke-SyncCycle -OutputPath $testOut -Fetcher { throw "simulated network failure" } -WarningAction SilentlyContinue
        Assert-True (-not $failRes.Success) "failed sync should return Success=false"

        $afterContent = [System.IO.File]::ReadAllText($testOut)
        Assert-Equal $priorContent $afterContent "prior valid file preserved on error"
    }
    finally {
        if (Test-Path -LiteralPath $tmpDir) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Invoke-Test "Register-SmoothSyncTask.ps1 has valid PowerShell syntax" {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($registerScript, [ref]$tokens, [ref]$errors)
    Assert-Equal 0 $errors.Count "Register-SmoothSyncTask.ps1 parser errors"
}

Write-Host ""
Write-Host "Summary: $script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) {
    exit 1
}
exit 0
