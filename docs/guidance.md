# Revenue guidance data

`data/guidance.csv` holds the quarterly revenue guidance that companies publish in their earnings releases. It is the only hand-maintained input of the pipeline.

## Columns

| Column | Meaning |
|---|---|
| `ticker` | Must match a ticker in `data/companies.csv` |
| `fiscal_year`, `fiscal_quarter` | The quarter the guidance is **for** (not the quarter in which it was issued), in the company's own fiscal calendar |
| `revenue_low_musd`, `revenue_high_musd` | Guided GAAP revenue range in millions of USD |
| `issued_date` | Date of the earnings release |
| `source_url` | The release (SEC 8-K exhibit 99.1) |
| `source_text` | The sentence or table row the numbers come from (not loaded; for checking) |

## How companies phrase it

| Company | Phrasing | Range |
|---|---|---|
| NVIDIA | "Revenue is expected to be $37.5 billion, plus or minus 2%" | 36,750 – 38,250 |
| AMD | "approximately $7.5 billion, plus or minus $300 million" (later: "plus or minus 3%") | 7,200 – 7,800 |
| Meta | "in the range of $45-48 billion" | 45,000 – 48,000 |
| Qualcomm | Business Outlook table, "Revenues $10.5B - $11.3B" for "Q1 FY25" | 10,500 – 11,300 |
| Intel | Business Outlook table, "Revenue $13.3-14.3 billion" | 13,300 – 14,300 |

Use the **GAAP** revenue range, because the actuals are GAAP. Qualcomm's Q2 FY25 outlook is the one case where GAAP (10.3–11.2 bn) and non-GAAP (10.2–11.0 bn) differ (a legal settlement).

## How the current file was made

The 50 rows (5 companies × 10 releases, Jul 2024 – Nov 2026) were drafted semi-automatically: the earnings-release 8-Ks (item 2.02) were listed from the SEC submissions API, exhibit 99.1 was downloaded, and the outlook sentence was parsed with a pattern per company. The parsed values were compared with a manual reading of every quote.

**Verified 2026-12-17**: every row was checked against a fresh download of its release: the range (from the sentence, or from the Business Outlook table for Intel and Qualcomm; NVIDIA's "plus or minus 2%" recomputed), the fiscal quarter named in the release, and the release date. All 50 rows match.

## Editing

- Edit in a text editor (VS Code, Notepad). With a Norwegian locale, Excel saves CSV with `;` and decimal commas, which the loader rejects.
- After editing: `python -m pipeline load-guidance` then `python -m pipeline transform`.
- The loader reports the line number of a malformed value. Business rules (low ≤ high, unknown ticker, duplicate quarter, guidance without actuals) are reported by the data quality checks.
