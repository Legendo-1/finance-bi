from datetime import date
from decimal import Decimal

import pytest

from pipeline.guidance import read_guidance

HEADER = "ticker,fiscal_year,fiscal_quarter,revenue_low_musd,revenue_high_musd,issued_date,source_url,source_text\n"


def test_reads_rows_and_ignores_extra_columns_and_blank_lines(tmp_path):
    f = tmp_path / "g.csv"
    f.write_text(HEADER + 'nvda,2025,4,36750,38250,2024-11-20,https://x,"Revenue is expected to be $37.5 billion"\n'
                 ",,,,,,,\n", encoding="utf-8")
    assert read_guidance(f) == [("NVDA", 2025, 4, Decimal("36750"), Decimal("38250"), date(2024, 11, 20), "https://x")]


def test_bad_value_reports_line_number(tmp_path):
    f = tmp_path / "g.csv"
    f.write_text(HEADER + "AMD,2025,1,6800,7400,2025-02-04,,\nAMD,2025,2,7.1bn,7700,2025-05-06,,\n", encoding="utf-8")
    with pytest.raises(ValueError, match="line 3"):
        read_guidance(f)


def test_template_has_the_expected_columns():
    from pipeline.config import PROJECT_ROOT
    assert (PROJECT_ROOT / "data" / "guidance_template.csv").read_text(encoding="utf-8") == HEADER
