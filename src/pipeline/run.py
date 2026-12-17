"""Orchestration: the whole pipeline as one command, for scheduled runs.

init-db -> extract -> load-guidance -> transform -> dq, stopping at the first step that fails.
Every step is safe to re-run (idempotent scripts, incremental extract, full core rebuild), so the
recovery after a failure is simply to fix the cause and run the whole pipeline again.
"""
from __future__ import annotations

import logging
import time
from typing import Callable

from .dq import run_dq
from .extract import run_extract
from .guidance import run_load_guidance
from .sqlrunner import run_scripts, script_files
from .transform import run_transform

log = logging.getLogger(__name__)

Step = tuple[str, Callable[[], bool]]


def run_init_db() -> bool:
    """Create/upgrade the database (a no-op when it is up to date)."""
    files = script_files()
    try:
        run_scripts(files)
    except RuntimeError:
        log.exception("init-db failed")
        return False
    log.info("init-db: %d scripts OK", len(files))
    return True


STEPS: list[Step] = [
    ("init-db", run_init_db),
    ("extract", run_extract),
    ("load-guidance", run_load_guidance),
    ("transform", run_transform),
    ("dq", run_dq),
]


def run_pipeline(steps: list[Step] | None = None) -> bool:
    """Run the steps in order. Returns False as soon as one returns False or raises."""
    steps = STEPS if steps is None else steps
    started = time.monotonic()
    for i, (name, step) in enumerate(steps):
        log.info("=== %s", name)
        t0 = time.monotonic()
        try:
            ok = step()
        except Exception:  # e.g. SQL Server unreachable before the step could log its own run
            log.exception("Step '%s' raised", name)
            ok = False
        if not ok:
            skipped = [n for n, _ in steps[i + 1:]]
            log.error("Pipeline FAILED at step '%s' after %.0f s%s", name, time.monotonic() - started,
                      f"; not run: {', '.join(skipped)}" if skipped else "")
            return False
        log.info("=== %s OK (%.1f s)", name, time.monotonic() - t0)
    log.info("Pipeline finished OK in %.0f s", time.monotonic() - started)
    return True
