# Design decisions

Short notes on what was built and why, phase by phase.

## Project setup

- **`src/` layout + `pip install -e .`**: the package is importable the same way from the CLI (`python -m pipeline`), tests and scheduled jobs, without path hacks.
- **Minimal dependencies** (`pyodbc`, `requests`, `python-dotenv`, `pytest`): transformations run as T-SQL inside SQL Server, so pandas/ORMs are not needed. Fewer dependencies = easier to install and explain.
- **Configuration in `.env`** (gitignored) with a committed `.env.example`: secrets and machine-specific settings stay out of version control.
- **Windows authentication** to local SQL Server Express: no passwords stored anywhere. `TrustServerCertificate=yes` because the local dev instance uses a self-signed certificate (ODBC Driver 18 encrypts by default).

## Database and staging (P1)

- **Explicit collation `Latin1_General_100_CI_AS`** on `FinanceDW`: the server default `Danish_Norwegian_CI_AS` treats "aa" as "å", which would break sorting and matching of tickers and XBRL tags. Script 001 fails loudly if the database exists with another collation.
- **Recovery model SIMPLE**: the warehouse can be rebuilt from the source, so point-in-time restore is not needed and the log stays small.
- **Schemas as layers**: `stg` (raw, as delivered), `core` (modelled for reporting), `dq` (data quality results), `etl` (run log and loaded filings).
- **Numbered, idempotent scripts** (`IF OBJECT_ID(...) IS NULL`, `CREATE OR ALTER`) run in order by `python -m pipeline init-db`, a small replacement for `sqlcmd` that splits on `GO` like SSMS. Each script starts with `USE`, so it also runs unchanged in SSMS. Re-running is safe, so no migration-tracking table is needed.
- **`stg.companyfacts`**: one row per XBRL fact, unchanged. Surrogate `fact_id` as clustered key (append-only inserts); the natural key (cik, taxonomy, tag, unit, accn, period_end, period_start) is enforced by a unique index as a second guard against loading a filing twice. `period_start` is NULL for instant (balance sheet) facts.
- **Money as `decimal(28,6)`**, never `float`: exact values, so sums and differences (YTD → quarter) don't drift.
- **CIK stored as `int`**: the 10-digit zero-padding is only a URL format.
- **`fy`/`fp` kept in staging but not trusted later**: they describe the filing, not the fact (prior-year comparatives carry the current filing's fiscal year).
- **`stg.guidance` has no key constraint** on purpose: it holds hand-entered data, and duplicates are reported by DQ checks instead of failing the load.
