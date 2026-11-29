# Project management – five Agile sprints

The team ran the project as five two-week sprints on a ClickUp board (public view-only link: https://sharing.clickup.com/90141697041/l/h/6-901423111570-1/e44da8875c4c80c), as set out in
the approved proposal (D.1) and reported in the midterm status report (D.3.1).

**Roles.** Claudine Reid – Data Analyst & Project Manager (scope, requirements, governance);
Puhua Yang – Data Engineer (acquisition, cleaning, database); Haowei Zhang – Dashboard Developer
(dashboard, testing, repository).

**Agile practices used**

| Practice | How it shows in this project |
|---|---|
| Time-boxed sprints with a sprint goal | Five 2-week sprints, each ending in a deliverable (below) |
| Product backlog of user stories | ClickUp tasks written against D.4.1 requirement IDs (FR-xx / NFR-xx) |
| MoSCoW prioritization | Must / Should / Could priorities in D.4.1 drive build order: Must items first, FR-12/FR-13 (Should) next, FR-14 (Could) last |
| Definition of Done | A task is done when its acceptance criterion (AC-xx) passes and the code is committed to GitHub |
| Incremental delivery | Prototype (Streamlit, synthetic data) → schema → real-data pipeline → web dashboard |
| Inspect and adapt | Change requests CR-01 – CR-03 and the YoY defect caught by validation (see acceptance log) |
| Continuous integration mindset | `run_pipeline.py` exits non-zero on failed validation; `pytest` suite runs in < 1 s |
| Transparency | Public repository, ClickUp board shared with the instructor, acceptance log in `docs/` |

## Sprint plan and outcome

| Sprint | Weeks | Sprint goal | Main backlog items (owner) | Deliverable / increment |
|---|---|---|---|---|
| **1 – Research & acquisition** | 1–2 | Fix scope and comparable metrics; identify public sources | Research scope and Canada–U.S. metrics (Claudine); identify and stage CIHI and OPTN/SRTR sources (Puhua) | D.1 Proposal (submitted Sep 27, revised Oct 2, approved Oct 4, 2026) |
| **2 – Cleaning, standardization & requirements** | 3–4 | Working ETL skeleton and agreed requirements | Python extraction and policy scraper with Requests/BeautifulSoup (Haowei/Puhua); initial MySQL DDL (Puhua); D.4.1 requirements with MoSCoW (Claudine); Streamlit diagnostic prototype (Haowei) | D.4.1 User Requirements (Oct 23, 2026) |
| **3 – Exploratory analysis, design & testing** | 5–6 | Validated data model and design | Observation-based / dimensional schema refactor (Puhua); automated tests (Haowei/Puhua); D.4.2 design (Claudine/team); midterm report (team) | D.4.2 Design (Oct 30, 2026); D.3.1 Midterm (Nov 6, 2026) |
| **4 – Dashboard development & full ETL** | 7–8 | Real public data end to end | Replace synthetic demo data with CIHI / SRTR / StatCan / Census sources; provenance manifest; quality gate and quarantine; transactional loader; dashboard pages, filters, reset, export | Working pipeline + dashboard on real data |
| **5 – Validation & wrap-up** | 9–10 | Prove accuracy and package for submission | Independent validation (AC-05); acceptance tests AC-01–AC-14; documentation; repository packaging; hosted dashboard | **D.4.3 Full Application (Dec 1, 2026)**; D.4.4/D.4.5 manuals and final presentation follow |

## How the sprints map to the codebase

| Sprint | Files |
|---|---|
| 1 | `config/sources.json`, `data/raw/*`, `docs/data_sources.md` |
| 2 | `acquire_cihi.py`, `acquire_optn_srtr.py`, `scrape_policy.py`, `standardize.py` |
| 3 | `sql/schema.sql`, `sql/schema_sqlite.sql`, `tests/test_pipeline.py`, `docs/data_dictionary.md` |
| 4 | `quality.py`, `analytics.py`, `db_common.py`, `load_mysql.py`, `load_sqlite.py`, `export_dashboard.py`, `dashboard/` |
| 5 | `validate.py`, `run_pipeline.py`, `tests/browser_acceptance.js`, `docs/acceptance_test_log.md`, `docs/validation_report.md`, `README.md` |

## Adaptations made during the sprints

* **Sprint 4:** the midterm prototype used synthetic demo records. They were removed; every value in the
  application now comes from a cited public source.
* **Sprint 4:** OPTN/SRTR offered no open JSON API for national aggregates → CR-01.
* **Sprint 5:** independent validation caught an integer-division defect in the year-over-year view; fixed
  and re-tested before release.
* **Sprint 5:** a shareable web dashboard was added so reviewers need no Power BI licence → CR-02; it is published with GitHub Pages and rebuilt by a GitHub Actions workflow.
* **Sprint 5:** provincial CIHI Excel tables (2024–2025 summary statistics, historical volumes, CORR dialysis) were added; the parsers check every table’s internal totals → CR-03.
* **Sprint 5:** the MySQL 8 load was verified on GitHub Actions with a MySQL 8.0 service container (AC-04). The ClickUp board was updated to match: Sprint 4 renamed after CR-02 (no DAX/Power BI build), and the Sprint 4 tasks and the completed Sprint 2, 3 and 5 tasks were set to their real status.
