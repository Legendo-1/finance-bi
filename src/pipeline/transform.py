"""Transform: run the stored procedures that rebuild the core layer from staging."""
from __future__ import annotations

import logging

from .db import connect, end_run, start_run
from .sqlrunner import run_batch

log = logging.getLogger(__name__)

# In dependency order. Each procedure manages its own transaction.
# usp_load_core rebuilds dimensions and facts together in one transaction.
PROCEDURES = [
    "core.usp_load_core",
]


def run_transform() -> bool:
    with connect(autocommit=True) as conn:
        run_id = start_run(conn, "transform")
        log.info("Transform run %d started", run_id)
        cursor = conn.cursor()
        try:
            for proc in PROCEDURES:
                log.info("EXEC %s", proc)
                run_batch(cursor, f"EXEC {proc};")
        except Exception as exc:
            log.exception("Transform run %d failed", run_id)
            end_run(conn, run_id, "failed", 0, f"{proc}: {exc}")
            return False
        end_run(conn, run_id, "success", 0, f"{len(PROCEDURES)} procedures")
        log.info("Transform run %d success", run_id)
        return True
