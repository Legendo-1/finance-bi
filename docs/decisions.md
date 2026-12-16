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

## Extract from SEC EDGAR (P2)

- **Source**: `company_tickers.json` (ticker → CIK) and the XBRL `companyfacts` API (all facts a company has ever reported, one JSON per company). Only the `us-gaap` taxonomy is loaded.
- **Incremental by accession number**: the API always returns the full history, but a filing never changes once filed. Facts whose accession number is already in `etl.loaded_filing` are skipped, so a re-run loads 0 rows. The cost saved is database work; the download itself is one request per company either way.
- **One transaction per company** inserts the facts *and* registers their filings, so a crash can never leave facts without a `loaded_filing` row (which would cause duplicates on the next run) or the other way round. One company failing does not stop the others; the run is logged as failed and can simply be re-run.
- **Fair access**: User-Agent with contact email from `.env`, max 8 requests/second (SEC limit is 10), retries with exponential backoff (honouring `Retry-After`) on 429/5xx and network errors, 30 s timeout. 4xx errors other than 429 are not retried.
- **Bulk insert** with pyodbc `fast_executemany`: ~30k rows per company in about a second.
- **Values parsed via `Decimal(str(x))`**, not straight from the JSON float, so 0.1 stays exactly 0.1.
- **Run log**: every run gets a row in `etl.etl_run_log` (status, rows loaded, errors) and a log file `logs/etl_YYYYMMDD.log`. Facts carry the `run_id` that loaded them.
- **Observed in the data**: 18–33k facts per company, filings since 2009, no duplicates on the natural key. The same quarter appears in several filings (e.g. MSFT Jul–Sep 2024 revenue in the 10-Q for that quarter and again as a comparative a year later) — handled in the core layer by taking the latest filed value.

## Tests for extract (P3)

- **Pure functions, no network or database**: `flatten_facts`, `new_facts` and `filings_of` are tested against a small hand-written JSON fixture in the SEC format (`tests/fixtures/companyfacts_small.json`) covering duration and instant facts, a restated comparative, a non-us-gaap fact that must be ignored, a float value and missing `fy`/`fp`/`frame`.
- **Throttle tested with a fake clock** (clock and sleep are injected), so spacing is asserted exactly and the tests run instantly.
- **Retry tested with a fake HTTP session**: backoff 1-2-4 s on 429/5xx/connection errors, `Retry-After` honoured, gives up after N attempts, 404 not retried.
- The database side of extract is verified by re-running it (second run loads 0 rows) rather than by unit tests.

## Company selection

- **Technology only**: 20 large US tech companies in 5 segments (Semiconductors: NVDA, AMD, QCOM, INTC, TXN; Memory & Storage: MU, SNDK, WDC, STX; Software: MSFT, ORCL; Internet & Media: GOOGL, META, NFLX, AMZN; Hardware & Devices: AAPL, TSLA, DELL, HPE, CSCO), listed in `data/companies.csv`. The "sector" dimension holds these segments, so cross-segment margin comparisons still work.
- **Many different fiscal year ends** (Jan/Feb NVDA, DELL; May ORCL; Jun/Jul MSFT, CSCO, WDC, STX, SNDK; Aug/Sep MU, AAPL, QCOM; Oct HPE; Dec the rest), several on 52/53-week calendars — a deliberate test of the calendar-quarter mapping.
- **Excluded on data grounds**:
  - *Foreign private issuers* such as TSMC (TSM) file an annual 20-F under IFRS in local currency, with no quarterly 10-Q and no us-gaap tags, so they cannot be compared quarter by quarter.
  - *Very recent listings* such as SpaceX (SPCX, listed 2026) have only one or two quarters of XBRL data.
  - *Commodities* such as gold have no financial statements; a price series would need another source and model.
- **Known breaks in history**: SanDisk (SNDK) was spun off from Western Digital in February 2025 and has quarterly revenue only from late 2023 (carve-out comparatives). Western Digital's figures after the spin-off exclude the flash business; recent comparatives are restated, older quarters are not, so its revenue series has a structural break.
- **Changing the list**: edit `data/companies.csv` and run `extract`; new companies are loaded in full, existing ones incrementally. Staging rows of removed companies are not deleted automatically — the core layer only uses companies in the list.
