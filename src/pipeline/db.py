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
