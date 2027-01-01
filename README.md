# smooth-agy-limit

Zero-dependency **Windows PowerShell 5.1** scripts that periodically query `agy usage --json` and write a BOM-free JSON file formatted for **Smooth** (`fursonek/smooth`, `Settings -> AI limits -> Something else`).

Each Antigravity model group (`Gemini Models`, `Claude and GPT models`) is emitted as its own entry under `accounts`, giving each group a separate ring on Smooth's taskbar.

## Output Format

```json
{
  "accounts": [
    {
      "name": "Antigravity - Gemini Models",
      "windows": [
        {
          "label": "5h",
          "used": 3,
          "of": 100,
          "resets_at": "2027-01-01T11:06:15Z",
          "minutes": 300
        },
        {
          "label": "Weekly",
          "used": 35,
          "of": 100,
          "resets_at": "2027-01-06T11:30:59Z",
          "minutes": 10080
        }
      ]
    },
    {
      "name": "Antigravity - Claude and GPT models",
      "windows": [
        { "label": "5h", "used": 0, "of": 100, "minutes": 300 },
        { "label": "Weekly", "used": 0, "of": 100, "minutes": 10080 }
      ]
    }
  ]
}
```

Untouched buckets (`0%` used, where `agy` omits `reset_time`) are included with `used: 0`, `of: 100`, and `resets_at` omitted.

## Quick Start

### One-shot sync

```powershell
.\Sync-AntigravitySmooth.ps1 -Once -PassThru
```

Writes `antigravity-smooth.json` in this directory and prints the JSON to stdout.

### Continuous polling loop

```powershell
.\Sync-AntigravitySmooth.ps1 -IntervalSeconds 180
```

Polls every 3 minutes until stopped with `Ctrl+C`. If a poll fails, the last valid JSON file is preserved.

### Windows Task Scheduler (headless, no console flash)

```powershell
# Register a user-level task running every 3 minutes + at logon via conhost.exe --headless
.\Register-SmoothSyncTask.ps1

# Remove the scheduled task
.\Register-SmoothSyncTask.ps1 -Uninstall
```

## Connect to Smooth

1. Open Smooth **Settings -> AI limits -> Something else**.
2. Point it to:
   `C:\Users\Baconway\Documents\smooth-agy-limit\antigravity-smooth.json`
3. Smooth will periodically reload the file and show separate rings for each model group.

## CLI Options (`Sync-AntigravitySmooth.ps1`)

| Flag | Default | Description |
| :--- | :--- | :--- |
| `-OutputPath` | `.\antigravity-smooth.json` | Destination JSON file path |
| `-Once` | off | Run a single sync cycle and exit (default when `-IntervalSeconds 0`) |
| `-IntervalSeconds` | `0` | Continuous polling interval in seconds (`0` = run once) |
| `-Layout` | `Accounts` | `Accounts` (separate ring per group) or `Combined` (single merged ring) |
| `-NamePrefix` | `"Antigravity - "` | Prefix added to each group name in `Accounts` mode |
| `-CombinedName` | `"Antigravity"` | Top-level `name` in `Combined` mode |
| `-ResetFormat` | `Iso8601` | `Iso8601` (RFC 3339 string) or `UnixSeconds` (integer epoch seconds) |
| `-AgyPath` | auto | Explicit path to `agy.exe` |
| `-TimeoutSeconds` | `30` | Timeout for `agy usage --json` |
| `-PassThru` | off | Also print generated JSON to stdout |

## Tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Tests\Sync-AntigravitySmooth.Tests.ps1
```
