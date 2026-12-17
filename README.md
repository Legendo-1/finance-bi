# finance-bi

Quarterly financials for 20 US technology companies: extracted from SEC EDGAR, modelled in a SQL Server
data warehouse and reported in Power BI, with data quality checks at every load.

**Why**: the SEC publishes every listed company's reported figures as XBRL data, but not in a shape you can
chart. Facts are reported year-to-date, restated in later filings, labelled by 20 different fiscal calendars
and tagged differently from company to company. This project turns them into one comparable quarterly table
(revenue, gross profit, operating income, net income, operating cash flow, capex) and compares actual revenue
with each company's own guidance.

| | |
|---|---|
| Companies | 20 in 5 segments: Semiconductors (NVDA, AMD, QCOM, INTC, TXN), Memory & Storage (MU, SNDK, WDC, STX), Software (MSFT, ORCL), Internet & Media (GOOGL, META, NFLX, AMZN), Hardware & Devices (AAPL, TSLA, DELL, HPE, CSCO) |
| Data | 511,538 XBRL facts from 1,261 filings → 679 company-quarters, 2018 Q1 – 2026 Q4 |
| Guidance | 50 quarterly revenue ranges (NVDA, AMD, QCOM, META, INTC) from earnings releases |
| Stack | Python 3 (`requests`, `pyodbc`), SQL Server 2025 Express (T-SQL), Power BI Desktop |

## Screenshots

<!-- Add after building the report (docs/powerbi.md), e.g.:
![Overview](docs/img/overview.png)
![Company detail](docs/img/company_detail.png)
![Actual vs guidance](docs/img/guidance.png)
![Data quality](docs/img/data_quality.png)
-->
*Screenshots of the four report pages (Overview, Company detail, Actual vs guidance, Data quality) will be
added here.* The report is a Power BI Project in [`powerbi/`](powerbi/) (text files, no data: open
`finance-bi.pbip` and refresh), specified in [docs/powerbi.md](docs/powerbi.md).

## Data flow

```mermaid
flowchart LR
    subgraph SEC["SEC EDGAR API"]
        T["company_tickers.json"]
        F["companyfacts (XBRL JSON)"]
    end
    G["data/guidance.csv<br/>(hand-checked)"]
    C["data/companies.csv"]

    subgraph PY["Python: python -m pipeline"]
        X["extract<br/>throttle, retry,<br/>new filings only"]
        L["load-guidance"]
    end

    subgraph DW["SQL Server: FinanceDW"]
        STG["stg<br/>raw facts as delivered"]
        CORE["core<br/>dimensions + quarterly facts<br/>(T-SQL views and procedures)"]
        DQ["dq<br/>15 checks per run"]
        ETL["etl<br/>run log, loaded filings"]
    end

    PBI["Power BI<br/>4 report pages"]

    T --> X
    F --> X
    C --> X
    X --> STG
    G --> L --> STG
    STG -->|transform| CORE
    CORE -->|dq| DQ
    X -.-> ETL
    CORE --> PBI
    DQ --> PBI
```

| Layer | Contents |
|---|---|
| `stg` | `companyfacts` (one row per XBRL fact, unchanged), `company`, `guidance` |
| `core` | `dim_company`, `dim_sector`, `dim_date` (calendar quarters), `tag_mapping`; `v_metric_period` → `v_metric_quarter` (long, with lineage) → `fact_financials` (wide); `fact_guidance`; views for Power BI |
| `dq` | `check_results`, `check_findings` per run; `*_latest` views for the report |
| `etl` | `etl_run_log` (every step of every run), `loaded_filing` (accession numbers already loaded) |

## How to run

Requirements: Windows, Python 3.11+, SQL Server Express (`.\SQLEXPRESS`, Windows authentication),
ODBC Driver 18 for SQL Server, Power BI Desktop for the report.

```powershell
python -m venv .venv
.venv\Scripts\Activate.ps1
pip install -r requirements.txt
Copy-Item .env.example .env       # then set SEC_USER_AGENT to "<app name> <your email>" (SEC requires it)
python -m pipeline check          # configuration and SQL Server connectivity
python -m pipeline run            # init-db → extract → load-guidance → transform → dq
```

`run` builds everything from an empty server in about 2–3 minutes (mostly downloading 20 JSON files from the
SEC) and exits 1 at the first failing step or on an error-severity data quality finding. A re-run loads only
new filings. The steps can also be run one by one:

| Command | What it does |
|---|---|
| `python -m pipeline init-db` | Creates/upgrades `FinanceDW` from the numbered scripts in `sql/` (idempotent) |
| `python -m pipeline extract [--ticker X ...]` | Loads filings not loaded before into `stg.companyfacts` |
| `python -m pipeline load-guidance` | Replaces `stg.guidance` with `data/guidance.csv` ([docs/guidance.md](docs/guidance.md)) |
| `python -m pipeline transform` | Rebuilds dimensions and facts in one transaction (`core.usp_load_core`) |
| `python -m pipeline dq` | Runs the data quality checks; exit 1 on errors |
| `pytest` | 27 unit tests (no network or database) |
| `python -m pipeline test-sql` | SQL tests for the quarterly logic and the DQ checks (rolled back) |

