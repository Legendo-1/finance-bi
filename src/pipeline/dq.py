"""Data quality: run dq.usp_run_checks and report the results."""
from __future__ import annotations

import logging

from .db import connect, end_run, start_run

log = logging.getLogger(__name__)


def run_dq() -> bool:
    """Run all checks. Returns False if the run failed or any error-severity check has findings."""
    with connect(autocommit=True) as conn:
        run_id = start_run(conn, "dq")
        log.info("Data quality run %d started", run_id)
        try:
            rows = conn.execute("EXEC dq.usp_run_checks @run_id = ?", run_id).fetchall()
        except Exception as exc:
            log.exception("Data quality run %d failed", run_id)
            end_run(conn, run_id, "failed", 0, str(exc))
            return False

        errors = 0
        for check_name, severity, affected in rows:
            status = "passed" if affected == 0 else severity.upper()
            log.info("  %-8s %-27s %5d", status, check_name, affected)
            if severity == "error" and affected:
                errors += 1
        findings = sum(r.affected_rows for r in rows)
        message = f"{len(rows)} checks, {errors} failed with errors, {findings} findings"
        end_run(conn, run_id, "failed" if errors else "success", findings, message)
        log.info("Data quality run %d: %s (details: dq.v_check_findings_latest)", run_id, message)
        return errors == 0
