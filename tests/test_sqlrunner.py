from pathlib import Path

from pipeline.sqlrunner import script_files, split_batches


def test_split_batches_on_go_lines():
    sql = "SELECT 1;\nGO\n  go  \nSELECT 2;\nGO\n"
    assert split_batches(sql) == ["SELECT 1;", "SELECT 2;"]


def test_go_inside_a_line_is_not_a_separator():
    sql = "SELECT 'GO' AS GOAL;\nGO"
    assert split_batches(sql) == ["SELECT 'GO' AS GOAL;"]


def test_script_files_are_numbered_and_ordered(tmp_path: Path):
    for name in ["010_b.sql", "002_a.sql", "notes.sql", "003_c.txt"]:
        (tmp_path / name).write_text("")
    assert [p.name for p in script_files(tmp_path)] == ["002_a.sql", "010_b.sql"]
