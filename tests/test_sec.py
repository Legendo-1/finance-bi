import pytest
import requests

from pipeline import sec
from pipeline.sec import COMPANYFACTS_URL, SecClient, Throttle


class FakeClock:
    """Time that only moves when someone sleeps, so throttle tests are instant and exact."""

    def __init__(self) -> None:
        self.now = 1000.0
        self.sleeps: list[float] = []

    def time(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.sleeps.append(seconds)
        self.now += seconds


def test_cik_is_zero_padded_to_10_digits():
    assert COMPANYFACTS_URL.format(cik=2488).endswith("/CIK0000002488.json")
    assert COMPANYFACTS_URL.format(cik=1045810).endswith("/CIK0001045810.json")


def test_throttle_spaces_back_to_back_calls():
    clock = FakeClock()
    throttle = Throttle(max_per_second=8, clock=clock.time, sleep=clock.sleep)
    for _ in range(5):
        throttle.wait()
    assert clock.sleeps == pytest.approx([0.125] * 4)  # first call is free
    assert clock.now - 1000.0 == pytest.approx(0.5)    # 5 calls take >= 4 intervals


def test_throttle_does_not_sleep_when_calls_are_far_apart():
    clock = FakeClock()
    throttle = Throttle(max_per_second=8, clock=clock.time, sleep=clock.sleep)
    throttle.wait()
    clock.now += 1.0  # caller did other work for a second
    throttle.wait()
    assert clock.sleeps == []


def test_user_agent_must_contain_email():
    with pytest.raises(ValueError):
        SecClient("finance-bi")


# ---------------------------------------------------------------- retry

class FakeResponse:
    def __init__(self, status: int, body=None, headers=None) -> None:
        self.status_code = status
        self._body = body
        self.headers = headers or {}

    def json(self):
        return self._body

    def raise_for_status(self):
        if self.status_code >= 400:
            raise requests.HTTPError(f"HTTP {self.status_code}")


@pytest.fixture
def client(monkeypatch):
    """SecClient with no real throttling or sleeping; returns (client, list of backoff delays)."""
    delays: list[float] = []
    monkeypatch.setattr(sec.time, "sleep", delays.append)
    c = SecClient("test-app test@example.com", max_attempts=4)
    c.throttle = Throttle(max_per_second=1e9)
    return c, delays


def fake_get(client, responses):
    calls = []

    def get(url, timeout):
        calls.append(url)
        r = responses.pop(0)
        if isinstance(r, Exception):
            raise r
        return r
    client.session.get = get
    return calls


def test_retries_429_and_5xx_with_exponential_backoff(client):
    c, delays = client
    calls = fake_get(c, [FakeResponse(429), FakeResponse(503), requests.ConnectionError(), FakeResponse(200, {"ok": 1})])
    assert c.get_json("https://example.test/x") == {"ok": 1}
    assert len(calls) == 4
    assert delays == [1, 2, 4]


def test_honours_retry_after_header(client):
    c, delays = client
    fake_get(c, [FakeResponse(429, headers={"Retry-After": "7"}), FakeResponse(200, [])])
    c.get_json("https://example.test/x")
    assert delays == [7.0]


def test_gives_up_after_max_attempts(client):
    c, _ = client
    fake_get(c, [FakeResponse(500)] * 4)
    with pytest.raises(RuntimeError, match="after 4 attempts"):
        c.get_json("https://example.test/x")


def test_404_is_not_retried(client):
    c, delays = client
    calls = fake_get(c, [FakeResponse(404)])
    with pytest.raises(requests.HTTPError):
        c.get_json("https://example.test/x")
    assert len(calls) == 1 and delays == []
