# D.4.5 User Guide – Kidney Wait Monitor

**Project:** Why Are Patients Waiting So Long to Get New Kidneys in Canada?
**Course:** BSMM 8730 – Data Acquisition and Management (Fall 2026) · **Group 6**
**Application version:** v1.0.0 · **Guide version:** 1.0 · **Date:** November 29, 2026

## 1. Overview

### 1.1 Product purpose

Kidney Wait Monitor brings together public Canadian data on kidney transplants, wait-lists, organ donors and dialysis (from CIHI), with U.S. context from OPTN/SRTR. It is meant to help the stakeholders named in the requirements document (D.4.1) see where and when the kidney wait-list grows or shrinks:

- patients and families
- health administrators and policy planners
- organ donation organizations
- awareness and communications teams

Every number on screen links to its source. A Canada–U.S. comparison is shown only when the two definitions match.

The dashboard describes trends only. It does not explain why a patient waits, predict any individual outcome or give medical advice.

### 1.2 System requirements

| Use | You need |
|---|---|
| View the dashboard (most users) | A current web browser (Chrome, Edge, Firefox or Safari, released in the last two years), an internet connection, and a screen at least 360 px wide. Phones and tablets work. No account, plug-in or installation. |
| Re-run the data pipeline (analysts) | Python 3.10 or newer, about 100 MB of free disk space, and internet access (or use `--offline`). |
| Query the database (analysts) | MySQL 8.0 with MySQL Workbench or Power BI, or any SQLite viewer for `data/processed/kidney.db`. |

## 2. Getting Started

### 2.1 Installation steps

**Dashboard: nothing to install.** Open
https://rayne-zhang.github.io/kidney-transplant-wait-time-analysis/dashboard/

**Offline copy:** download the repository as a ZIP (GitHub → **Code** → **Download ZIP**), unzip it, and double-click `dashboard/index.html`. All data is inside the page.

**Pipeline (optional):**

```
git clone https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis.git
cd kidney-transplant-wait-time-analysis
python -m pip install -r requirements.txt
python run_pipeline.py              # add --offline to use the saved source files
```

The run ends with a line such as `validation={'checks': 96, 'passed': 96, 'failed': 0}` and rebuilds `dashboard/index.html`.

### 2.2 Initial login and setup

- **Dashboard:** there is no login. The site shows only public, aggregate data, so no user account is needed.
- **Project board:** the ClickUp link is public and view-only: https://sharing.clickup.com/90141697041/l/h/6-901423111570-1/e44da8875c4c80c
- **MySQL (analysts only):** ask the data engineer for the read-only account `kidney_reader`. Then connect to the team MySQL host, port 3306, schema `kidney_prod_db`. To load data yourself, copy `.env.example` to `.env` and enter your own user name and password. The `.env` file is never committed. Full steps are in `docs/database_connection.md`.
- **First view:** the dashboard opens on **Overview** with the default filters *From 2010*, *To 2025*, *Canada (national)*.

## 3. Core Features

### 3.1 Pages

| Page | What it shows |
|---|---|
| Overview | Headline tiles (kidney transplants, kidney wait-list, deaths while waiting, deceased and living donors, new ESKD patients) with year-over-year change, plus trend charts |
| Provincial patterns | Province-by-province bars for a chosen indicator; the selected province is highlighted |
| Donors & wait-lists | Donor, transplant, wait-list and dialysis series as charts and tables |
| Canada–U.S. | Each proposed comparison with its decision: compatible, qualified or incompatible (incompatible ones show the reason instead of numbers) |
| Sources & methods | Datasets, indicator definitions with search, known limitations and the data-quality log |

![Overview filtered to Ontario](test_evidence/ug_overview_filtered.png)

*Figure 1. Overview with the Province filter set to Ontario. The line on the right confirms the active filters.*

### 3.2 Filtering and searching data

1. **Year range:** pick **From year** and **To year**. Tiles show the latest year inside the range; charts and tables show only those years.
2. **Province / region:** pick a province or Canada (national). Indicators that CIHI does not publish for a province show **Not reported** instead of a national figure.
3. **Indicator on Provincial patterns:** use the drop-down above the bar chart to switch between, for example, kidney transplants and kidney wait-list.
4. **Search indicators:** on **Sources & methods**, type in the **Search** box (for example `wait-list`, `per million` or `CIHI`). Matching works on name, code, definition, population, unit and dataset, and the counter shows how many entries match.
5. **Reset filters:** returns to 2010–2025, Canada (national), and clears the search.
6. **Export CSV:** downloads the data behind the current page and filters, for example `kidney_dashboard_CA_2018-2020_overview.csv`. The first line records the filters and data run; each row carries its source URL and evidence.

