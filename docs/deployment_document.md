# D.4.4 Deployment Document

**Project:** Why Are Patients Waiting So Long to Get New Kidneys in Canada?
**Course:** BSMM 8730 – Data Acquisition and Management (Fall 2026) · **Group 6**
**Document version:** 1.0 · **Date:** November 29, 2026

## Section 1 – Pre-Deployment and Environment Setup

### 1.1 System overview

| Item | Value |
|---|---|
| Application name | Kidney Wait Monitor (data pipeline + web dashboard) |
| Version | v1.0.0 (Git tag `v1.0.0` on `main`, November 29, 2026) |
| Repository | https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis |
| Production dashboard | https://rayne-zhang.github.io/kidney-transplant-wait-time-analysis/dashboard/ |
| Production pipeline | GitHub Actions workflow `Pipeline and dashboard` (`.github/workflows/pipeline.yml`) |
| Production database | MySQL 8.0.46 (`kidney_prod_db`), started for each workflow run; SQLite copy `data/processed/kidney.db` committed after each run |
| Test / staging | A team member's workstation: `python run_pipeline.py --offline`, dashboard opened from `dashboard/index.html` |

The application has three parts:

1. **Python pipeline** (`run_pipeline.py`, `src/kidney_pipeline/`). It acquires CIHI, OPTN/SRTR, Statistics Canada, U.S. Census and provincial policy data, applies the quality gate, and loads MySQL and SQLite in one transaction. It then exports the dashboard data and runs the independent validation.
2. **Database.** The MySQL schema is in `sql/schema.sql`: 10 tables and 7 reporting views. `sql/schema_sqlite.sql` builds the same model in SQLite.
3. **Static web dashboard** (`dashboard/index.html`). It is served by GitHub Pages and needs no server-side code, login or installation.

### 1.2 Prerequisites

| Area | Production (GitHub) | Test / staging (team workstation) |
|---|---|---|
| Hardware | GitHub-hosted runner (standard Linux runner) | Any 64-bit PC; the pipeline used about 50 MB of RAM and finished in under 1 s offline |
| Operating system | Ubuntu 26.04.1 LTS (runner image `ubuntu-26.04`, version 20261122.9.1) | Windows 10/11, macOS 13+ or Linux |
| Runtime | Python 3.12 (`actions/setup-python@v5`); MySQL 8.0 service container (`mysql:8.0`, reported 8.0.46) | Python 3.10 or newer (tested on 3.12 and 3.13); MySQL 8.0 optional |
| Python packages | `requirements.txt`: pandas, openpyxl, requests, beautifulsoup4, PyMySQL, pytest | Same |
| Network | HTTPS to cihi.ca, srtr.org, statcan.gc.ca, census.gov and the provincial pages | Optional. `--offline` uses the verified copies in `data/raw/` |
| Storage | Raw data about 1.4 MB (5 CIHI workbooks plus extracts); database file about 0.3 MB | Same |
| SSL / TLS | GitHub Pages serves the dashboard over HTTPS with a certificate issued and renewed by GitHub. "Enforce HTTPS" is always on for `*.github.io` sites. All source downloads use HTTPS. | No certificate needed for local use. If MySQL is reached over a network, create the reader account with `REQUIRE SSL`. |
| Secrets | No secrets are stored in the repository. The CI MySQL password exists only inside the throw-away container. | Credentials go in `.env` (git-ignored); see `.env.example` |

### 1.3 Access and roles

| Person | Project role | Deployment responsibility | Access |
|---|---|---|---|
| Haowei Zhang | Dashboard Developer | Repository owner; configured GitHub Pages and the Actions workflow; dashboard release | GitHub admin; ClickUp member |
| Puhua Yang | Data Engineer | Pipeline, schema and MySQL load; reviews the MySQL evidence file | ClickUp member; public repository |
| Claudine Reid | Data Analyst & Project Manager | Release approval; checks the acceptance log and data sources | ClickUp member; public repository |
| Dr. Andreas Maniatis | Instructor / grader | Reviews the release | ClickUp member; public repository and dashboard |
| `github-actions[bot]` | Automation | Commits regenerated outputs after each successful run | `contents: write` on this repository only |

**Sign-off for release v1.0.0**

| Role | Name | Approval | Date |
|---|---|---|---|
| Developer (deployed) | Haowei Zhang | Signed: *Haowei Zhang* | November 29, 2026 |
| Data engineer (data and database checked) | Puhua Yang | | |
| Project manager (release approved) | Claudine Reid | | |

## Section 2 – Execution and Post-Deployment Log

### 2.1 Step-by-step actions

**A. Production (GitHub), as carried out on November 29, 2026 (times in UTC)**

1. 12:09: created the public repository `kidney-transplant-wait-time-analysis` and uploaded the project files (commit `aee6b80`).
2. 12:11–12:13: added the workflow `.github/workflows/pipeline.yml`, `.gitignore`, `.env.example` and `.nojekyll` (`.nojekyll` makes GitHub Pages serve files as they are).
3. About 12:15: Settings → Pages → Source **Deploy from a branch**, Branch **main**, Folder **/ (root)** → Save. The root `index.html` redirects to `dashboard/`.
4. Every push that changes code, configuration, SQL, raw data or the dashboard template runs the workflow:

```
pip install -r requirements.txt
python run_pipeline.py --db both      # downloads sources, loads MySQL 8 and SQLite, exports dashboard, validates
python tests/mysql_evidence.py        # MySQL vs SQLite comparison -> docs/test_evidence/mysql_run.txt
python -m pytest -q                   # 25 unit tests
git commit + git push                 # regenerated data/processed, dashboard, reports (github-actions[bot])
```

