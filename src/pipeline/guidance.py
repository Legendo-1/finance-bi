"""Load hand-checked revenue guidance (data/guidance.csv) into stg.guidance.

The file is replaced in full on every load. Only types are validated here (so a typo gives a clear
row number); business rules such as low <= high or unknown tickers are reported by the DQ checks.
"""
from __future__ import annotations

import csv
import logging
from datetime import date
from decimal import Decimal, InvalidOperation
from pathlib import Path

from .config import PROJECT_ROOT
from .db import connect, end_run, start_run

log = logging.getLogger(__name__)

GUIDANCE_CSV = PROJECT_ROOT / "data" / "guidance.csv"


def read_guidance(path: Path = GUIDANCE_CSV) -> list[tuple]:
    """Rows as (ticker, fiscal_year, fiscal_quarter, low_musd, high_musd, issued_date, source_url)."""
    rows = []
    with path.open(newline="", encoding="utf-8-sig") as f:
        for line_no, r in enumerate(csv.DictReader(f), start=2):  # line 1 is the header
            if not any((v or "").strip() for v in r.values()):
                continue  # blank line
            try:
                rows.append((
                    r["ticker"].strip().upper(),
                    int(r["fiscal_year"]),
                    int(r["fiscal_quarter"]),
                    Decimal(r["revenue_low_musd"].strip()),
                    Decimal(r["revenue_high_musd"].strip()),
                    date.fromisoformat(r["issued_date"].strip()) if r["issued_date"].strip() else None,
                    (r.get("source_url") or "").strip() or None,
                ))
            except (KeyError, ValueError, InvalidOperation) as exc:
                raise ValueError(f"{path.name} line {line_no}: {exc!r}") from exc
    return rows


def run_load_guidance(path: Path = GUIDANCE_CSV) -> bool:
    with connect() as conn:
        run_id = start_run(conn, "load-guidance")
        try:
            rows = read_guidance(path) if path.exists() else []
            if not path.exists():
                log.warning("%s not found: guidance is empty", path)
            cur = conn.cursor()
            cur.execute("DELETE FROM stg.guidance")
            if rows:
                cur.executemany(
                    "INSERT INTO stg.guidance (ticker, fiscal_year, fiscal_quarter, revenue_low_musd, "
                    "revenue_high_musd, issued_date, source_url) VALUES (?, ?, ?, ?, ?, ?, ?)", rows)
            conn.commit()
        except Exception as exc:
            conn.rollback()
            log.exception("Guidance load failed")
            end_run(conn, run_id, "failed", 0, str(exc))
            return False
        end_run(conn, run_id, "success", len(rows), f"{path.name}: {len(rows)} rows")
        log.info("Loaded %d guidance rows from %s", len(rows), path.name)
        return True
