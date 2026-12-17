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

## Tag mapping and dimensions (P4)

- **`core.tag_mapping (metric, tag, priority)`**: for each company and period, the mapped tag with the lowest priority number that has a value wins. Companies switch tags over time (NVDA moved from `RevenueFromContractWithCustomerExcludingAssessedTax` to `Revenues` in 2023, Alphabet in 2025); priorities keep the series continuous. The mapping is seeded by `sql/006_tag_mapping.sql`, which is its single source of truth (replaced on every `init-db`).
- **Tag choices were checked against the data**, not assumed:
  - Where two mapped revenue/cost tags cover the same period from 2018 on, their values are identical (except Tesla 2018 rounding, < 0.01%).
  - Pre-2018 values under the old `SalesRevenueNet` tag (ASC 605) differ from restated ASC 606 values; the newer tags have priority. Oracle's periods up to Feb 2018 also differ by ~1% between tags — known limitation for 2018 Q1.
  - AMD's `CostOfGoodsAndServiceExcludingDepreciationDepletionAndAmortization` is left out: it excludes amortisation of acquired intangibles, so it is not the GAAP cost of sales.
  - Operating cash flow uses the total, not the continuing-operations variant (AMD reports both after a divestment). The continuing-operations tag is priority 2, only for periods without a total (Intel's 2018 10-Qs; added in P8 after the missing-metric check found the gap).
  - Gross profit stays NULL for Oracle (no cost of revenue reported) and HPE after 2020 (cost of sales only in company-specific extension tags, which the companyfacts API does not include).
- **Business key for companies is the CIK**, not the ticker (tickers change: FB → META). Surrogate keys (`company_key`, `sector_key`) are kept stable: the load updates existing rows, inserts new ones and deletes companies removed from `companies.csv`.
- **Fiscal year end month** is derived from the latest 10-K (end date of its latest ~1-year period), taking the month of `end − 15 days` so 52/53-week years ending in the first days of a month count as the previous month (Dell's year ends around 1 Feb → January).
- **`dim_date` at calendar-quarter grain** (2018–2027) with `quarter_seq = year × 4 + quarter − 1`: consecutive integers, so "same quarter last year" is `quarter_seq − 4` and trailing twelve months is `quarter_seq − 3 … quarter_seq`, without needing a day-level date table in Power BI.
- **Display names** come from `data/companies.csv` (the SEC names are often upper case, e.g. "MICROSOFT CORP"); the SEC name is kept as `sec_name`.
- **`python -m pipeline transform`** runs the core stored procedures in dependency order and logs the run in `etl.etl_run_log`. Each procedure uses one transaction with `XACT_ABORT ON`, so a failure leaves the previous state intact.

## Quarterly facts (P5)

- **Long view → wide table**: `core.v_metric_quarter` has one row per company / calendar quarter / metric with full lineage (method, tag, quarter start/end, source accession number and filed date, and for derived values the accession number subtracted). `core.usp_load_fact_financials` pivots it into `core.fact_financials`, one row per company and quarter, the shape Power BI works best with.
- **Restatements**: for each tag and period, the latest value filed within 18 months after the period end wins, i.e. the original filing or the comparative a year later; later copies are used only for periods never filed within 18 months. 8-K and proxy facts are ignored. (Revised in P8, see below; originally "latest filed wins".)
- **YTD → quarter**: cash flow is only reported year-to-date, and no filing reports Q4 on its own. A quarter is `YTD(n) − YTD(n−1)` with the same start date; Q4 is full year − nine months.
- **Q4 prefers full year − nine months over a reported 3-month Q4 value**: the annual figures in a 10-K are audited, while 3-month Q4 values come from an unaudited quarterly note and are sometimes tagged wrongly — Oracle tagged its full-year revenue as Q4 revenue for FY2018–2022, which made the four quarters sum to ~1.7× the year. For Q1–Q3 a directly reported 3-month value is preferred.
- **Calendar quarter = the one containing the quarter's midpoint** (most of its days). NVIDIA's Aug–Oct quarter becomes calendar Q3, the way analysts calendarise it; 52/53-week quarters ending on e.g. 1 October still land in Q3. (An earlier "end date − 15 days" rule put NVIDIA, Cisco, HPE and Dell one quarter late.)
- **Fiscal year/quarter** are computed from the company's fiscal year end month, not from the filing's `fy`/`fp`. Checked against the 10-Q that first reported each quarter: 863 of 883 agree, and all 20 differences are errors in SEC's `fy`/`fp` (e.g. NVIDIA's quarter ending 26 Apr 2020 is Q1 FY2021, SEC says fy 2020; two Dell 10-Qs carry `fp = FY`).
- **Gross profit** = `GrossProfit` if tagged, else revenue − cost of revenue (`gross_profit_is_derived = 1`); NULL when neither exists (Oracle, HPE after 2020).
- **Values are stored in USD** (base units); Power BI formats them as millions/billions.
- **One transaction for the whole core rebuild** (`core.usp_load_core`): delete facts → load dimensions → load facts. Reports never see a half-loaded state, and companies removed from `companies.csv` can be deleted despite the foreign keys.
- **Verified**: Apple Q4 FY2024 revenue 94,930 / operating cash flow 26,811 / net income 14,736 MUSD (all full year − nine months); Microsoft Q1–Q2 FY2025 revenue 65,585 / 69,632 and operating cash flow 34,180 / 22,291; NVIDIA Q3 FY2025 revenue 35,082. 679 company-quarters, no duplicates, no gaps, identical result on re-run.
- **Known limitation — mixed restatements**: when a company divests a business, later filings restate earlier periods, but not all at once, so a quarter can mix the two bases. Dell FY2021 (VMware spin-off): the quarters sum to 1.9 bn less than the year, and Q4 = restated full year − original nine months = 18,558 MUSD (reported: 26,112). Rounding differences of ±1 MUSD between quarters and years also occur. The data quality checks report these (P8).

## SQL test for the quarterly logic (P6)

- **`sql/tests/test_ytd_to_quarter.sql`** inserts synthetic facts for a fake company (fiscal year ending in September) inside a transaction, checks `core.v_metric_quarter` and `core.fact_financials`, then rolls back — the database is unchanged. Run with `python -m pipeline test-sql`; it prints PASS/FAIL per check and fails (non-zero exit) if any check fails.
- **Each trap found in the real data has a case**: cash flow reported only year-to-date (Q2 = H1 − Q1, Q3 = 9M − H1, Q4 = FY − 9M), a restated comparative (latest filed wins), a mis-tagged Q4 equal to the full year (Oracle), an 8-K fact (ignored), a tag switch (priority-2 tag used), derived gross profit, and calendar/fiscal labels for a non-December fiscal year.
- **The test was shown to catch regressions**: with the earlier rule (a reported Q4 beats FY − 9M) the Oracle case fails (470 instead of 140).
- Why SQL and not pytest: the logic lives in a SQL view, so it is tested where it runs, against the real schema, without mocking.

## Revenue guidance (P7)

- **Source**: quarterly revenue guidance from earnings releases (8-K exhibit 99.1) for NVIDIA, AMD, Qualcomm, Meta and Intel, 10 releases each (Jul 2024 – Nov 2026). Kept in `data/guidance.csv` — the only hand-maintained input — and documented in `docs/guidance.md`.
- **Drafted semi-automatically, verified by hand**: releases fetched from SEC, outlook sentence parsed per company, every value compared with a manual reading, each row carries its source sentence and URL so a reviewer can check it in seconds. The parser was a one-off helper and is not part of the pipeline: press-release wording changes too often for a parser to be trusted unattended.
- **All 50 rows verified against the releases** (range, fiscal quarter, release date), re-downloaded from SEC on 2026-12-17: no differences.
- **GAAP range**, because actuals are GAAP (Qualcomm Q2 FY25 is the one case where GAAP and non-GAAP guidance differ).
- **Keyed by the fiscal quarter the guidance is for**, as companies state it. The calendar quarter is computed from the fiscal year end month, so it also works for quarters not yet reported; the formula was checked to give the same calendar quarter as the midpoint rule for all 679 reported company-quarters.
- **Stored in USD base units** like the actuals, with low, high and midpoint. If a quarter is entered twice, the most recently issued guidance wins; duplicates, unknown tickers and low > high are left to the DQ checks rather than rejected by the loader (the loader only validates types and reports the line number).
- **Result**: 45 of 50 guided quarters have actuals (the other 5 are the current quarter), all with matching fiscal labels. No company missed its range; 27 beat the top of it and 18 landed within it — the guidance is conservative. (First written as 24/21: a counting error, corrected in P8; the data did not change.)

## Data quality (P8)

- **Restatement rule revised** after the checks were drafted: a 10-K repeats the full year two years back, and after a divestiture that copy is restated (WDC without flash, Dell without VMware) while the nine-month figures are not. "Latest filed wins" then gave Q4 = restated full year − original nine months: WDC Q4 FY2023 revenue −3,391 MUSD (reported: 2,672) and Dell Q4 FY2020 16,693 (reported: 24,032). Now the latest value filed within 18 months after the period end wins (original or next year's comparative). 31 of ~4,000 values changed; all spot checks are unchanged; a test case covers it.
- **No date rule fixes every case**: Dell FY2021 still mixes bases (full year restated within 13 months, nine months not), and a "first reported" rule just moves the break to FY2022, because the spin-off happened mid-year. A tried fallback ("if only one side was restated, use both as first reported") fixed FY2021 but broke FY2022, so it was dropped. Instead `core.v_metric_quarter.mixed_restatement` flags derived quarters where exactly one side of the subtraction was restated by more than 1%, and DQ reports them for a manual check against the earnings release.
- **`dq.usp_run_checks @run_id`** runs 15 checks and stores one row per check in `dq.check_results` (severity, description, number of findings) and one row per finding in `dq.check_findings` (company, quarter, metric, readable detail). History is kept per run; `dq.v_check_results_latest` / `dq.v_check_findings_latest` show the newest run for Power BI. Findings have no foreign keys so they never block the dimension rebuild.
- **Severity decides what fails a run**: `error` = the data is wrong (duplicates, fiscal/calendar mismatch, negative revenue or capex, invalid or unmatched guidance); `warning` = needs a look, usually a known limit of the source (quarters vs full year, mixed restatements, odd margins, missing metrics or quarters, stale companies, guidance without actuals); `info` = expected (guidance for quarters not reported yet). `python -m pipeline dq` exits 1 if any error-severity check has findings.
- **Current result**: 0 errors; 106 findings, all explained: Dell and WDC quarter-vs-year differences (divestitures), 17 mixed-restatement values to verify (9 company-quarters; of those checked, only Dell Q4 FY2021 is wrong), Micron's negative gross margin in 2023 (real: inventory write-downs), SanDisk's −111% operating margin (impairment), missing gross profit for Oracle and HPE, missing capex for NVIDIA Q4s 2018–2022 (full-year capex only in a company-specific tag), SanDisk's first quarters, 5 guided quarters not reported yet.
- **Checks were tuned on the real data**, not guessed: the full-year comparison skips trailing-twelve-month figures (Amazon reports them in its 10-Qs and they look like full years); tolerance max(2 MUSD, 0.5%) absorbs rounding; margin bounds leave real downturns visible as warnings.
- **`sql/tests/test_dq_checks.sql`** inserts a fake company with deliberately broken data inside a transaction (negative Q4, quarters ≠ year, restated full year, 150% margin, gap, wrong fiscal label, bad guidance, unknown ticker, duplicate) and expects every check to fire, then rolls back. Shown to catch regressions: with the negative-revenue check disabled the test fails.
- **Performance**: `v_metric_quarter` derives quarters with `LAG()` over periods with the same start date instead of a self-join, which evaluated the base view several times; 9 s → 2.5 s with identical values. The DQ procedure reads each view once into a temp table.

## Orchestration (P9)

- **`python -m pipeline run`** = init-db → extract → load-guidance → transform → dq, each logged as its own row in `etl.etl_run_log`, plus timings per step in `logs/etl_YYYYMMDD.log`.
- **Fail fast, recover by re-running**: the run stops at the first failing step and exits 1. No step needs cleanup after a failure (idempotent scripts, incremental extract by accession number, core rebuilt in one transaction), so "fix and run again" is the whole recovery procedure. An exception before a step can log its own failure (e.g. SQL Server unreachable) is caught and counted as a failure.
- **A data quality `error` fails the run** (exit 1) after the data has been loaded: the facts are already committed, but the scheduler shows a failed run, so someone looks before the numbers are trusted. Warnings do not fail it — they are known limits of the source and are shown in the report instead.
- **`init-db` is the first step**, so the same command works on an empty server and after a schema change (the scripts are no-ops when up to date, 1 s).
- **Plain Python, no orchestration tool**: five steps in a fixed order on one machine need no Airflow/SSIS; Windows Task Scheduler runs the command (`docs/scheduling.md`), and its exit code is the alert.
- **Verified**: dropped `FinanceDW`, ran `pipeline run` on the empty server: exit 0 in 109 s, 511,538 facts, 679 company-quarters identical value-by-value to before, DQ 0 errors / 106 findings as in P8. Second run: 0 new rows, 28 s. Forced failures: unknown SQL Server instance → exit 1 at init-db; a guidance row with low > high → exit 1 at dq (`guidance_invalid_range`). Unit tests check step order, stop at the first failure and exception handling.
- **Dell Q4 FY2021 stays as derived** (18,558 MUSD vs 26,112 reported) with the `mixed_restatement` warning, rather than a manual override table: overrides are hand-maintained data that would need their own sources and checks, for one known quarter. The warning makes the limitation visible in the report.

## Power BI model (P10)

- **Specification in `docs/powerbi.md`**: model, relationships, every DAX measure, four pages (Overview, Company detail, Actual vs guidance, Data quality) and the expected values to check the finished report against.
- **Import mode, no Power Query transformations**: ~5,000 rows. Two views (`sql/013_powerbi_views.sql`) give Power BI what the tables lack: `core.v_pbi_company` folds the segment into the company (a plain star, every fact one step from each dimension) and `core.v_pbi_metric_lineage` exposes the derivation of each quarterly value with links to the EDGAR filings. Business logic stays in SQL, where it is versioned and tested.
- **Star schema**: `Company` and `Date` are shared by `Financials`, `Guidance`, `Lineage` and `DQ Findings`; one-directional many-to-one relationships only.
- **No built-in time intelligence**: the date dimension is at quarter grain (one calendar axis for 20 fiscal calendars), so `SAMEPERIODLASTYEAR` and friends do not apply. Year-over-year and trailing twelve months shift `quarter_seq` (consecutive integers) instead.
- **"Latest quarter" is computed, not hard-coded**: `Date[Relative Quarter]` = 0 for the latest calendar quarter all 20 companies have reported (2026 Q4 has only Oracle so far), so the report moves forward by itself after a refresh.
- **Like-for-like aggregation**: margins divide by revenue only where the numerator exists (Oracle and HPE have no gross profit; otherwise the Software margin would be Microsoft's gross profit over Microsoft's and Oracle's revenue); YoY and TTM FCF margin only use companies with values in both periods/measures; TTM is blank unless all four quarters exist; free cash flow needs both OCF and capex in the same quarter (NVIDIA's missing Q4 capex would otherwise show OCF as FCF).
- **Actual vs guidance is compared per company-quarter, then aggregated**, grouping by the dimension columns (which filter both fact tables). Result: 27 quarters above the range, 18 within, 0 below; actuals 4.6% above the midpoint on average.
- **Report pages are text too** (PBIR: one `visual.json` per visual, with its fields and visual-level filters), so a change to a chart is a readable diff. "Latest full quarter" visuals filter `Relative Quarter = 0` rather than a fixed quarter, so the report moves forward after each load without editing.
- **Amounts are scaled by the measures' format strings** (`$#,0,,,.0 "bn"`) instead of per-visual display units, so every table, card and axis shows billions consistently; visuals set display units to None to avoid scaling twice.
- **The report is a Power BI Project (`.pbip`), not a `.pbix`**: the semantic model is stored as TMDL text files (one file per table, measures as readable DAX), so changes show up in `git diff` and can be reviewed like code; the data cache is gitignored, so no imported data is committed. Server and database are model parameters. Verified after a refresh in Power BI Desktop by querying its engine (DAX over ADOMD.NET): all 42 expected values in `docs/powerbi.md` section 5 match the SQL results — row counts, overview and segment figures, Apple/Microsoft/NVIDIA spot values, guidance tallies and data quality counts.

## Final check (P11)

- **Clean build from an empty server**: dropped `FinanceDW`, ran `python -m pipeline run`: exit 0 in 146 s (extract 132 s, mostly the 20 downloads; network-dependent), 511,538 facts from 1,261 filings, 679 company-quarters with a checksum identical to the database before the drop, DQ 0 errors / 106 findings. A second run loaded 0 rows. pytest (27) and the SQL tests pass.
- A first attempt failed at extract with a transient network error to sec.gov: the retries (1-2-4-8 s) gave up, the run stopped with exit 1 and logged the failure, and re-running was the whole recovery — as designed.
- **Repository**: only code, SQL, documentation, the two hand-maintained CSVs and a small test fixture have ever been committed; no `.env`, logs, downloaded data or `.pbix`.
