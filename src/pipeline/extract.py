"""Extract: SEC companyfacts -> stg.companyfacts, incrementally by accession number.

The companyfacts API always returns a company's full history. A filing (accession number) never
changes once filed, so only facts from accession numbers not yet in etl.loaded_filing are inserted.
"""
from __future__ import annotations

import csv
import logging
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Iterable

import pyodbc

from .config import PROJECT_ROOT, get_settings
from .db import connect
from .sec import SecClient

log = logging.getLogger(__name__)

COMPANIES_CSV = PROJECT_ROOT / "data" / "companies.csv"
TAXONOMY = "us-gaap"
SCALE = Decimal("0.000001")  # matches decimal(28,6) in stg.companyfacts


@dataclass(frozen=True)
class Fact:
    cik: int
    taxonomy: str
    tag: str
    unit: str
    period_start: date | None  # None for instant (point-in-time) facts
    period_end: date
    val: Decimal
    accn: str
    fy: int | None
    fp: str | None
    form: str
    filed: date
    frame: str | None


def read_tickers(path: Path = COMPANIES_CSV) -> list[str]:
    with path.open(newline="", encoding="utf-8") as f:
        return [row["ticker"].strip().upper() for row in csv.DictReader(f) if row["ticker"].strip()]


def flatten_facts(cik: int, companyfacts: dict[str, Any], taxonomy: str = TAXONOMY) -> list[Fact]:
    """Turn the nested companyfacts JSON (taxonomy -> tag -> unit -> [facts]) into one row per fact."""
    out: list[Fact] = []
    for tag, tag_data in companyfacts.get("facts", {}).get(taxonomy, {}).items():
        for unit, rows in tag_data.get("units", {}).items():
            for r in rows:
                out.append(Fact(
                    cik=cik,
                    taxonomy=taxonomy,
                    tag=tag,
                    unit=unit,
                    period_start=date.fromisoformat(r["start"]) if r.get("start") else None,
                    period_end=date.fromisoformat(r["end"]),
                    # via str() so a JSON float like 0.1 becomes exactly 0.1, not 0.1000000000000000055...
                    val=Decimal(str(r["val"])).quantize(SCALE),
                    accn=r["accn"],
                    fy=r.get("fy"),
                    fp=r.get("fp"),
                    form=r["form"],
                    filed=date.fromisoformat(r["filed"]),
                    frame=r.get("frame"),
                ))
    return out


def new_facts(facts: Iterable[Fact], loaded_accns: set[str]) -> list[Fact]:
    """Facts whose filing has not been loaded before."""
    return [f for f in facts if f.accn not in loaded_accns]


def filings_of(facts: Iterable[Fact]) -> dict[str, tuple[str, date, int]]:
    """{accn: (form, filed, fact_count)} for the filings the given facts come from."""
    out: dict[str, tuple[str, date, int]] = {}
    for f in facts:
        form, filed, n = out.get(f.accn, (f.form, f.filed, 0))
        out[f.accn] = (form, filed, n + 1)
    return out


# ---------------------------------------------------------------- database

def start_run(conn: pyodbc.Connection, run_type: str) -> int:
    run_id = conn.execute(
        "INSERT INTO etl.etl_run_log (run_type) OUTPUT INSERTED.run_id VALUES (?)", run_type).fetchval()
    conn.commit()
    return int(run_id)


def end_run(conn: pyodbc.Connection, run_id: int, status: str, rows_loaded: int, message: str) -> None:
    conn.execute(
        "UPDATE etl.etl_run_log SET ended_at = SYSUTCDATETIME(), status = ?, rows_loaded = ?, message = ? "
        "WHERE run_id = ?", status, rows_loaded, message[:4000], run_id)
    conn.commit()


def save_company_tickers(conn: pyodbc.Connection, companies: dict[str, dict[str, Any]]) -> None:
    """Replace stg.company_ticker with the selected companies."""
    cur = conn.cursor()
    cur.execute("DELETE FROM stg.company_ticker")
    cur.executemany("INSERT INTO stg.company_ticker (ticker, cik, title) VALUES (?, ?, ?)",
                    [(t, c["cik"], c["title"]) for t, c in companies.items()])
    conn.commit()


def loaded_accns(conn: pyodbc.Connection, cik: int) -> set[str]:
    return {row[0] for row in conn.execute("SELECT accn FROM etl.loaded_filing WHERE cik = ?", cik)}


def save_facts(conn: pyodbc.Connection, run_id: int, cik: int, facts: list[Fact]) -> None:
    """Insert facts and register their filings in ONE transaction: either both or neither are stored,
    so a crash can never leave facts without their loaded_filing row (or the other way round)."""
    cur = conn.cursor()
    cur.fast_executemany = True  # sends rows in bulk instead of one round trip per row
    try:
        cur.executemany(
            "INSERT INTO stg.companyfacts (cik, taxonomy, tag, unit, period_start, period_end, val, accn, "
            "fy, fp, form, filed, frame, run_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [(f.cik, f.taxonomy, f.tag, f.unit, f.period_start, f.period_end, f.val, f.accn,
              f.fy, f.fp, f.form, f.filed, f.frame, run_id) for f in facts])
        cur.executemany(
            "INSERT INTO etl.loaded_filing (cik, accn, form, filed, fact_count, run_id) VALUES (?, ?, ?, ?, ?, ?)",
            [(cik, accn, form, filed, n, run_id) for accn, (form, filed, n) in filings_of(facts).items()])
        conn.commit()
    except Exception:
        conn.rollback()
        raise


# ---------------------------------------------------------------- orchestration

def run_extract(only_tickers: list[str] | None = None) -> bool:
    """Extract all companies in data/companies.csv (or only the given tickers). Returns True on success.

    One company failing does not stop the others; the run is then logged as failed and can simply be
    re-run, since already loaded filings are skipped.
    """
    settings = get_settings()
    client = SecClient(settings.sec_user_agent)
    tickers = [t.upper() for t in only_tickers] if only_tickers else read_tickers()

    with connect() as conn:
        run_id = start_run(conn, "extract")
        log.info("Extract run %d started for %d companies", run_id, len(tickers))
        total_rows, errors = 0, []
        try:
            sec_tickers = client.company_tickers()
            missing = [t for t in tickers if t not in sec_tickers]
            if missing:
                raise ValueError(f"tickers not found in SEC company_tickers.json: {', '.join(missing)}")
            companies = {t: sec_tickers[t] for t in tickers}
            if not only_tickers:
                save_company_tickers(conn, companies)

            for ticker, company in companies.items():
                cik = company["cik"]
                try:
                    facts = flatten_facts(cik, client.companyfacts(cik))
                    todo = new_facts(facts, loaded_accns(conn, cik))
                    if todo:
                        save_facts(conn, run_id, cik, todo)
                    total_rows += len(todo)
                    log.info("%-5s CIK %010d: %6d facts, %6d new, %4d new filings",
                             ticker, cik, len(facts), len(todo), len(filings_of(todo)))
                except Exception as exc:  # keep going with the other companies
                    errors.append(f"{ticker}: {exc}")
                    log.exception("%s failed", ticker)
        except Exception as exc:
            errors.append(str(exc))
            log.exception("Extract run %d aborted", run_id)

        status = "failed" if errors else "success"
        message = "; ".join(errors) if errors else f"{len(tickers)} companies"
        end_run(conn, run_id, status, total_rows, message)
        log.info("Extract run %d %s: %d rows loaded", run_id, status, total_rows)
        return not errors
