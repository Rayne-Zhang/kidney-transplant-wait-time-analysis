# Why Are Patients Waiting So Long to Get New Kidneys in Canada?

**BSMM 8730 – Data Acquisition and Management · Group 6 · Deliverable D.4.3 Project Full Application**

Puhua Yang (Data Engineer) · Haowei Zhang (Dashboard Developer) · Claudine Reid (Data Analyst & Project Manager)

A reproducible data pipeline and interactive dashboard that brings together public kidney-transplant,
donor, dialysis and wait-list indicators for Canada (CIHI), benchmarks them against U.S. figures
(OPTN/SRTR) where definitions allow, and adds reviewed provincial policy context.

| | |
|---|---|
| **Live dashboard** | https://rayne-zhang.github.io/kidney-transplant-wait-time-analysis/dashboard/ (GitHub Pages – opens in any browser, nothing to install) |
| **Offline dashboard** | [`dashboard/index.html`](dashboard/index.html) – double-click to open after cloning |
| **Repository** | https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis |
| **ClickUp board** | https://sharing.clickup.com/90141697041/l/h/6-901423111570-1/e44da8875c4c80c (public, view-only) |
| **Requirements / design** | [`docs/deliverables/`](docs/deliverables/) (D.1, D.4.1, D.4.2, D.3.1) |
| **Deployment document (D.4.4)** | [`docs/deployment_document.md`](docs/deployment_document.md) |
| **User guide (D.4.5)** | [`docs/user_guide.md`](docs/user_guide.md) |
| **Final report (D.5)** | [`paper/final_report.pdf`](paper/final_report.pdf) – IEEE format; source `paper/final_report.tex`; AI prompt log [`paper/prompt_log.md`](paper/prompt_log.md) |
| **Database connection** | [`docs/database_connection.md`](docs/database_connection.md) – MySQL 8 verified ([`mysql_run.txt`](docs/test_evidence/mysql_run.txt)) |
| **Acceptance tests** | [`docs/acceptance_test_log.md`](docs/acceptance_test_log.md) (AC-01 – AC-14) |
| **Validation (AC-05)** | [`docs/validation_report.md`](docs/validation_report.md) – 96/96 checks pass |

---

## 1. Quick start (one command)

```bash
git clone https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis.git
cd kidney-transplant-wait-time-analysis
python -m pip install -r requirements.txt
python run_pipeline.py              # SQLite fallback – no database server needed
```

The command acquires the data, records provenance, cleans and validates it, quarantines failing
records, loads the database in one transaction, rebuilds the dashboard and runs the independent
validation. It finishes in about a second and exits non-zero if anything fails.

| Command | What it does |
|---|---|
| `python run_pipeline.py` | Full run, loads `data/processed/kidney.db` (SQLite) |
| `python run_pipeline.py --db mysql` | Full run, loads MySQL 8 (`kidney_prod_db`) **and** SQLite – see [database connection guide](docs/database_connection.md) |
| `python run_pipeline.py --offline` | Same, without any network calls (uses files already in `data/raw/`) |
| `python run_pipeline.py --validate-only` | Re-runs the AC-05 reconciliation only |
| `python -m pytest -q` | 25 automated tests (quality gate, schema constraints, normalization, privacy) |
| `node tests/browser_acceptance.js $PWD/dashboard/index.html` | Browser tests for filters, reset, CSV export and load time |

Python 3.10+ is required (tested on 3.13). MySQL 8.0 is optional.

## 2. Repository structure

