"""Minimal client for the SEC EDGAR JSON APIs.

SEC fair-access rules: at most 10 requests/second and a User-Agent that identifies the caller
(app name + contact email). https://www.sec.gov/os/accessing-edgar-data
"""
from __future__ import annotations

import logging
import time
from typing import Any, Callable

import requests

log = logging.getLogger(__name__)

TICKERS_URL = "https://www.sec.gov/files/company_tickers.json"
COMPANYFACTS_URL = "https://data.sec.gov/api/xbrl/companyfacts/CIK{cik:010d}.json"

RETRY_STATUS = {429, 500, 502, 503, 504}


class Throttle:
    """Ensures at least 1/max_per_second seconds between calls to wait()."""

    def __init__(self, max_per_second: float,
                 clock: Callable[[], float] = time.monotonic,
                 sleep: Callable[[float], None] = time.sleep) -> None:
        self.min_interval = 1.0 / max_per_second
        self._clock = clock
        self._sleep = sleep
        self._last: float | None = None

    def wait(self) -> None:
        now = self._clock()
        if self._last is not None:
            remaining = self._last + self.min_interval - now
            if remaining > 0:
                self._sleep(remaining)
                now += remaining
        self._last = now


class SecClient:
    def __init__(self, user_agent: str, max_per_second: float = 8.0, timeout: float = 30.0,
                 max_attempts: int = 5) -> None:
        if "@" not in user_agent:
            raise ValueError("SEC_USER_AGENT must contain a contact email (see .env.example)")
        self.session = requests.Session()
        self.session.headers.update({"User-Agent": user_agent, "Accept-Encoding": "gzip, deflate"})
        self.throttle = Throttle(max_per_second)  # below the SEC limit of 10/s, for headroom
        self.timeout = timeout
        self.max_attempts = max_attempts

    def get_json(self, url: str) -> Any:
        """GET with throttling and retry (exponential backoff) on 429/5xx and network errors."""
        for attempt in range(1, self.max_attempts + 1):
            self.throttle.wait()
            try:
                resp = self.session.get(url, timeout=self.timeout)
            except (requests.ConnectionError, requests.Timeout) as exc:
                problem = f"{type(exc).__name__}"
                retry_after = None
            else:
                if resp.status_code not in RETRY_STATUS:
                    resp.raise_for_status()  # other 4xx (e.g. 404) are not worth retrying
                    return resp.json()
                problem = f"HTTP {resp.status_code}"
                retry_after = resp.headers.get("Retry-After")

            if attempt == self.max_attempts:
                raise RuntimeError(f"GET {url} failed after {attempt} attempts ({problem})")
            delay = float(retry_after) if retry_after and retry_after.isdigit() else 2 ** (attempt - 1)
            log.warning("GET %s: %s, retry %d/%d in %.0fs", url, problem, attempt, self.max_attempts - 1, delay)
            time.sleep(delay)
        raise AssertionError("unreachable")

    def company_tickers(self) -> dict[str, dict[str, Any]]:
        """{ticker: {"cik": int, "title": str}} for all SEC registrants."""
        data = self.get_json(TICKERS_URL)
        return {row["ticker"].upper(): {"cik": int(row["cik_str"]), "title": row["title"]}
                for row in data.values()}

    def companyfacts(self, cik: int) -> dict[str, Any]:
        return self.get_json(COMPANYFACTS_URL.format(cik=cik))