![Indicator search](test_evidence/ug_sources_search.png)

*Figure 2. Searching the indicator definitions for "wait-list" (18 of 68 entries).*

**Searching the database (analysts):**

```sql
SELECT reporting_year, geography_name, value, unit
FROM vw_observation_report
WHERE indicator_name LIKE '%wait-list%' AND geography_code = 'CA-ON'
ORDER BY reporting_year;
```

### 3.3 Viewing logs

| Log | Where | What it tells you |
|---|---|---|
| Data-quality log | Dashboard → Sources & methods (bottom) | Number of issues by check and severity for the latest run, and how many records were quarantined |
| Data run id | Dashboard footer and Sources page | Which pipeline run produced the figures (for example `20261129T123002Z`) |
| Issue detail | `data/processed/dq_issues.csv`; table `dq_issue`; view `vw_data_quality_summary` | One row per issue: record, field, check, severity |
| Quarantined records | `data/quarantine/quarantine_latest.csv` | Records rejected by the quality gate and why |
| Run history | table `etl_run` (`SELECT * FROM etl_run;`) | Start and end time, status (`committed` / `rolled_back`), rows staged, approved and quarantined |
| Validation | `docs/validation_report.md`; `docs/test_evidence/mysql_run.txt` | Independent recalculation (96 checks) and the MySQL-vs-SQLite comparison |
| Pipeline log | `logs/pipeline_<run_id>.log` (local) or GitHub → **Actions** → latest run | Every step of the run, including downloads and warnings |

![Data-quality log](test_evidence/ug_dq_log.png)

*Figure 3. Data-quality log on the Sources & methods page.*

## 4. Troubleshooting and Support

### 4.1 Common errors

| Code / message | Where | Meaning | What to do |
|---|---|---|---|
| HTTP 404 – page not found | Browser | Wrong address | Use the full link ending in `/dashboard/` |
| "Not reported" on a tile | Dashboard | CIHI does not publish that indicator for the chosen province or years | Not an error. Choose Canada (national) or widen the years. |
| "YoY n/a: previous year from a different source release" | Dashboard tile | The two years come from different CIHI releases, so a change would not be comparable | Not an error; see Known limitations |
| No file after Export CSV | Browser | The browser blocked the download | Allow downloads for the site and click **Export CSV** again |
| Exit code 1 · log line "Validation: {… 'failed': n}" with n > 0 | Pipeline | A recalculated figure did not match the database or dashboard | Open `docs/validation_report.md`, fix the source file or code, and re-run |
| `ReconciliationError` · "row count … != approved" | Pipeline | Post-load check failed; the transaction was rolled back (`etl_run.status = rolled_back`) | Read the log in `logs/`; no data was changed |
| Warning "Could not download … The verified sheet extracts … will be used" | Pipeline | A source website was unreachable | The run continues with the verified saved copy. Re-run later for fresh data. |
| `ModuleNotFoundError: No module named 'pandas'` | Pipeline | Packages not installed | `python -m pip install -r requirements.txt` |
| MySQL 1045 "Access denied" | Pipeline / Workbench | Wrong user name or password | Check `.env` or ask for the `kidney_reader` account |
| MySQL 2003 "Can't connect to MySQL server" | Pipeline / Workbench | Server not running or wrong host or port | Start MySQL; check `MYSQL_HOST` and `MYSQL_PORT` |
| MySQL 1049 "Unknown database" | Workbench | Schema not created yet | Run `python run_pipeline.py --db mysql`, which runs `sql/schema.sql` |
| `sqlite3.IntegrityError` (FOREIGN KEY / CHECK) | Pipeline tests | A record breaks a key or rule, e.g. a missing value saved as 0 | Expected in the tests; in a real run the record is quarantined |

### 4.2 Contact information

| Topic | Contact |
|---|---|
| Dashboard and repository | Haowei Zhang – Dashboard Developer |
| Data, pipeline and database | Puhua Yang – Data Engineer |
| Scope, indicators and project questions | Claudine Reid – Data Analyst & Project Manager |
| Bug reports and questions | GitHub → **Issues** → **New issue**: https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis/issues |
| Course matters | Through the BSMM 8730 Brightspace course page |

For medical questions about kidney transplantation, contact a health care provider or the provincial transplant program. This dashboard is not a source of medical advice.