```
kidney-transplant-wait-time-analysis/
├── README.md                    ← this portal page
├── run_pipeline.py              ← one-command orchestrator (stages 1-8)
├── requirements.txt
├── index.html                   ← redirects the GitHub Pages site root to the dashboard
├── .github/workflows/pipeline.yml ← CI: runs the pipeline + tests on GitHub and commits outputs
├── .env.example                 ← copy to .env for MySQL credentials (never commit .env)
├── config/
│   ├── sources.json             ← source registry: URL, period, retrieval date, terms (FR-02)
│   ├── indicators.json          ← indicator dictionary: definition, population, unit, rule (NFR-07)
│   └── comparison_rules.json    ← Canada–U.S. compatibility decisions (FR-10)
├── src/kidney_pipeline/
│   ├── config.py                ← paths, registries, credentials from environment
│   ├── provenance.py            ← source manifest with SHA-256 + retrieval date (FR-02)
│   ├── acquire_cihi.py          ← CIHI Excel download / sheet extracts + HTML tables (FR-01)
│   ├── cihi_tables.py           ← parsers for CIHI Tables 1A, 2A, 2C, 4, historical 1-2, dialysis 3
│   ├── acquire_optn_srtr.py     ← OPTN/SRTR JSON + OPTN CSV exports (FR-01)
│   ├── scrape_policy.py         ← Requests + BeautifulSoup provincial pages (FR-01, FR-14)
│   ├── standardize.py           ← names, geography codes, periods, units (FR-04)
│   ├── quality.py               ← checks, issue log, quarantine (FR-03, NFR-01)
│   ├── analytics.py             ← per-million-population rates (FR-06, FR-10)
│   ├── db_common.py             ← transactional, parameterized loader (FR-05, NFR-06)
│   ├── load_mysql.py            ← MySQL 8 loader (FR-05)
│   ├── load_sqlite.py           ← SQLite fallback loader
│   ├── export_dashboard.py      ← reporting views → dashboard (FR-07 – FR-13)
│   └── validate.py              ← independent recalculation (NFR-02, AC-05)
├── sql/
│   ├── schema.sql               ← MySQL 8 DDL: PKs, FKs, CHECKs, 7 reporting views
│   ├── schema_sqlite.sql        ← same model for SQLite
│   └── validation_queries.sql   ← diagnostic integrity / reconciliation queries
├── data/
│   ├── raw/                     ← original inputs, never edited
│   │   ├── cihi/                ← CIHI Excel workbooks (downloaded) + xlsx_manifest.csv (SHA-256)
│   │   │   └── sheet_extracts/  ← verified cell-for-cell extracts of the sheets used
│   │   ├── cihi_html_extracts/  ← CIHI HTML tables in published layout
│   │   ├── optn_srtr/           ← SRTR JSON staging file (+ optional OPTN CSV exports)
│   │   ├── population/          ← Statistics Canada / U.S. Census denominators
│   │   └── policy/              ← reviewed provincial policy snapshot
│   ├── processed/               ← kidney.db, approved observations, manifest, DQ log, validation
│   └── quarantine/              ← records that failed a critical check
├── dashboard/
│   ├── template.html            ← dashboard source (HTML/CSS/JS)
│   ├── index.html               ← generated stand-alone dashboard (data inlined)
│   ├── dashboard_artifact.html  ← generated copy used for the hosted link
│   └── data/dashboard_data.json ← data contract exported from the reporting views
├── docs/                        ← sources, data dictionary, DB guide, tests, sprints, deliverables
├── tests/                       ← pytest suite + browser acceptance script
└── logs/                        ← one log per pipeline run
```

## 3. Data sources

All data are public and aggregate. Full details, licences and the access-method decision for each
source are in [`docs/data_sources.md`](docs/data_sources.md).

| Source | What we use | URL |
|---|---|---|
| CIHI – Annual statistics on organ replacement in Canada, 2014–2023 | Donors, transplants, incident ESKD by treatment, wait-list (2023) | https://www.cihi.ca/en/annual-statistics-on-organ-replacement-in-canada-2014-to-2023 |
| CIHI – Summary statistics on organ transplants, wait-lists and donors (2025) | 2025 transplants, donors, wait-list, removals | https://www.cihi.ca/en/summary-statistics-on-organ-transplants-wait-lists-and-donors |
| CIHI – Summary statistics data tables 2024 and 2025 (.xlsx) | Kidney transplants, kidney wait-list, deaths/withdrawals by province; deceased donors by province/region | https://www.cihi.ca/sites/default/files/document/summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx · https://www.cihi.ca/sites/default/files/document/corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx |
| CIHI – CanODT Historical ODT Volumes 1981–2024 (.xlsx) | National kidney transplants by donor type, donors 2010–2024 | https://www.cihi.ca/sites/default/files/document/historical-odt-volumes-1981-2024-data-tables-en.xlsx |
| CIHI – CORR Dialysis and Pre-emptive Kidney Transplant 2015–2024 (.xlsx) | Incident ESKD patients by province (count, per million) | https://www.cihi.ca/sites/default/files/document/dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx |
| CIHI – Deceased/Living Donation Summary Volumes 2024 (.xlsx) | Downloaded and hash-verified; not parsed (duplicates 2024 summary tables) | https://www.cihi.ca/sites/default/files/document/deceased-and-living-donation-transplantation-canada-2024-data-tables-en.xlsx |
| OPTN/SRTR 2024 Annual Data Report – Kidney & Overview | U.S. kidney wait-list, transplants, donors, mortality | https://srtr.hrsa.gov/adr/2024/Kidney/ |
| OPTN National Data (optional CSV exports) | U.S. annual series | https://www.hrsa.gov/optn/data |
| Statistics Canada – Annual Demographic Estimates 2023, 2024 | Population denominators | https://www150.statcan.gc.ca/n1/pub/91-215-x/91-215-x2023002-eng.htm |
| U.S. Census Bureau – Vintage 2024 estimates | Population denominators | https://www.census.gov/library/stories/2024/12/population-estimates.html |
| Provincial pages (Nova Scotia, Ontario, British Columbia) | Consent model, registration channels | see `data/raw/policy/` |

## 4. Database

