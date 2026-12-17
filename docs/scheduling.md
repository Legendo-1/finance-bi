# Scheduling the pipeline (Windows Task Scheduler)

`python -m pipeline run` runs the whole pipeline in order and stops at the first step that fails:

| Step | What it does | Typical time |
|---|---|---|
| `init-db` | Creates/upgrades `FinanceDW` from `sql/NNN_*.sql` (no-op when up to date) | 1 s (4 s on an empty server) |
| `extract` | Loads filings not seen before from SEC EDGAR into `stg.companyfacts` | 20 s (95 s on an empty database) |
| `load-guidance` | Replaces `stg.guidance` with `data/guidance.csv` | < 1 s |
| `transform` | Rebuilds the core layer (`core.usp_load_core`, one transaction) | 3–7 s |
| `dq` | Runs the 15 data quality checks | 4 s |

**Exit code**: 0 = success; 1 = a step failed (SQL Server unreachable, SEC error, bad guidance file, …) **or** a data quality check with severity `error` has findings. Warnings and info findings do not fail the run; they are reported in `dq.v_check_findings_latest` (and in Power BI).

**Recovery**: every step can be re-run safely (idempotent scripts, incremental extract by accession number, full rebuild of the core layer), so after a failure: read the log, fix the cause, run `python -m pipeline run` again. Reports never see a half-loaded core layer, because the rebuild is one transaction.

**Where to look**:
- `logs/etl_YYYYMMDD.log` — one file per day, every step with timings (console output goes to the same place).
- `etl.etl_run_log` — one row per step run (`run_type`, start/end, status, rows loaded, message).
- `dq.v_check_results_latest` / `dq.v_check_findings_latest` — the latest data quality results.
- Task Scheduler → the task → *Last Run Result*: `0x0` = OK, `0x1` = failed.

## How often

SEC data changes only when a company files: each company files a 10-Q or 10-K four times a year, mostly 3–6 weeks after the quarter ends. A daily run is cheap (≈ 30 s and ~21 requests to SEC when nothing is new), so new filings show up within a day. A weekly run is also fine for this purpose.

## Create the task (PowerShell)

Run in a normal PowerShell window from the repository root (no administrator rights needed):

```powershell
$repo     = (Get-Location).Path
$action   = New-ScheduledTaskAction -Execute "$repo\.venv\Scripts\python.exe" `
              -Argument "-m pipeline run" -WorkingDirectory $repo
$trigger  = New-ScheduledTaskTrigger -Daily -At 07:00
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
Register-ScheduledTask -TaskName "finance-bi pipeline" -Action $action -Trigger $trigger -Settings $settings `
  -Description "SEC EDGAR -> FinanceDW: extract, transform, data quality"
```

- The task runs as the current user, only while that user is logged on (Task Scheduler's default). That user's Windows login is what SQL Server sees (Windows authentication), so it needs no password stored anywhere.
- `-StartWhenAvailable` runs a missed run when the PC is next on (laptop asleep at 07:00).
- The venv's `python.exe` is called directly, so no activation is needed. Paths (`.env`, `data/`, `logs/`) are resolved from the package location, not the working directory.

Test it right away and check the result:

```powershell
Start-ScheduledTask -TaskName "finance-bi pipeline"
Get-ScheduledTaskInfo -TaskName "finance-bi pipeline" | Select-Object LastRunTime, LastTaskResult   # 0 = OK (wait ~30 s)
```

Remove it again:

```powershell
Unregister-ScheduledTask -TaskName "finance-bi pipeline" -Confirm:$false
```

## Same thing in the Task Scheduler GUI

1. *Create Task…* (not *Create Basic Task*), name `finance-bi pipeline`, *Run only when user is logged on*.
2. *Triggers* → *New…* → Daily, 07:00.
3. *Actions* → *New…* → Program: `<repo>\.venv\Scripts\python.exe`, Arguments: `-m pipeline run`, Start in: `<repo>`.
4. *Settings* → tick *Run task as soon as possible after a scheduled start is missed*; *Stop the task if it runs longer than* 1 hour.

## Running without being logged on

To run while nobody is logged on, choose *Run whether user is logged on or not* (GUI) or add
`-Principal (New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType S4U)` to `Register-ScheduledTask`.
S4U stores no password but gives the task no credentials for network shares; the pipeline needs only the local SQL Server and public HTTPS, so it should work, but this has not been tested here — use `Start-ScheduledTask` and check *Last Run Result* after setting it up. On a real server the task would run under a dedicated service account with a SQL login limited to `FinanceDW`.
