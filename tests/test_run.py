from pipeline.run import STEPS, run_pipeline


def recorder(calls: list[str], name: str, result: bool = True):
    def step() -> bool:
        calls.append(name)
        return result
    return step


def test_steps_are_in_dependency_order():
    assert [name for name, _ in STEPS] == ["init-db", "extract", "load-guidance", "transform", "dq"]


def test_all_steps_run_in_order_when_they_succeed():
    calls: list[str] = []
    steps = [(n, recorder(calls, n)) for n in ("a", "b", "c")]
    assert run_pipeline(steps) is True
    assert calls == ["a", "b", "c"]


def test_stops_at_first_failing_step():
    calls: list[str] = []
    steps = [("a", recorder(calls, "a")), ("b", recorder(calls, "b", False)), ("c", recorder(calls, "c"))]
    assert run_pipeline(steps) is False
    assert calls == ["a", "b"]


def test_exception_counts_as_failure():
    calls: list[str] = []

    def boom() -> bool:
        raise ConnectionError("SQL Server unreachable")

    steps = [("a", boom), ("b", recorder(calls, "b"))]
    assert run_pipeline(steps) is False
    assert calls == []
