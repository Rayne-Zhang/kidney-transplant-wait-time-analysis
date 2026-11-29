# Acceptance test log – AC-01 to AC-14

Format follows D.4.1 §5 and Design D.4.2 §7.4: requirement ID, input/action, expected result, actual result,
status (Pass / Fail / Not Applicable), reviewer and date.

* **Test date:** 2026-11-28 (America/Toronto)
* **Environment:** Linux, Python 3.13, SQLite 3.53, Chromium (Playwright) for browser tests; GitHub Actions
  (ubuntu-latest, Python 3.12, MySQL 8.0 service container) re-runs the pipeline, the MySQL checks and the tests
  on every push. Dashboard: `dashboard/index.html` and the GitHub Pages site.
* **Data:** latest run recorded in `etl_run` (status `committed`): 666 staged records, 675 approved observations
  (incl. 9 derived per-million rates; 606 shown through the reporting view), 1 quarantined record,
  88 data-quality issues logged.
* **Evidence folder:** [`docs/test_evidence/`](test_evidence/) – `pytest_run.txt`, `browser_acceptance_run.txt`, `mysql_run.txt`,
  dashboard screenshots; plus `docs/validation_report.md`, `data/processed/*.csv`, `data/raw/cihi/*manifest.csv`.
* **Reviewer sign-off:** each row has a reviewer column for the team member who re-checks it.

## Summary

| ID | Short name | Status |
|---|---|---|
| AC-01 | Datasets imported and documented | Pass |
| AC-02 | Data-quality record produced | Pass |
| AC-03 | Standardized fields follow definitions | Pass |
| AC-04 | Validated load + key-relationship checks | Pass (MySQL 8.0.46 + SQLite) |
| AC-05 | Indicators match independent calculation | Pass (96/96) |
| AC-06 | Year and province filters update metrics | Pass |
| AC-07 | Visuals show indicators, labels, units, periods | Pass |
| AC-08 | Canada–U.S. comparisons documented / gated | Pass |
| AC-09 | Pages identify sources and limitations | Pass |
| AC-10 | Reset restores default filters | Pass |
| AC-11 | Export opens and contains selected data | Pass |
| AC-12 | Pages load within 10 seconds | Pass |
| AC-13 | Repository reproduces the workflow | Pass |
| AC-14 | No identifiable data; attribution present | Pass |

## Detailed records