Scheduling with Windows Task Scheduler: [docs/scheduling.md](docs/scheduling.md).
Power BI: open `powerbi/finance-bi.pbip` and refresh ([docs/powerbi.md](docs/powerbi.md)).

## Design decisions

The full list, with what was tried and checked, is in [docs/decisions.md](docs/decisions.md). The main ones:

- **Transforms in T-SQL, Python only for extract and orchestration.** The logic lives next to the data,
  in versioned, idempotent scripts, and is tested in SQL. No pandas, no ORM: four Python dependencies.
- **Layers as schemas** (`stg` → `core` → `dq`, plus `etl`): raw facts are kept unchanged as an audit
  trail, so new metrics need no re-download.
- **Incremental extract by accession number.** The API always returns a company's full history; a filing
  never changes once filed, so only facts from unseen filings are inserted — in the same transaction that
  records the filing. The core layer is fully rebuilt each run (small data, always consistent).
- **Year-to-date → quarter.** Cash flow is only reported year-to-date and no filing reports Q4 on its own:
  a quarter is YTD(n) − YTD(n−1) with the same start date, Q4 = full year − nine months, preferred over a
  reported Q4 (Oracle tagged full-year figures as Q4 for five years).
- **Restatements:** per tag and period, the latest value filed within 18 months of the period end (original
  or next year's comparative), so a full year restated years later for a divestiture is not combined with
  nine months on the old basis.
- **One calendar axis for 20 fiscal calendars.** Each fiscal quarter is mapped to the calendar quarter
  containing most of its days (NVIDIA's Aug–Oct quarter → Q3); fiscal labels are derived from the fiscal
  year end, never from the filing's `fy`/`fp` fields, which describe the filing, not the fact.
- **Tag mapping with priorities** (`core.tag_mapping`): companies switch tags over time (e.g. after ASC 606),
  and overlapping tags were checked to give the same values.
- **Lineage for every number:** each quarterly value records its tag, method and source filing(s); the report
  links to the filing on EDGAR.
- **Data quality as part of the load:** 15 checks with severity. `error` (wrong data) fails the run;
  `warning` marks known limits of the source and is shown in the report. Every check is proven by a SQL test
  that injects broken data and expects it to fire.
- **Power BI imports a star schema** and does no transformations; measures are like-for-like (a margin only
  divides by the revenue of companies that report the numerator).

## Data quality

The latest run: 15 checks, 0 errors, 4 checks with warnings, 106 findings — all explained in
[docs/decisions.md](docs/decisions.md#data-quality-p8). Figures were spot-checked against the filings, e.g.
Apple Q4 FY2024 revenue 94,930 MUSD (derived as full year − nine months), Microsoft Q1 FY2025 65,585,
NVIDIA Q3 FY2025 35,082 (guidance 32,500 ± 2%).

## Known limitations

- **Divestitures break some series.** Restated and original figures can mix: Dell Q4 FY2021 revenue derives
  to 18,558 MUSD vs 26,112 reported (VMware spin-off; flagged as `mixed_restatement`). Western Digital
  (flash spin-off) and SanDisk (data from late 2023) have structural breaks.
- **Only the `us-gaap` taxonomy** is loaded. Company-specific tags are not, so Oracle (no cost of revenue)
  and HPE after 2020 have no gross profit, and NVIDIA has no capex for its Q4s 2018–2022.
- **Calendarisation is approximate**: companies whose fiscal quarters end in another month are compared up
  to a month or two apart.
- **Guidance** is collected by hand for five companies (GAAP revenue range only); `data/guidance.csv` must
  be updated after each earnings release.
- **Extract downloads each company's full history** every run (the API has no delta endpoint); incremental
  loading saves database work, not download.
- **Single machine**: Windows authentication, local SQL Server Express, Task Scheduler; no CI. The DAX
  measures are not unit-tested; [docs/powerbi.md](docs/powerbi.md) lists expected values to check them against.

## Repository layout

| Path | Contents |
|---|---|
| `src/pipeline/` | Python package: SEC client, extract, guidance loader, SQL script runner, orchestration, CLI |
| `sql/` | Numbered, idempotent scripts: database, schemas, tables, views, stored procedures, DQ checks |
| `sql/tests/` | SQL tests (synthetic data in a rolled-back transaction) |
| `tests/` | pytest unit tests and a small companyfacts fixture |
| `data/` | `companies.csv` (tickers, names, segments), `guidance.csv` and its template — no downloaded data |
| `docs/` | Design decisions, Power BI specification, guidance data, scheduling |
| `powerbi/` | Power BI Project: semantic model in TMDL (tables, relationships, measures) and the report |

Data: SEC EDGAR (public domain, accessed under the SEC's fair-access rules). This is a portfolio
project, not investment advice.
