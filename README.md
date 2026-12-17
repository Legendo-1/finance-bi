# finance-bi

Financial data for 20 US-listed technology companies (5 segments: semiconductors, memory & storage, software, internet & media, hardware & devices; 5 years of quarterly data), extracted from SEC EDGAR, modelled in a SQL Server data warehouse, and reported in Power BI.

> Work in progress — full documentation (data flow, design decisions, how to run, limitations) will be added as the project is built.

## Quick start

Requirements: Windows, Python 3.11+, SQL Server Express (`.\SQLEXPRESS`), ODBC Driver 18 for SQL Server.

```powershell
python -m venv .venv
.venv\Scripts\Activate.ps1
pip install -r requirements.txt
Copy-Item .env.example .env   # then set SEC_USER_AGENT to "<app name> <your email>"
python -m pipeline check
python -m pipeline init-db   # create FinanceDW, schemas and tables (safe to re-run)
python -m pipeline extract   # load new SEC filings into staging (incremental)
python -m pipeline load-guidance  # load data/guidance.csv (see docs/guidance.md)
python -m pipeline transform # rebuild the core layer (dimensions, facts) from staging
python -m pipeline dq        # data quality checks (exit 1 on errors; results in dq.*)
python -m pipeline run     # all of the above in order (init-db → extract → load-guidance → transform → dq);
                            # exit 1 on the first failure — for scheduled runs, see docs/scheduling.md
pytest                       # unit tests (no network or database needed)
python -m pipeline test-sql   # SQL tests: quarterly logic and DQ checks (rolled back, DB unchanged)
```

## Repository layout

| Folder | Contents |
|---|---|
| `src/pipeline/` | Python extract/orchestration code |
| `sql/` | Numbered, re-runnable SQL scripts (schemas, tables, procedures) |
| `tests/` | pytest tests |
| `data/` | `companies.csv` (selected tickers, display names, segments) and templates — no downloaded data |
| `docs/` | Design decisions and Power BI specification |
