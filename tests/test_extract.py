import json
from datetime import date
from decimal import Decimal
from pathlib import Path

import pytest

from pipeline.extract import filings_of, flatten_facts, new_facts

FIXTURE = Path(__file__).parent / "fixtures" / "companyfacts_small.json"
OLD_ACCN = "0000002488-23-000045"
NEW_ACCN = "0000002488-24-000123"
EARNINGS_8K_ACCN = "0000002488-24-000119"


@pytest.fixture
def facts():
    return flatten_facts(2488, json.loads(FIXTURE.read_text(encoding="utf-8")))


def test_flatten_gives_one_row_per_us_gaap_fact(facts):
    # 3 revenue + 1 cash + 1 EPS; the dei fact is ignored
    assert len(facts) == 5
    assert {f.taxonomy for f in facts} == {"us-gaap"}
    assert {f.cik for f in facts} == {2488}


def test_flatten_maps_fields(facts):
    rev = next(f for f in facts if f.tag == "Revenues" and f.period_end == date(2024, 9, 28))
    assert rev.unit == "USD"
    assert rev.period_start == date(2024, 6, 30)
    assert rev.val == Decimal("6819000000")
    assert (rev.accn, rev.fy, rev.fp, rev.form) == (NEW_ACCN, 2024, "Q3", "10-Q")
    assert rev.filed == date(2024, 10, 30)
    assert rev.frame == "CY2024Q3"


def test_instant_fact_has_no_start(facts):
    cash = next(f for f in facts if f.tag == "CashAndCashEquivalentsAtCarryingValue")
    assert cash.period_start is None
    assert cash.period_end == date(2024, 9, 28)


def test_missing_optional_fields_become_none(facts):
    eps = next(f for f in facts if f.tag == "EarningsPerShareDiluted")
    assert (eps.fy, eps.fp) == (None, None)
    rev_comparative = next(f for f in facts if f.tag == "Revenues" and f.accn == NEW_ACCN
                           and f.period_end == date(2023, 9, 30))
    assert rev_comparative.frame is None


def test_float_values_are_converted_exactly(facts):
    eps = next(f for f in facts if f.tag == "EarningsPerShareDiluted")
    # Decimal(0.1) would be 0.1000000000000000055511151231257827...
    assert eps.val == Decimal("0.1")
    assert eps.val.as_tuple().exponent == -6  # matches decimal(28,6)


def test_new_facts_skips_loaded_filings(facts):
    todo = new_facts(facts, loaded_accns={OLD_ACCN})
    assert len(todo) == 4
    assert {f.accn for f in todo} == {NEW_ACCN, EARNINGS_8K_ACCN}


def test_nothing_new_when_all_filings_loaded(facts):
    assert new_facts(facts, loaded_accns={OLD_ACCN, NEW_ACCN, EARNINGS_8K_ACCN}) == []


def test_filings_of_counts_facts_per_accession(facts):
    filings = filings_of(facts)
    assert filings[OLD_ACCN] == ("10-Q", date(2023, 11, 1), 1)
    assert filings[NEW_ACCN] == ("10-Q", date(2024, 10, 30), 3)
    assert filings[EARNINGS_8K_ACCN] == ("8-K", date(2024, 10, 29), 1)
    assert sum(n for _, _, n in filings.values()) == len(facts)


def test_flatten_handles_company_without_us_gaap():
    assert flatten_facts(1, {"facts": {"dei": {}}}) == []
