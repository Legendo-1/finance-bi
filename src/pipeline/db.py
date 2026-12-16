"""SQL Server connections (Windows authentication via ODBC)."""
from __future__ import annotations

import pyodbc

from .config import get_settings


def connection_string(database: str | None = None) -> str:
    s = get_settings()
    db = database if database is not None else s.sql_database
    return (
        f"Driver={{{s.sql_driver}}};"
        f"Server={s.sql_server};"
        f"Database={db};"
        "Trusted_Connection=yes;"
        # Local dev server uses a self-signed certificate
        "TrustServerCertificate=yes;"
    )


def connect(database: str | None = None, autocommit: bool = False) -> pyodbc.Connection:
    return pyodbc.connect(connection_string(database), autocommit=autocommit)


# ---------------------------------------------------------------- run log (etl.etl_run_log)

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