Observation-based relational model from Design D.4.2 §6: `source_dataset`, `geography`,
`reporting_period`, `indicator`, `category`, `observation`, `policy_context`, `comparison_rule`,
`etl_run`, `dq_issue` – with primary keys, foreign keys, a UNIQUE observation grain and CHECK
constraints that keep missing values NULL (never zero). The dashboard reads only seven reporting
views (`vw_observation_report`, `vw_yoy_change`, `vw_kpi_latest`, `vw_canada_us_comparison`,
`vw_sources_definitions`, `vw_policy_context`, `vw_data_quality_summary`).

* DDL: [`sql/schema.sql`](sql/schema.sql) (MySQL 8) · [`sql/schema_sqlite.sql`](sql/schema_sqlite.sql)
* Connection guide (MySQL Workbench, Python, Power BI, SQLite): [`docs/database_connection.md`](docs/database_connection.md)
* Field-level definitions: [`docs/data_dictionary.md`](docs/data_dictionary.md)

## 5. Dashboard

Five pages: **Overview** (headline tiles + trends), **Provincial patterns** (coverage matrix, values,
policy context), **Donors & wait-lists**, **Canada–U.S.** (comparisons gated as
compatible / qualified / incompatible) and **Sources & methods** (datasets, definitions, limitations,
data-quality log). Filters: year range and province/region (FR-08), **Reset filters** (FR-12),
**Export CSV** of the filtered rows with source columns (FR-13).

The dashboard is published with GitHub Pages (*Settings → Pages → Deploy from branch → `main` / root*):
https://rayne-zhang.github.io/kidney-transplant-wait-time-analysis/dashboard/. The GitHub Actions workflow re-runs the pipeline on every change to the code or raw
data and commits the regenerated database and dashboard, which Pages then republishes.

## 6. Requirement traceability

| Requirement | Where it is implemented | Evidence |
|---|---|---|
| FR-01 collect CIHI / OPTN-SRTR / provincial web data | `acquire_cihi.py`, `acquire_optn_srtr.py`, `scrape_policy.py` | `data/processed/source_manifest.csv` |
| FR-02 source, period, retrieval date | `provenance.py`, `config/sources.json`, `source_dataset` table | manifest, Sources page |
| FR-03 missing / duplicate / format issues | `standardize.py`, `quality.py` | `dq_issues.csv`, `data/quarantine/` |
| FR-04 standardization | `standardize.py` | tests `test_geography_normalization`, `test_parse_value_*` |
| FR-05 MySQL storage | `schema.sql`, `load_mysql.py` (+ `load_sqlite.py`) | `etl_run` status `committed` |
| FR-06 indicator queries | reporting views `vw_*` | `export_dashboard.py` |
| FR-07 / FR-09 trends, donor & transplant indicators | Overview, Donors & wait-lists pages | screenshots in `docs/test_evidence/` |
| FR-08 year + province filters | dashboard filter bar | `browser_acceptance_run.txt` |
| FR-10 gated Canada–U.S. comparison | `comparison_rules.json`, `vw_canada_us_comparison` | validation check “Incompatible comparisons expose no values” |
| FR-11 sources, definitions, limitations | Sources & methods page, `vw_sources_definitions` | screenshot |
| FR-12 reset | **Reset filters** button | AC-10 |
| FR-13 export | **Export CSV** button | AC-11 |
| FR-14 policy context | `scrape_policy.py`, `policy_context` table | Provincial patterns page |
| NFR-01 / NFR-06 quality & integrity | `quality.py`, schema constraints, `integrity_checks()` | pytest, AC-04 |
| NFR-02 accuracy | `validate.py` | `docs/validation_report.md` |
| NFR-03 performance | static page, pre-computed views | AC-12 (< 1 s per page) |
| NFR-05 privacy | aggregate data only | `test_no_identifiable_patient_fields` |
| NFR-07 traceability | `evidence` column on every observation | CSV export columns |
| NFR-09 maintainability | this repository | AC-13 |
| NFR-10 compliance | robots.txt check, attribution, short quotes | `scrape_policy.py` |

## 7. Known limitations

Province-level kidney transplant and wait-list values are published by CIHI only for the seven
provinces with transplant programmes and only for 2024–2025 (by province of treatment); deceased
donors are by province or region of procurement (2020–2025). CIHI revises earlier years in each
release, so the same year can differ slightly between files; the pipeline keeps every value, logs each
difference as a `cross_release_revision` warning and reports one source per year. Several comparisons
with the U.S. are deliberately marked incompatible. The dashboard is descriptive: it does not establish
causes, predict any patient’s outcome or replace medical advice. See the Sources & methods page for the
full list.

## 8. Project management

Work ran in five two-week Agile sprints tracked on ClickUp – see [`docs/agile_sprints.md`](docs/agile_sprints.md).

## 9. Attribution

Contains information from the Canadian Institute for Health Information (CIHI), the Organ
Procurement and Transplantation Network / Scientific Registry of Transplant Recipients (HRSA),
Statistics Canada (Open Licence) and the U.S. Census Bureau. The analyses and conclusions are
those of the authors, not of the data providers.
