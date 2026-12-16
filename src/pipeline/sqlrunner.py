"""Run the numbered SQL scripts in sql/ (replacement for sqlcmd, which is not installed)."""
from __future__ import annotations

import re
from pathlib import Path

import pyodbc

from .config import PROJECT_ROOT
from .db import connect

SQL_DIR = PROJECT_ROOT / "sql"

# "GO" alone on a line (any case, optional surrounding whitespace) ends a batch, like in SSMS/sqlcmd.
_GO_LINE = re.compile(r"^\s*GO\s*$", re.IGNORECASE | re.MULTILINE)


def split_batches(sql: str) -> list[str]:
    """Split a script into batches on GO lines; drop empty batches."""
    return [b.strip() for b in _GO_LINE.split(sql) if b.strip()]


def script_files(sql_dir: Path = SQL_DIR) -> list[Path]:
    """Numbered scripts (001_*.sql, 002_*.sql, ...) in execution order. Subfolders (tests) are excluded."""
    return sorted(p for p in sql_dir.glob("*.sql") if re.match(r"^\d{3}_", p.name))


def test_files(sql_dir: Path = SQL_DIR) -> list[Path]:
    """SQL test scripts in sql/tests/ (test_*.sql). Each runs in a transaction it rolls back."""
    return sorted((sql_dir / "tests").glob("test_*.sql"))


def run_batch(cursor: pyodbc.Cursor, batch: str) -> None:
    cursor.execute(batch)
    while True:  # drain all result sets so errors in later statements surface, and show PRINT output
        for _, text in cursor.messages:
            text = re.sub(r"^(\[[^]]*\])+", "", str(text))  # strip "[Microsoft][ODBC Driver 18 ...]" prefix
            if not text.startswith("Changed database context"):  # noise from USE
                for line in text.splitlines():
                    print(f"    {line}")
        if not cursor.nextset():
            break


def run_scripts(files: list[Path]) -> None:
    """Execute each file batch by batch. Scripts set their own database with USE.

    Autocommit, because CREATE/ALTER DATABASE cannot run inside a transaction.
    Scripts are idempotent, so a failed run can simply be fixed and re-run.
    """
    with connect(database="master", autocommit=True) as conn:
        cursor = conn.cursor()
        for path in files:
            print(f"{path.name}")
            batches = split_batches(path.read_text(encoding="utf-8-sig"))
            for i, batch in enumerate(batches, start=1):
                try:
                    run_batch(cursor, batch)
                except pyodbc.Error as exc:
                    raise RuntimeError(f"{path.name}, batch {i} of {len(batches)} failed: {exc}") from exc
