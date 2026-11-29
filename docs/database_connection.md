# Database connection guide (FR-05, NFR-06, NFR-09)

The project database is **`kidney_prod_db`** on MySQL 8.0. A SQLite copy with the same tables, keys and
views is built on every run at `data/processed/kidney.db`, so the workflow can be reproduced without a
database server.

**Verified on MySQL 8.0.46.** Every push to `main` makes the GitHub Actions workflow start a throw-away MySQL 8.0
server, run `python run_pipeline.py --db both` and then `python tests/mysql_evidence.py`. That script compares
every MySQL table and view with the SQLite copy and runs `sql/validation_queries.sql`. The latest result is in
[`docs/test_evidence/mysql_run.txt`](test_evidence/mysql_run.txt) (all checks passed: 675 observations, 10 tables
and 7 views identical). To see the run, open the repository's **Actions** tab.

## Option A – MySQL 8 (primary)

### 1. Create accounts (once, as an administrator)

```sql
CREATE USER 'kidney_writer'@'localhost' IDENTIFIED BY '<strong-password>';
GRANT ALL PRIVILEGES ON kidney_prod_db.* TO 'kidney_writer'@'localhost';
CREATE USER 'kidney_reader'@'%' IDENTIFIED BY '<another-password>';   -- dashboard / Power BI
GRANT SELECT ON kidney_prod_db.* TO 'kidney_reader'@'%';
FLUSH PRIVILEGES;
```
Separate write and read accounts follow Design D.4.2 §8.3.

### 2. Store credentials outside the code

```bash
cp .env.example .env      # .env is git-ignored
# edit .env:
MYSQL_HOST=localhost
MYSQL_PORT=3306
MYSQL_USER=kidney_writer
MYSQL_PASSWORD=<strong-password>
MYSQL_DATABASE=kidney_prod_db
```
`src/kidney_pipeline/config.py` reads these variables (environment variables override `.env`).

### 3. Build and load

```bash
python -m pip install -r requirements.txt     # includes PyMySQL
python run_pipeline.py --db mysql
```
The loader runs `sql/schema.sql` (creates the database, tables and views), then loads every approved row
in **one transaction**. It reconciles row counts and every value after the insert, and commits only if
they match; otherwise it rolls back and records the run as `rolled_back` in `etl_run`.

To create the schema by hand instead: open `sql/schema.sql` in **MySQL Workbench** and run it
(*Query → Execute All*), or `mysql -u kidney_writer -p < sql/schema.sql`.

### 4. Check the load

```sql
USE kidney_prod_db;
SELECT * FROM etl_run ORDER BY started_at DESC LIMIT 1;    -- status should be 'committed'
SELECT COUNT(*) FROM observation;                          -- 675 in the current run (606 reporting rows)
SOURCE sql/validation_queries.sql;                         -- integrity queries return 0 rows
```

### 5. Connect from tools

| Tool | Settings |
|---|---|
| MySQL Workbench | Host `localhost`, port `3306`, user `kidney_reader`, default schema `kidney_prod_db` |
| Python | `pymysql.connect(host=..., user=..., password=..., database="kidney_prod_db")` – see `load_mysql.py` |
| Power BI Desktop | *Get Data → MySQL database* · Server `localhost:3306` · Database `kidney_prod_db` · Database credentials `kidney_reader`. Import the `vw_*` views only (requires the MySQL Connector/NET driver). |
| Excel | *Data → Get Data → From Database → From MySQL Database* (same settings) |

## Option B – SQLite fallback (no installation)

```bash
python run_pipeline.py          # builds data/processed/kidney.db
```
Open it with Python:
```python
import sqlite3
con = sqlite3.connect("data/processed/kidney.db")
con.execute("PRAGMA foreign_keys = ON")
for row in con.execute("SELECT * FROM vw_kpi_latest WHERE geography_code = 'CA'"):
    print(row)
```
or with a GUI such as DB Browser for SQLite (free). The schema is `sql/schema_sqlite.sql`.

## Tables and views

| Object | Purpose |
|---|---|
| `source_dataset` | provenance per source (URL, period, retrieval date, SHA-256) |
| `geography`, `reporting_period`, `indicator`, `category` | dimensions |
| `observation` | one value per indicator × geography × period × group × dataset (UNIQUE) |
| `policy_context` | reviewed provincial policy notes |
| `comparison_rule` | Canada–U.S. compatibility decisions |
| `etl_run`, `dq_issue` | run log and data-quality issue log |
| `vw_observation_report` | flat filterable view used by every dashboard page |
| `vw_yoy_change` | year-over-year change where the design rule allows it |
| `vw_kpi_latest` | latest value per indicator (tiles) |
| `vw_canada_us_comparison` | gated comparison; incompatible rules expose no values |
| `vw_sources_definitions` | sources and definitions page |
| `vw_policy_context` | policy notes with geography names |
| `vw_data_quality_summary` | issue counts by run / check / severity |

Field definitions: [`data_dictionary.md`](data_dictionary.md).

## Troubleshooting

| Message | Fix |
|---|---|
| `ModuleNotFoundError: pymysql` | `pip install PyMySQL` (or `mysql-connector-python`) |
| `Access denied for user` | check `.env`; the writer account needs CREATE/DROP on `kidney_prod_db` |
| `Unknown collation utf8mb4_0900_ai_ci` | you are on MySQL 5.7/MariaDB – use MySQL 8.0, or change the collation to `utf8mb4_unicode_ci` |
| Load rolled back | read `logs/pipeline_<run>.log`; nothing was committed, so simply fix and re-run |