| ID | Requirement(s) | Input / action | Expected result | Actual result | Status | Reviewer |
|---|---|---|---|---|---|---|
| **AC-01** | FR-01, FR-02 | `python run_pipeline.py`; inspect `data/processed/source_manifest.csv`, `data/raw/cihi/xlsx_manifest.csv` and the `source_dataset` table | Every selected dataset imported; source, reporting period and retrieval date recorded | 13 registered sources in `source_dataset`, 12 loaded: CIHI annual statistics 2014–2023 (HTML), CIHI 2025 summary page, CIHI Excel summary tables 2024 and 2025, historical volumes 1981–2024, CORR dialysis 2015–2024, SRTR 2024 ADR (JSON), StatCan 2023/2024, Census V2024, 6 reviewed policy notes. The CIHI 2024 summary-volumes workbook was downloaded and hash-verified but is not parsed (duplicates the 2024 summary tables). Each source has URL, period, retrieval date 2026-11-28 and SHA-256. OPTN CSV exports are optional and recorded as missing. | **Pass** | |
| **AC-02** | FR-03, NFR-01 | Run pipeline; open `data/processed/dq_issues.csv`, `data/quarantine/quarantine_latest.csv`; `pytest -k "quality or duplicate or missing"` | Record of missing values, duplicates and format issues | 88 issues logged: 10 missing values (CIHI “—” cells, stored as NULL), 16 cross-release revisions (e.g. 2023 deceased donors 951 vs 950; 2024 kidney transplants 1,823 vs 1,861), 1 critical duplicate (conflicting Canada population for July 1 2023) quarantined, 14 passed reconciliations (ESKD totals; provinces = Canada for kidney transplants and wait-lists 2024/2025), 45 source-selection decisions, 2 scope notes. Unit tests exercise the format, range, FK, required-field and duplicate paths. | **Pass** | |
| **AC-03** | FR-04 | `pytest -k "geography or parse_value or cihi"`; inspect `observations_approved.csv` | Geography codes, period labels, units and statuses follow `docs/data_dictionary.md` | Normalization tests pass (“Que.*” → `CA-QC`, “B.C.” → `CA-BC`, “Other Atlantic” → `CA-OATL`, “4,021” → 4021, “n/a”/“—” → NULL). All rows use `CY<year>` / `DEC31-<year>` periods and dictionary units; CHECK constraints accept every row. | **Pass** | |
| **AC-04** | FR-05, NFR-06 | Load database; `integrity_checks()`; `sql/validation_queries.sql`; `pytest -k schema` | Validated records load; database checks identify invalid key relationships | SQLite: one transaction committed; post-load reconciliation 675/675 rows and values; orphan keys = 0, duplicate grain = 0, negative values = 0. Orphan FK insert raises `IntegrityError`; zero-filled “missing” value rejected by CHECK. MySQL 8.0.46 (GitHub Actions service container, run `20261129T123002Z`): `python run_pipeline.py --db both` committed the same 675 observations; all 10 tables and 7 views have the same row counts as SQLite; value totals equal for all 41 indicators; integrity checks = 0; `sql/validation_queries.sql` orphan/duplicate/reconciliation/gating queries return 0 rows. Evidence: `docs/test_evidence/mysql_run.txt` (`tests/mysql_evidence.py`). | **Pass** | |
| **AC-05** | NFR-02 | `python run_pipeline.py --validate-only` | Dashboard indicators equal independently calculated values | 96 of 96 checks pass. Raw-file recalculation = DB view = dashboard for: 30 CIHI annual donor/transplant values, 10 ESKD totals, 9 YoY changes, 31 provincial and national kidney transplant and kidney wait-list values (2024, 2025) recomputed from the CIHI sheet cells, 4 “provinces add up to Canada” checks, historical 2024 kidney total, 8 per-million rates, U.S. adult + pediatric, gated comparison, row counts. **Defect found and fixed:** the first run failed 9 YoY checks (SQLite integer division); `vw_yoy_change` was corrected and re-tested. | **Pass** | |
| **AC-06** | FR-08 | Browser test: From 2018, To 2020; Province = Nova Scotia / Ontario | All displayed metrics update | Kidney-transplant tile changed from 1,869 (2025) to 1,459 (2020); charts, tables and the active-filter line updated. Nova Scotia shows 112 kidney transplants (2025); Ontario 772. Indicators CIHI does not publish by province (living donors) show “Not reported”, never national values. Provincial bar chart highlights the selected province. | **Pass** | |
| **AC-07** | FR-07, FR-09, NFR-04 | Visual review of Overview, Provincial patterns and Donors & wait-lists (desktop + phone, light + dark) | Indicators, labels, units and reporting periods shown accurately without missing values | Every tile shows value, unit, year and source link; charts have titles, units, legends and end labels; tables show unit and status. Missing values display “–” / “Not reported”, never 0. | **Pass** | |
| **AC-08** | FR-10 | Canada–U.S. page; validation check “Incompatible comparisons expose no side-by-side values” | Each comparison documented; incompatible ones excluded or flagged | 6 rules reviewed: 2 compatible (deceased donors 21.68 vs 49.95 pmp; living donors 14.34 vs 20.65 pmp – both 2024), 1 qualified (kidney transplants 44.15 vs 83.78 pmp, 2024, counting-rule caveat), 3 incompatible (wait-list size, mortality while waiting, time to transplant) shown with reasons and no numbers. | **Pass** | |
| **AC-09** | FR-11 | Review Sources & methods page and each tile | Sources and limitations disclosed | All 13 datasets (URL, organization, period, retrieval date, coverage, terms), indicator definitions with aggregation rules, 8 limitations and the data-quality log; every tile and table row links to its source. | **Pass** | |
| **AC-10** | FR-12 | Browser test: change filters, click **Reset filters** | Default filters restored | After reset: From 2010, To 2025, Province = Canada (national); tile back to 1,869. | **Pass** | |
| **AC-11** | FR-13 | Browser test: Canada 2018–2020, **Export CSV**; open file | File opens and contains selected data | `kidney_dashboard_CA_2018-2020_overview.csv` opened: header line with filters and run id, 33 rows, years 2018–2020 only, with source URL and evidence columns. | **Pass** | |
| **AC-12** | NFR-03 | Browser test: load each page, measure until content rendered | ≤ 10 s per standard page | Overview 395 ms, Provincial 71 ms, Donors 60 ms, Canada–U.S. 31 ms, Sources 34 ms. | **Pass** | |
| **AC-13** | NFR-09 | Fresh clone → `pip install -r requirements.txt` → `python run_pipeline.py`; GitHub Actions run | Repository contains scripts, DB definitions and docs to reproduce | One command rebuilds database, dashboard and validation (exit code 0); the GitHub Actions workflow repeats the run on GitHub and commits the outputs. | **Pass** | |
| **AC-14** | NFR-05, NFR-10 | `test_no_identifiable_patient_fields`; review footer and Sources page | No identifiable patient information; attribution present | No person-level columns; all values are national, provincial or state aggregates. Footer and README attribute CIHI, OPTN/SRTR (HRSA), Statistics Canada, U.S. Census Bureau and provincial pages. | **Pass** | |

## Change requests recorded during implementation

| ID | Requirement | Change | Reason | Status |
|---|---|---|---|---|
| CR-01 | FR-01 | OPTN/SRTR data staged as JSON from the Annual Data Report text (plus optional OPTN CSV exports) instead of a live JSON API | No open, unauthenticated aggregate JSON API exists (Design D.4.2 §7.1 asked the team to confirm) | Accepted |
| CR-02 | NFR-08, scope | Interactive web dashboard (HTML/JS reading the same reporting views) published on GitHub Pages; Power BI remains supported through the same views | Reviewers can open a link without installing Power BI; Power BI Service publishing depended on licensing (D.4.2 §5) | Proposed to instructor |
| CR-03 | FR-01, FR-08 | CIHI workbooks read either directly or from verified cell-for-cell sheet extracts (hash-checked) | The build environment could not save the workbooks; the extracts make the run reproducible offline and are compared with the workbook whenever it is downloaded | Accepted |

## Open items

None for D.4.3. The MySQL 8 run (formerly open under AC-04) was completed on GitHub Actions on 2026-11-29; see AC-04.

## Re-run on GitHub Actions (2026-11-29)

The `Pipeline and dashboard` workflow re-ran the full pipeline on GitHub's servers (run `20261129T121857Z`). It downloaded all five CIHI workbooks directly from cihi.ca and committed them to `data/raw/cihi/`. All 11 parsed sheets match the stored extracts cell for cell; the run logged these 11 matches as extra info issues (99 issues in total). Validation passed 96/96, pytest passed 25/25, 675 observations were approved and 1 was quarantined. The first workflow run showed that pandas turns CIHI's literal "n/a" cells into blanks (160 cells in Table 1A). The comparison was fixed with `keep_default_na=False` and re-run. No data values changed.
