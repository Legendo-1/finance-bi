# Power BI report specification

The report on top of `FinanceDW`: data model, relationships, DAX measures and four pages.
Model and pages are in the repository as a Power BI Project, `powerbi/finance-bi.pbip`
(sections 1–3: model, section 4: pages). Screenshots: `docs/img/`.
Everything the report needs is computed in SQL (quarters, fiscal labels, guidance keys, data quality);
Power BI only imports, relates and aggregates.

Expected numbers to check the finished report against are at the end ([Verify](#verify-the-finished-report)).

## 1. Open and connect

1. Run the pipeline first: `python -m pipeline run` (exit 0).
2. Open `powerbi/finance-bi.pbip` in Power BI Desktop. The project holds the model definition only
   (text files, TMDL), no data, so the tables are empty until the first refresh.
3. **Home → Refresh**. The first time, Power BI asks for credentials for `localhost\SQLEXPRESS;FinanceDW`:
   choose **Windows → Use my current credentials**. If it then says the encrypted connection failed
   (the local instance has a self-signed certificate), accept the offer to connect without encryption — local machine only.
   Credentials are stored in Power BI's own settings on this machine, never in the project files.
4. Server and database are the model parameters `SqlServer` and `SqlDatabase`
   (Transform data → Edit parameters) if the database lives elsewhere.

Import mode: ~5,000 rows in total; DirectQuery would only add latency. Each table imports one object
as it is — no other Power Query steps:

| Model table | Source object | Rows (2026-12-17) | Grain |
|---|---|---:|---|
| `Company` | `core.v_pbi_company` | 20 | one company (segment folded in) |
| `Date` | `core.dim_date` | 40 | one calendar quarter, 2018 Q1 – 2027 Q4 |
| `Financials` | `core.fact_financials` | 679 | company × calendar quarter |
| `Guidance` | `core.fact_guidance` | 50 | company × fiscal quarter guided |
| `Lineage` | `core.v_pbi_metric_lineage` | 4,413 | company × calendar quarter × metric |
| `DQ Checks` | `dq.v_check_results_latest` | 15 | one check, newest DQ run |
| `DQ Findings` | `dq.v_check_findings_latest` | 106 | one finding, newest DQ run |

Save with **File → Save** (it stays a project). Git keeps the definition; the data cache
(`.pbi/cache.abf`) and local settings are gitignored, so no imported data is committed.
Desktop may add or reorder some lines on the first save (lineage tags, annotations): commit that once.

To refresh: run the pipeline, then **Home → Refresh**.

To build the model by hand instead (blank report): Get data → SQL Server → Import, tick the seven objects,
rename the queries to the model names, and apply sections 2–3.

## 2. Model

### Relationships (Model view)

All many-to-one, single cross-filter direction (dimension filters fact), active.

| From (many) | To (one) |
|---|---|
| `Financials[company_key]` | `Company[company_key]` |
| `Financials[date_key]` | `Date[date_key]` |
| `Guidance[company_key]` | `Company[company_key]` |
| `Guidance[date_key]` | `Date[date_key]` |
| `Lineage[company_key]` | `Company[company_key]` |
| `Lineage[date_key]` | `Date[date_key]` |
| `DQ Findings[company_key]` | `Company[company_key]` |
| `DQ Findings[date_key]` | `Date[date_key]` |
| `DQ Findings[check_name]` | `DQ Checks[check_name]` |

Power BI may auto-detect some of these; check that each one matches the table and delete any other.
The result is a star: `Company` and `Date` are shared by all fact tables, so one slicer filters every page.

**No "Mark as date table"**: `Date` is at quarter grain, and built-in time intelligence (`SAMEPERIODLASTYEAR`, …)
needs a day-level date column. Time comparisons use `quarter_seq` instead (consecutive integers: same quarter
last year = `quarter_seq − 4`).

### Column settings

| Table | Setting |
|---|---|
| all | Hide every `*_key` column. |
| `Company` | Hide `cik`, `fiscal_year_end_month`. `fiscal_year_end` → Sort by column `fiscal_year_end_month`. `sec_filings_url` → Data category **Web URL**. |
| `Date` | `quarter_label` → Sort by column `quarter_seq`. Hide `quarter_seq`, `quarter_start_date`. `calendar_year`, `calendar_quarter` → Summarization **Don't summarize**. |
| `Financials` | Hide all amount columns (`revenue` … `capex`, `gross_profit_is_derived`) — reports use the measures. `fiscal_year`, `fiscal_quarter` → Don't summarize. |
| `Guidance` | Hide `revenue_low`, `revenue_high`, `revenue_mid`. `fiscal_year`, `fiscal_quarter` → Don't summarize. `source_url` → Web URL. |
| `Lineage` | `value`, `fiscal_year`, `fiscal_quarter`, `mixed_restatement` → Don't summarize. `source_url`, `minus_url` → Web URL. |
| `DQ Checks` | `affected_rows`, `run_id` → Don't summarize. |

Amounts are stored in **USD** (not millions) and shown in billions by the measures' format strings (below),
so visuals use display units **None**; with Auto, Power BI would scale a second time.

### Calculated columns

`Date[Relative Quarter]` — 0 = the latest quarter **every** company has reported, −1 the one before, +1 the next.
Visuals filter on `Relative Quarter = 0` instead of a fixed quarter, so they move forward by themselves after a refresh.
(2026 Q4 currently has only Oracle; a quarter counts once all 20 companies are in.)

```dax
Relative Quarter =
VAR CompanyCount = COUNTROWS ( ALL ( Company ) )
VAR CompaniesPerQuarter =
    GROUPBY ( Financials, Financials[date_key], "@companies", SUMX ( CURRENTGROUP (), 1 ) )
VAR LatestFullKey =
    MAXX ( FILTER ( CompaniesPerQuarter, [@companies] = CompanyCount ), Financials[date_key] )
VAR LatestFullSeq =
    LOOKUPVALUE ( 'Date'[quarter_seq], 'Date'[date_key], LatestFullKey )
RETURN
    'Date'[quarter_seq] - LatestFullSeq
```

(`GROUPBY`/`CURRENTGROUP` rather than `CALCULATE`: in a calculated column `CALCULATE` would also turn the
current `Date` row into a filter.)

`Financials[Fiscal Quarter]` and `Guidance[Fiscal Quarter]` — the company's own label (fiscal year = the
calendar year in which the fiscal year ends, so NVIDIA's year ending January 2025 is FY2025):

```dax
Fiscal Quarter = "FY" & Financials[fiscal_year] & " Q" & Financials[fiscal_quarter]
```
```dax
Fiscal Quarter = "FY" & Guidance[fiscal_year] & " Q" & Guidance[fiscal_quarter]
```

`DQ Findings[Ticker]` and `DQ Findings[Quarter]` — so the findings table needs columns from one table only
(a table visual mixing columns from several tables without a measure has no fact to decide which combinations exist):

```dax
Ticker = RELATED ( Company[ticker] )
```
```dax
Quarter = RELATED ( 'Date'[quarter_label] )
```

## 3. Measures

Create an empty table for the measures: **Home → Enter data**, name it `_Measures`, load it,
add the measures there, then hide its dummy column. Display folders as in the headings below.

Formats: amounts `$#,0,,,.0 "bn"` (each comma just before the decimal point divides by 1,000, so
985,129,176,000 shows as `$985.1 bn`; guidance amounts and lineage values with two decimals),
percentages `0.0%`, growth `+0.0%;-0.0%;0.0%`.

### Financials

```dax
Revenue = SUM ( Financials[revenue] )
Gross Profit = SUM ( Financials[gross_profit] )
Operating Income = SUM ( Financials[operating_income] )
Net Income = SUM ( Financials[net_income] )
Operating Cash Flow = SUM ( Financials[operating_cash_flow] )
Capex = SUM ( Financials[capex] )      -- positive = cash spent
```

```dax
Free Cash Flow =
SUMX (
    FILTER (
        Financials,
        NOT ISBLANK ( Financials[operating_cash_flow] ) && NOT ISBLANK ( Financials[capex] )
    ),
    Financials[operating_cash_flow] - Financials[capex]
)
```

Only company-quarters with **both** values count: NVIDIA has no capex for its Q4s 2018–2022
(DQ `missing_metric`), and OCF − blank would show the whole OCF as free cash flow.

### Margins

A margin's numerator and denominator must cover the **same** company-quarters. Oracle and HPE (after 2020)
have no gross profit, so "total gross profit / total revenue" for the Software segment would divide Microsoft's
gross profit by Microsoft's **and Oracle's** revenue. Each margin therefore takes revenue only where its
numerator exists:

```dax
Gross Margin % =
DIVIDE ( [Gross Profit], CALCULATE ( [Revenue], NOT ISBLANK ( Financials[gross_profit] ) ) )

Operating Margin % =
DIVIDE ( [Operating Income], CALCULATE ( [Revenue], NOT ISBLANK ( Financials[operating_income] ) ) )

Net Margin % =
DIVIDE ( [Net Income], CALCULATE ( [Revenue], NOT ISBLANK ( Financials[net_income] ) ) )

FCF Margin % =
DIVIDE (
    [Free Cash Flow],
    CALCULATE (
        [Revenue],
        NOT ISBLANK ( Financials[operating_cash_flow] ),
        NOT ISBLANK ( Financials[capex] )
    )
)
```

### Growth & TTM

```dax
Revenue PY =
-- The selected quarter(s) shifted back four quarters (works for one quarter or a whole year).
VAR SelectedSeqs = VALUES ( 'Date'[quarter_seq] )
RETURN
    CALCULATE (
        [Revenue],
        REMOVEFILTERS ( 'Date' ),
        TREATAS ( SELECTCOLUMNS ( SelectedSeqs, "seq", 'Date'[quarter_seq] - 4 ), 'Date'[quarter_seq] )
    )
```

```dax
Revenue YoY % =
-- Like-for-like: only companies with revenue in both periods. Otherwise SanDisk (data from late 2023)
-- would count as 100% growth in a segment total.
VAR Pairs =
    FILTER (
        ADDCOLUMNS ( VALUES ( Company[company_key] ), "@cur", [Revenue], "@py", [Revenue PY] ),
        NOT ISBLANK ( [@cur] ) && NOT ISBLANK ( [@py] )
    )
VAR Cur = SUMX ( Pairs, [@cur] )
VAR Py = SUMX ( Pairs, [@py] )
RETURN
    DIVIDE ( Cur - Py, Py )
```

Use YoY with one quarter (or one full calendar year) in the filter context.

```dax
Revenue TTM =
-- Trailing twelve months per company, ending at the company's latest quarter in the current filter
-- context; blank unless all four quarters have revenue.
SUMX (
    VALUES ( Company[company_key] ),
    VAR LastSeq = CALCULATE ( MAXX ( Financials, RELATED ( 'Date'[quarter_seq] ) ) )
    RETURN
        CALCULATE (
            IF ( COUNT ( Financials[revenue] ) = 4, [Revenue] ),
            REMOVEFILTERS ( 'Date' ),
            'Date'[quarter_seq] > LastSeq - 4,
            'Date'[quarter_seq] <= LastSeq
        )
)
```

```dax
Free Cash Flow TTM =
SUMX (
    VALUES ( Company[company_key] ),
    VAR LastSeq = CALCULATE ( MAXX ( Financials, RELATED ( 'Date'[quarter_seq] ) ) )
    RETURN
        CALCULATE (
            VAR QuartersWithBoth =
                FILTER (
                    Financials,
                    NOT ISBLANK ( Financials[operating_cash_flow] ) && NOT ISBLANK ( Financials[capex] )
                )
            RETURN
                IF (
                    COUNTROWS ( QuartersWithBoth ) = 4,
                    SUMX ( QuartersWithBoth, Financials[operating_cash_flow] - Financials[capex] )
                ),
            REMOVEFILTERS ( 'Date' ),
            'Date'[quarter_seq] > LastSeq - 4,
            'Date'[quarter_seq] <= LastSeq
        )
)
```

```dax
FCF Margin TTM % =
-- Same companies in numerator and denominator.
VAR Pairs =
    FILTER (
        ADDCOLUMNS ( VALUES ( Company[company_key] ), "@fcf", [Free Cash Flow TTM], "@rev", [Revenue TTM] ),
        NOT ISBLANK ( [@fcf] ) && NOT ISBLANK ( [@rev] )
    )
RETURN
    DIVIDE ( SUMX ( Pairs, [@fcf] ), SUMX ( Pairs, [@rev] ) )
```

### Guidance

```dax
Guidance Low = SUM ( Guidance[revenue_low] )
Guidance High = SUM ( Guidance[revenue_high] )
Guidance Mid = SUM ( Guidance[revenue_mid] )
```

Actual vs guidance is compared per company-quarter, then aggregated. The grouping must use the
**dimension** columns (`Company`, `Date`): they filter both `Guidance` and `Financials`, while a filter on
`Guidance[...]` columns would never reach `Financials`.

```dax
Guided Revenue =
-- Actual revenue, only where a guidance row is in context. A table that shows Guidance columns
-- (issued_date, source_url) next to Company/Date columns would otherwise get extra rows: [Revenue]
-- ignores Guidance columns, so it is non-blank for combinations that do not exist.
IF ( NOT ISEMPTY ( Guidance ), [Revenue] )
```

```dax
Revenue vs Guidance Mid % =
VAR Guided =
    FILTER (
        ADDCOLUMNS (
            SUMMARIZE ( Guidance, Company[company_key], 'Date'[date_key] ),
            "@actual", [Revenue],
            "@mid", [Guidance Mid]
        ),
        NOT ISBLANK ( [@actual] )          -- skip quarters not reported yet
    )
RETURN
    DIVIDE ( SUMX ( Guided, [@actual] ) - SUMX ( Guided, [@mid] ), SUMX ( Guided, [@mid] ) )
```

```dax
Guidance Outcome =
-- Text for one company-quarter: Above range / Within range / Below range / Not reported yet.
IF (
    HASONEVALUE ( Company[company_key] ) && HASONEVALUE ( 'Date'[date_key] )
        && NOT ISBLANK ( [Guidance Mid] ),
    VAR Actual = [Revenue]
    RETURN
        SWITCH (
            TRUE (),
            ISBLANK ( Actual ), "Not reported yet",
            Actual > [Guidance High], "Above range",
            Actual < [Guidance Low], "Below range",
            "Within range"
        )
)
```

```dax
Within Guidance Range =
-- 1/0 flag for a reported company-quarter, blank otherwise.
SWITCH ( [Guidance Outcome], "Within range", 1, "Above range", 0, "Below range", 0 )
```

```dax
Quarters Above Range =
COUNTROWS (
    FILTER (
        ADDCOLUMNS (
            SUMMARIZE ( Guidance, Company[company_key], 'Date'[date_key] ),
            "@actual", [Revenue], "@high", [Guidance High]
        ),
        NOT ISBLANK ( [@actual] ) && [@actual] > [@high]
    )
) + 0

Quarters Within Range =
COUNTROWS (
    FILTER (
        ADDCOLUMNS (
            SUMMARIZE ( Guidance, Company[company_key], 'Date'[date_key] ),
            "@actual", [Revenue], "@low", [Guidance Low], "@high", [Guidance High]
        ),
        NOT ISBLANK ( [@actual] ) && [@actual] >= [@low] && [@actual] <= [@high]
    )
) + 0

Quarters Below Range =
COUNTROWS (
    FILTER (
        ADDCOLUMNS (
            SUMMARIZE ( Guidance, Company[company_key], 'Date'[date_key] ),
            "@actual", [Revenue], "@low", [Guidance Low]
        ),
        NOT ISBLANK ( [@actual] ) && [@actual] < [@low]
    )
) + 0
```

```dax
Guidance Outcome Color =
SWITCH (
    [Guidance Outcome],
    "Above range", "#2E7D32",
    "Within range", "#1565C0",
    "Below range", "#C62828",
    "Not reported yet", "#9E9E9E"
)
```

### Data quality

```dax
Checks Run = COUNTROWS ( 'DQ Checks' )
Checks Passed = CALCULATE ( COUNTROWS ( 'DQ Checks' ), 'DQ Checks'[status] = "passed" ) + 0
Checks With Warnings = CALCULATE ( COUNTROWS ( 'DQ Checks' ), 'DQ Checks'[status] = "warning" ) + 0
Checks With Errors = CALCULATE ( COUNTROWS ( 'DQ Checks' ), 'DQ Checks'[status] = "error" ) + 0
Findings = COUNTROWS ( 'DQ Findings' ) + 0
Last DQ Run (UTC) = MAX ( 'DQ Checks'[checked_at] )

DQ Status Color =
SWITCH (
    SELECTEDVALUE ( 'DQ Checks'[status] ),
    "passed", "#2E7D32",
    "info", "#1565C0",
    "warning", "#EF6C00",
    "error", "#C62828"
)
```

### Labels

```dax
Latest Full Quarter =
CALCULATE ( SELECTEDVALUE ( 'Date'[quarter_label] ), REMOVEFILTERS ( 'Date' ), 'Date'[Relative Quarter] = 0 )

Overview Title = "US tech: " & [Latest Full Quarter] & " (calendar quarter)"

Company Title =
IF (
    HASONEVALUE ( Company[company_key] ),
    SELECTEDVALUE ( Company[company_name] ) & " (" & SELECTEDVALUE ( Company[ticker] ) & ") · "
        & SELECTEDVALUE ( Company[segment] ) & " · fiscal year ends in " & SELECTEDVALUE ( Company[fiscal_year_end] ),
    "Select one company"
)
```

## 4. Pages

Canvas 1280 × 720. Each page has a title, a slicer top right, a row of cards and four visuals.
"Latest full quarter" visuals filter `Date[Relative Quarter] = 0`; history visuals filter
`Relative Quarter` between −19 and 0 (5 years; up to +1 on page 2 so Oracle's newest quarter shows).
All filters are visual-level (Filters pane → "Filters on this visual").

### Page 1 — Overview

How the 20 companies and 5 segments did in the latest full quarter, and the trend behind it.

| Visual | Fields | Filter |
|---|---|---|
| Card (title) | `[Overview Title]` | — |
| Slicer (dropdown) | `Company[segment]` | — |
| 4 cards | `[Revenue]`, `[Revenue YoY %]`, `[Gross Margin %]`, `[Operating Margin %]` | `Relative Quarter` = 0 |
| Matrix "By segment" | Rows `Company[segment]`; `[Revenue]`, `[Revenue YoY %]`, `[Gross Margin %]`, `[Operating Margin %]`, `[FCF Margin TTM %]` | `Relative Quarter` = 0 |
| Table "By company" | `Company[ticker]` + the same measures, sorted by revenue | `Relative Quarter` = 0 |
| Line chart | X `Date[quarter_label]`, Y `[Revenue]`, legend `Company[segment]` | −19 … 0 |
| Scatter | Values `Company[ticker]`, legend `Company[segment]`, X `[Revenue YoY %]`, Y `[Operating Margin %]`, size `[Revenue TTM]` | `Relative Quarter` = 0 |

The segment totals are like-for-like (see Margins): Oracle and HPE have no gross margin in the company
table and are left out of their segments' gross margin.

### Page 2 — Company detail

One company's history and where each number came from. Slicer `Company[ticker]` (dropdown, single select,
NVDA selected).

| Visual | Fields | Filter |
|---|---|---|
| Card (title) | `[Company Title]` | — |
| 4 cards | `[Revenue TTM]`, `[Revenue YoY %]`, `[Operating Margin %]`, `[Free Cash Flow TTM]` | `Relative Quarter` = 0 |
| Line and clustered column chart | X `Date[quarter_label]`; columns `[Revenue]`; lines `[Gross Margin %]`, `[Operating Margin %]` | −19 … +1 |
| Clustered column chart "Cash flow" | X `Date[quarter_label]`; `[Operating Cash Flow]`, `[Capex]`, `[Free Cash Flow]` | −19 … +1 |
| Table "Quarterly figures" | `Date[quarter_label]`, `Financials[Fiscal Quarter]`, `[Revenue]`, `[Operating Income]`, `[Net Income]`, `[Operating Cash Flow]`, `[Capex]` (no totals) | −19 … +1 |
| Table "Lineage" | `Lineage[fiscal_year]`, `[fiscal_quarter]`, `[metric]`, `[value]`, `[method]`, `[tag]`, `[source_filed]`, `[source_url]` | — |

Clicking a column in the revenue chart filters the lineage table to that quarter. Method `fy_minus_9m` =
full year (10-K) − nine months (10-Q), `ytd_diff` = year-to-date difference, `direct` = reported as a quarter;
`source_url` opens the filing on EDGAR.

### Page 3 — Actual vs guidance

Actual revenue against the company's own guidance range (5 companies × 10 quarters). Slicer
`Company[ticker]` (single select, NVDA selected; filter `[Guidance Mid]` is not blank, so only guided
companies are listed). The slicer does **not** filter the cards and the bar chart (page `visualInteractions`:
NoFilter), so they always show all five companies.

| Visual | Fields | Filter |
|---|---|---|
| 4 cards | `[Quarters Above Range]`, `[Quarters Within Range]`, `[Quarters Below Range]`, `[Revenue vs Guidance Mid %]` | — |
| Line chart | X `Date[quarter_label]`; `[Revenue]`, `[Guidance Low]`, `[Guidance High]`, `[Guidance Mid]` | `[Guidance Mid]` not blank |
| Clustered bar chart | Y `Company[ticker]`, X `[Revenue vs Guidance Mid %]` | — |
| Table | `Company[ticker]`, `Guidance[Fiscal Quarter]`, `Date[quarter_label]`, `Guidance[issued_date]`, `[Guidance Low]`, `[Guidance High]`, `[Guided Revenue]`, `[Revenue vs Guidance Mid %]`, `[Guidance Outcome]` (no totals) | — |

`Company[ticker]` and `Date[quarter_label]` must stay in the table: they are what filters `Financials`, so
`[Guided Revenue]` shows the actual for that row.

### Page 4 — Data quality

What is checked on every load, and what is known to be imperfect. Slicer `DQ Checks[severity]`.

| Visual | Fields |
|---|---|
| 6 cards | `[Checks Run]`, `[Checks Passed]`, `[Checks With Warnings]`, `[Checks With Errors]`, `[Findings]`, `[Last DQ Run (UTC)]` |
| Table "Checks" | `DQ Checks[check_name]`, `[severity]`, `[status]`, `[affected_rows]`, `[description]`, sorted by findings |
| Table "Findings" | `DQ Findings[check_name]`, `[Ticker]`, `[Quarter]`, `[metric]`, `[detail]` |

Clicking a check filters the findings (relationship on `check_name`).

### Possible additions

Conditional formatting (`[Guidance Outcome Color]`, `[DQ Status Color]` as background "Field value"),
drill-through from the overview table to the company page, and syncing the segment slicer across pages.

## 5. Verify the finished report

Values from the database on 2026-12-17 (latest full quarter **2026 Q3**). After a later refresh the
latest quarter may have moved; the historical values stay the same.

| Where | Expected |
|---|---|
| Row counts (Data view) | Company 20, Date 40, Financials 679, Guidance 50, Lineage 4,413, DQ Checks 15, DQ Findings 106 |
| Overview cards (2026 Q3, all segments) | Revenue **985.1 bn**, YoY **+34.0%** (20 companies), gross margin **58.8%**, operating margin **33.9%** |
| Overview matrix, segment level | Hardware & Devices 230.5 bn / GM 38.7%; Internet & Media 407.0 bn / 59.4%; Memory & Storage 73.9 bn / 83.1%; Semiconductors 162.1 bn / 67.9%; Software 111.6 bn / GM 67.8% (Microsoft only — Oracle has no gross profit) |
| Company detail AAPL | 2024 Q3 = FY2024 Q4: revenue **94.93 bn**, gross margin 46.2%, lineage method `fy_minus_9m`; Revenue TTM (2026 Q3) **478.8 bn**, FCF TTM **136.1 bn** |
| Company detail MSFT | 2024 Q3 = FY2025 Q1: revenue **65.585 bn** |
| Company detail NVDA | FCF TTM (2026 Q3) **148.7 bn**; FCF blank for the Q4s 2018–2022 (no capex) |
| Guidance, all companies | **27** above, **18** within, **0** below; actual vs midpoint **+4.6%** |
| Guidance NVDA | FY2025 Q3 (2024 Q3): low 31.85 / high 33.15 / mid 32.5 bn, actual **35.082 bn**, **+7.9%**, Above range; 9 of 9 reported quarters above range |
| Data quality | 15 checks: 10 passed, 4 warnings, 1 info, 0 errors; 106 findings |

If a margin differs, check that the margin uses the "revenue only where the numerator exists" form; if
YoY differs, check `Revenue PY` and that the visual has exactly one quarter in context.
