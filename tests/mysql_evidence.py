"""
mysql_evidence.py - AC-04 evidence for the MySQL 8 load (FR-05, NFR-06).

Run AFTER `python run_pipeline.py --db both` (GitHub Actions does this against a MySQL 8.0
service container on every push). It connects with the same MYSQL_* settings as the loader and:

  1. records the server version and the latest etl_run row (status must be 'committed');
  2. counts the rows of all 10 tables and 7 views in MySQL and compares each one with the
     SQLite copy built in the same run (data/processed/kidney.db) - they must be equal;
  3. compares every indicator's value total between MySQL and SQLite (tolerance 0.0001,
     because observation.value is DECIMAL(18,4));
  4. runs every diagnostic query in sql/validation_queries.sql; the orphan, duplicate,
     double-counting, reconciliation and gated-comparison queries must return 0 rows.

The report is written to docs/test_evidence/mysql_run.txt. Exit code 1 if any check fails.
"""

from __future__ import annotations

import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from kidney_pipeline import config                      # noqa: E402
from kidney_pipeline.db_common import integrity_checks, split_sql   # noqa: E402
from kidney_pipeline.load_mysql import _connect          # noqa: E402

TABLES = ["source_dataset", "geography", "reporting_period", "indicator", "category", "observation",
          "policy_context", "comparison_rule", "etl_run", "dq_issue"]
VIEWS = ["vw_observation_report", "vw_yoy_change", "vw_kpi_latest", "vw_canada_us_comparison",
         "vw_sources_definitions", "vw_policy_context", "vw_data_quality_summary"]
# Statement numbers (1-based, in file order) in validation_queries.sql that must return 0 rows.
MUST_BE_EMPTY = {1: "orphan geography", 2: "orphan indicator", 3: "orphan period",
                 4: "orphan dataset", 5: "duplicate grain", 6: "double-counted reporting source",
                 7: "ESKD total != components", 9: "incompatible comparison exposes values"}

# etl_run and dq_issue keep a history in SQLite only if the file is reused; both engines are
# rebuilt from scratch on each run, so all counts are expected to match.


def main() -> int:
    lines, failed = [], 0

    def out(s=""):
        lines.append(s)
        print(s)

    def check(ok: bool, label: str, detail: str = ""):
        nonlocal failed
        failed += 0 if ok else 1
        out(f"[{'PASS' if ok else 'FAIL'}] {label}{(' - ' + detail) if detail else ''}")

    my = _connect(config.MYSQL["database"])
    lite = sqlite3.connect(config.SQLITE_PATH)
    mc, lc = my.cursor(), lite.cursor()

    mc.execute("SELECT VERSION()")
    version = mc.fetchone()[0]
    out("MySQL load evidence (AC-04, FR-05, NFR-06)")
    out(f"Generated {datetime.now(timezone.utc):%Y-%m-%d %H:%M} UTC by tests/mysql_evidence.py")
    out(f"Server: MySQL {version}  database: {config.MYSQL['database']}  host: {config.MYSQL['host']}")
    out()

    mc.execute("SELECT run_id, status, rows_staged, rows_approved, rows_quarantined, started_at, "
               "finished_at FROM etl_run ORDER BY started_at DESC LIMIT 1")
    run = mc.fetchone()
    out(f"Latest etl_run: {run}")
    check(run is not None and run[1] == "committed", "etl_run status is 'committed'")
    out()

    out("Row counts: MySQL vs SQLite (same run)")
    for name in TABLES + VIEWS:
        mc.execute(f"SELECT COUNT(*) FROM {name}")
        lc.execute(f"SELECT COUNT(*) FROM {name}")
        a, b = mc.fetchone()[0], lc.fetchone()[0]
        check(a == b, f"{name:26s} MySQL {a:>5}  SQLite {b:>5}")
    out()

    out("Value totals per indicator: MySQL vs SQLite")
    q = ("SELECT i.indicator_code, COUNT(o.value), SUM(o.value) FROM observation o "
         "JOIN indicator i ON i.indicator_id = o.indicator_id GROUP BY i.indicator_code")
    mc.execute(q)
    lc.execute(q)
    m_tot = {r[0]: (r[1], float(r[2] or 0)) for r in mc.fetchall()}
    l_tot = {r[0]: (r[1], float(r[2] or 0)) for r in lc.fetchall()}
    diffs = [k for k in set(m_tot) | set(l_tot)
             if k not in m_tot or k not in l_tot or m_tot[k][0] != l_tot[k][0]
             or abs(m_tot[k][1] - l_tot[k][1]) > 1e-4 * max(1, m_tot[k][0])]
    check(not diffs, f"{len(m_tot)} indicators compared", f"differences: {diffs}" if diffs else "all equal")
    out()

    out("Integrity checks (db_common.integrity_checks)")
    for k, v in integrity_checks(my).items():
        check(v == 0, f"{k:22s} = {v}")
    out()

    out("sql/validation_queries.sql")
    stmts = split_sql((config.SQL_DIR / "validation_queries.sql").read_text(encoding="utf-8"))
    for n, stmt in enumerate(stmts, 1):
        mc.execute(stmt)
        rows = mc.fetchall()
        if n in MUST_BE_EMPTY:
            check(len(rows) == 0, f"Q{n:<2} {MUST_BE_EMPTY[n]:34s} rows = {len(rows)}")
        else:
            out(f"[INFO] Q{n:<2} {' '.join(stmt.split())[:60]}... rows = {len(rows)}")
    out()

    out(f"Result: {'ALL CHECKS PASSED' if failed == 0 else f'{failed} CHECK(S) FAILED'}")
    (ROOT / "docs" / "test_evidence").mkdir(parents=True, exist_ok=True)
    (ROOT / "docs" / "test_evidence" / "mysql_run.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    my.close()
    lite.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