5. GitHub Pages then republishes the site automatically. The `pages build and deployment` run takes 20–40 s.
6. 12:27–12:30: added the MySQL 8.0 service container and the AC-04 evidence step. The first successful MySQL run was `20261129T123002Z`.

**B. Test / staging (team workstation)**

```
git clone https://github.com/Rayne-Zhang/kidney-transplant-wait-time-analysis.git
cd kidney-transplant-wait-time-analysis
python -m pip install -r requirements.txt
python run_pipeline.py --offline      # no network: uses verified copies in data/raw
python -m pytest -q
# open dashboard/index.html in a browser
```

**C. MySQL on a team host (optional, for Power BI or MySQL Workbench)**

```
CREATE USER 'kidney_writer'@'localhost' IDENTIFIED BY '<password>';
GRANT ALL PRIVILEGES ON kidney_prod_db.* TO 'kidney_writer'@'localhost';
CREATE USER 'kidney_reader'@'%' IDENTIFIED BY '<password>' REQUIRE SSL;
GRANT SELECT ON kidney_prod_db.* TO 'kidney_reader'@'%';
copy .env.example .env               # then set MYSQL_USER / MYSQL_PASSWORD
python run_pipeline.py --db mysql
```

**Configuration settings**

| Setting | Where | Value |
|---|---|---|
| `MYSQL_HOST`, `MYSQL_PORT`, `MYSQL_USER`, `MYSQL_PASSWORD`, `MYSQL_DATABASE` | `.env` (local) or workflow `env:` (CI) | default database `kidney_prod_db` |
| GitHub Pages source | Repository Settings → Pages | `main`, `/ (root)`, HTTPS enforced |
| Workflow permissions | `pipeline.yml` | `contents: write` |

### 2.2 Verification and health checks

| Check | How | Expected result | Result for v1.0.0 |
|---|---|---|---|
| Workflow status | Repository → **Actions** tab | Green tick on `Pipeline and dashboard` | Success (run 46262525036, 12:30 UTC) |
| Independent validation | `docs/validation_report.md` (written by `validate.py`) | 96 of 96 checks pass | 96/96 |
| MySQL load | `docs/test_evidence/mysql_run.txt` | etl_run `committed`; tables and views equal to SQLite | All checks passed: 675 observations, 10 tables and 7 views equal |
| Unit tests | `python -m pytest -q` | 25 passed | 25 passed |
| Dashboard up | Open the dashboard link logged out | HTTP 200; 5 pages render | 200; Overview, Provincial, Donors, Canada–U.S., Sources render |
| Dashboard data current | Footer shows `Data run <id>`; Sources page shows the data-quality log | Run id matches the latest workflow run | Matches |
| Browser acceptance | `node tests/browser_acceptance.js dashboard/index.html` | Filters, reset, export and load time pass | Pass (AC-06, AC-10–AC-12) |

**Error monitoring**

- `run_pipeline.py` exits with code 1 when validation fails or the database load is rolled back. A failed run turns the workflow red, and GitHub e-mails the repository owner.
- Each failed load writes an `etl_run` row with status `rolled_back`. Data problems are written to `dq_issue` and `data/processed/dq_issues.csv`; quarantined records go to `data/quarantine/`.
- Each run writes a full log to `logs/pipeline_<run_id>.log` (local runs) or to the Actions job log (GitHub).

### 2.3 Incident and rollback log

| Time (UTC) | Run / commit | What happened | Action taken | Status |
|---|---|---|---|---|
| 2026-11-28 (Sprint 5, before release) | local test run | Validation failed 9 year-over-year checks: SQLite integer division in `vw_yoy_change` | View corrected (`* 1.0`) and re-tested | Closed |
| 2026-11-29 12:11:39 | run 46260978563, commit `a7760a5` | Pipeline and tests passed, but the final `git push` was rejected because newer commits had reached `main` during the run | Commit `c071ee5` (12:15) adds `git pull --rebase` before the push; run 46261278526 succeeded | Closed |
| 2026-11-29 12:15:42 | commit `570d156` (first run with live CIHI workbooks) | Critical issue logged: "Table 1A differs from stored extract in 160 cells". pandas had turned CIHI's literal "n/a" cells into blanks; no data value differed. | Commit `c250b3a` (12:18) reads the workbooks with `keep_default_na=False`; run 46261589116 reports all 11 sheets identical | Closed |
| 2026-11-29 12:28:44 | run 46262465850, commit `39ffc06` | An editing error duplicated the workflow file, so GitHub rejected the workflow and the run failed at once | Rolled forward: commit `cd2efc1` (12:29) restored a single copy; run 46262525036 succeeded with MySQL 8.0.46 | Closed |
| 2026-11-29 12:15–12:28 | several `pages build and deployment` runs | Marked "cancelled" | Expected: GitHub cancels a Pages build when a newer commit arrives | No action |

**Quick-revert notes**

- **Bad code or configuration:** `git revert <commit>` and push, or use **Revert** on the commit page in GitHub. The workflow rebuilds the data and Pages republishes in about 1–2 minutes.
- **Return to the released version:** `git checkout v1.0.0 -- .`, then commit and push.
- **Failed database load:** nothing to undo. The loader runs in a single transaction and rolls back automatically (`etl_run.status = 'rolled_back'`); the previous committed data stays in place.
- **Wrong data published:** remove or fix the raw file in `data/raw/` and push. Every table is rebuilt from the raw files on each run.
- **Dashboard offline:** check Settings → Pages (source must be `main` / root). While Pages is down, `dashboard/index.html` from the repository works offline.
