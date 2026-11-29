#!/usr/bin/env python3
"""
run_pipeline.py - one command runs the whole workflow end to end.

    python run_pipeline.py                 # acquire -> clean -> QC -> SQLite -> dashboard -> validate
    python run_pipeline.py --db mysql      # same, but load into MySQL 8 (FR-05 primary path)
    python run_pipeline.py --db both       # load MySQL and the SQLite fallback
    python run_pipeline.py --offline       # skip all network calls (use files in data/raw)
    python run_pipeline.py --validate-only # re-run the AC-05 reconciliation only

Stages (Design D.4.2 s.7.1 batch ingestion and quality gate)
    1. Acquire        CIHI Excel/CSV/HTML (FR-01), OPTN/SRTR JSON/CSV (FR-01),
                      provincial policy pages via Requests/BeautifulSoup (FR-01, FR-14)
    2. Provenance     source manifest with URL, period, retrieval date, SHA-256 (FR-02)
    3. Standardize    field names, geography codes, periods, units (FR-04)
    4. Quality gate   missing / duplicate / format / range / FK checks, quarantine (FR-03, NFR-01)
    5. Analytics      per-million rates for the Canada-U.S. comparison (FR-06, FR-10)
    6. Load           one transaction, reconcile, COMMIT or ROLLBACK (FR-05, NFR-06)
    7. Export         reporting views -> web dashboard data (FR-07..FR-13)
    8. Validate       independent recalculation vs DB vs dashboard (NFR-02, AC-05)

Exit code is non-zero if the load rolls back or any validation check fails, so the
command can be used in CI.
"""

from __future__ import annotations

import argparse
import logging
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "src"))

from kidney_pipeline import (acquire_cihi, acquire_optn_srtr, analytics, config,  # noqa: E402
                             export_dashboard, provenance, quality, scrape_policy,
                             standardize, validate)


def setup_logging() -> None:
    fmt = "%(asctime)s %(levelname)-7s %(name)s: %(message)s"
    logging.basicConfig(level=logging.INFO, format=fmt, handlers=[
        logging.StreamHandler(sys.stdout),
        logging.FileHandler(config.LOG_DIR / f"pipeline_{config.RUN_ID}.log", encoding="utf-8"),
    ])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--db", choices=["sqlite", "mysql", "both"], default="sqlite")
    ap.add_argument("--offline", action="store_true", help="no network access")
    ap.add_argument("--validate-only", action="store_true")
    args = ap.parse_args()
    setup_logging()
    log = logging.getLogger("run_pipeline")
    t0 = time.time()

    if args.validate_only:
        summary = validate.run()
        return 0 if summary["failed"] == 0 else 1

    log.info("=== Run %s started (db=%s, offline=%s) ===", config.RUN_ID, args.db, args.offline)

    # 1-2. Acquire + provenance -----------------------------------------------------------
    staged, table_issues = acquire_cihi.acquire(offline=args.offline)
    staged += acquire_optn_srtr.acquire(offline=args.offline)
    policy_items = scrape_policy.acquire(offline=args.offline)
    log.info("Stage 1 acquire: %d staged numeric records, %d reviewed policy items",
             len(staged), len(policy_items))

    # 3. Standardize ----------------------------------------------------------------------
    records = standardize.standardize(staged)

    # 4. Quality gate -----------------------------------------------------------------------
    report = quality.QualityReport()
    for check, detail in table_issues:          # internal-total checks run while parsing CIHI tables
        sev = {"reconciliation": "critical", "reconciliation_ok": "info", "scope": "info"}[check]
        report.add("reconciliation" if check.startswith("reconciliation") else "scope", sev, None, detail)
    approved, quarantined = quality.run_checks(records, report)
    approved = quality.select_reporting_source(approved, report)

    # 5. Analytics (population denominators have their own quality check) -------------------
    population, pop_quarantine = analytics.load_population(report)
    quarantined += pop_quarantine
    derived = analytics.derive_rates(approved, population)
    d_ok, d_bad = quality.run_checks(derived, report)       # derived values pass the same gate
    approved += d_ok
    quarantined += d_bad
    quality.write_outputs(approved, quarantined, report)
    provenance.write_manifest()

    # 6. Load ---------------------------------------------------------------------------------
    n_staged = len(staged)
    if args.db in ("mysql", "both"):
        from kidney_pipeline import load_mysql
        log.info("MySQL load: %s", load_mysql.load(approved, policy_items, report,
                                                   n_staged, len(quarantined)))
    # SQLite is always built: it feeds the dashboard export and the validation script.
    from kidney_pipeline import load_sqlite
    sqlite_summary = load_sqlite.load(approved, policy_items, report, n_staged, len(quarantined))

    # 7. Export to dashboard ------------------------------------------------------------------
    export_dashboard.export()

    # 8. Validate -------------------------------------------------------------------------------
    vsum = validate.run()

    log.info("=== Run %s finished in %.1fs: staged=%d approved=%d quarantined=%d issues=%d "
             "integrity=%s validation=%s ===", config.RUN_ID, time.time() - t0, n_staged,
             len(approved), len(quarantined), len(report.issues),
             sqlite_summary["integrity"], vsum)
    return 0 if vsum["failed"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
