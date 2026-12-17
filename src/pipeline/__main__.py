"""Command-line entry point: python -m pipeline <command>."""
from __future__ import annotations

import argparse
import sys

from .config import get_settings
from .db import connect
from .dq import run_dq
from .extract import run_extract
from .guidance import run_load_guidance
from .logsetup import setup_logging
from .run import run_pipeline
from .sqlrunner import run_scripts, script_files, test_files
from .transform import run_transform


def cmd_check(_: argparse.Namespace) -> int:
    """Verify configuration and that SQL Server is reachable."""
    settings = get_settings()
    with connect(database="master") as conn:
        version = conn.execute("SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(50))").fetchval()
    print(f"SQL Server {settings.sql_server}: OK (version {version})")

    ua_ok = "@" in settings.sec_user_agent
    print(f"SEC_USER_AGENT: {'OK' if ua_ok else 'MISSING contact email - set it in .env'}")
    return 0 if ua_ok else 1


def cmd_init_db(_: argparse.Namespace) -> int:
    """Create/upgrade the database by running sql/NNN_*.sql in order (safe to re-run)."""
    files = script_files()
    try:
        run_scripts(files)
    except RuntimeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(f"init-db: {len(files)} scripts OK")
    return 0


def cmd_test_sql(_: argparse.Namespace) -> int:
    """Run the SQL test scripts in sql/tests/ (they roll back; the database is unchanged)."""
    files = test_files()
    try:
        run_scripts(files)
    except RuntimeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    print(f"test-sql: {len(files)} test scripts passed")
    return 0


def cmd_extract(args: argparse.Namespace) -> int:
    """Load new SEC filings into stg.companyfacts."""
    setup_logging()
    return 0 if run_extract(args.ticker) else 1


def cmd_load_guidance(_: argparse.Namespace) -> int:
    """Replace stg.guidance with data/guidance.csv."""
    setup_logging()
    return 0 if run_load_guidance() else 1


def cmd_transform(_: argparse.Namespace) -> int:
    """Rebuild the core layer from staging (stored procedures)."""
    setup_logging()
    return 0 if run_transform() else 1


def cmd_dq(_: argparse.Namespace) -> int:
    """Run the data quality checks; exit 1 if any error-severity check has findings."""
    setup_logging()
    return 0 if run_dq() else 1


def cmd_run(_: argparse.Namespace) -> int:
    """init-db -> extract -> load-guidance -> transform -> dq; exit 1 at the first failing step."""
    setup_logging()
    return 0 if run_pipeline() else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="pipeline", description="finance-bi data pipeline")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check", help="verify configuration and database connectivity").set_defaults(func=cmd_check)
    sub.add_parser("init-db", help="create/upgrade the database from sql/NNN_*.sql").set_defaults(func=cmd_init_db)
    p = sub.add_parser("extract", help="load new SEC filings into staging (incremental)")
    p.add_argument("--ticker", action="append", help="only this ticker (repeatable); default: data/companies.csv")
    p.set_defaults(func=cmd_extract)
    sub.add_parser("load-guidance", help="load data/guidance.csv into staging").set_defaults(func=cmd_load_guidance)
    sub.add_parser("test-sql", help="run SQL tests in sql/tests/ (rolled back)").set_defaults(func=cmd_test_sql)
    sub.add_parser("transform", help="rebuild core dimensions and facts from staging").set_defaults(func=cmd_transform)
    sub.add_parser("dq", help="run data quality checks (exit 1 on errors)").set_defaults(func=cmd_dq)
    sub.add_parser("run", help="full pipeline: init-db, extract, load-guidance, transform, dq "
                              "(exit 1 on the first failure)").set_defaults(func=cmd_run)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
