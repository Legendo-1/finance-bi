"""Settings read from environment variables (and .env in the project root)."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

PROJECT_ROOT = Path(__file__).resolve().parents[2]

load_dotenv(PROJECT_ROOT / ".env")


@dataclass(frozen=True)
class Settings:
    sql_server: str
    sql_database: str
    sql_driver: str
    sec_user_agent: str


def get_settings() -> Settings:
    return Settings(
        sql_server=os.getenv("SQL_SERVER", r".\SQLEXPRESS"),
        sql_database=os.getenv("SQL_DATABASE", "FinanceDW"),
        sql_driver=os.getenv("SQL_DRIVER", "ODBC Driver 18 for SQL Server"),
        sec_user_agent=os.getenv("SEC_USER_AGENT", "").strip(),
    )
