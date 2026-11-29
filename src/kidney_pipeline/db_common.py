"""
db_common.py - database-agnostic loading logic shared by the MySQL and SQLite loaders.

Requirements addressed
    FR-05  Store validated, structured data in the relational database.
    NFR-06 Primary keys, foreign keys and the observation-grain UNIQUE constraint are
           enforced by the schema; the loader resolves every foreign key through the
           dimension tables (no hard-coded ids).
    NFR-01 Only records that passed quality.run_checks are passed to this module.
    D.4.2 s.7.1 / 8.2  "Parameterized database operations ... transactional loads":
           every INSERT uses bound parameters; the whole load runs in ONE transaction and is
           COMMITTED only if the post-load reconciliation passes, otherwise ROLLED BACK.

The caller supplies a DB-API 2.0 connection and its parameter placeholder
('?' for sqlite3, '%s' for PyMySQL / mysql-connector).
"""

from __future__ import annotations

import logging
import re
from datetime import datetime, timezone

from . import config, provenance
from .standardize import GEOGRAPHIES, period_for

log = logging.getLogger(__name__)


class ReconciliationError(RuntimeError):
    """Raised when post-load row counts or spot values do not match the approved data."""


def split_sql(script: str) -> list[str]:
    """Remove '--' comment lines and split a SQL script into individual statements."""
    lines = [ln for ln in script.splitlines() if not ln.strip().startswith("--")]
    body = "\n".join(lines)
    return [s.strip().rstrip(";").strip() for s in re.split(r";\s*\n", body) if s.strip()]


def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")


def load_all(conn, ph: str, approved: list[dict], policy_items: list[dict],
             report, n_staged: int, n_quarantined: int) -> dict:
    """
    Load dimensions, observations, policy context, comparison rules and the DQ log in a
    single transaction. Returns a summary dict. Raises ReconciliationError on mismatch
    (after rolling back).
    """
    cur = conn.cursor()
    q = lambda sql: sql.replace("?", ph)  # write SQL once with '?' placeholders
    started = _now()

    try:
        # ---- source_dataset (FR-02) ---------------------------------------------------
        # Every registered source is recorded, including optional sources that were not
        # available in this run - so the gap is visible in the Sources page (D.4.1 s.6).
        status = {}
        for e in provenance.entries():
            status.setdefault(e["dataset_id"], set()).add(e["status"])
        for ds_id in sorted(config.SOURCES):
            m = provenance.dataset_meta(ds_id)
            if status.get(ds_id) == {"missing"} or ds_id not in status:
                m["coverage_note"] = ("NOT LOADED IN THIS RUN (optional source; add the file to "
                                      "data/raw and re-run). " + (m.get("coverage_note") or ""))
                m["retrieval_date"] = None
            cur.execute(q("""INSERT INTO source_dataset
                (dataset_id, organization, title, url, source_type, access_method,
                 reporting_period, retrieval_date, coverage_note, terms, file_sha256)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)"""),
                (ds_id, m["organization"], m["title"], m["url"], m["source_type"],
                 m.get("access_method"), m.get("reporting_period"), m.get("retrieval_date") or None,
                 m.get("coverage_note"), m.get("terms"), m.get("file_sha256")))

        # ---- geography (parents first so the self-FK resolves) --------------------------
        geo_id: dict[str, int] = {}
        for code, name, level, country, parent in sorted(GEOGRAPHIES, key=lambda g: g[4] is not None):
            cur.execute(q("""INSERT INTO geography
                (geography_code, geography_name, geography_level, country_code, parent_geography_id)
                VALUES (?,?,?,?,?)"""), (code, name, level, country, geo_id.get(parent)))
            cur.execute(q("SELECT geography_id FROM geography WHERE geography_code = ?"), (code,))
            geo_id[code] = cur.fetchone()[0]

        # ---- reporting_period ------------------------------------------------------------
        per_id: dict[str, int] = {}
        for label, ptype, year in sorted({(r["period_label"], r["period_type"], r["reporting_year"])
                                          for r in approved}):
            _, start, end = period_for(year, ptype)
            cur.execute(q("""INSERT INTO reporting_period
                (period_label, period_type, reporting_year, start_date, end_date)
                VALUES (?,?,?,?,?)"""), (label, ptype, year, start, end))
            cur.execute(q("SELECT period_id FROM reporting_period WHERE period_label = ?"), (label,))
            per_id[label] = cur.fetchone()[0]

        # ---- indicator (all dictionary entries, so definitions are queryable - FR-11) ---
        ind_id: dict[str, int] = {}
        for code, ind in config.INDICATORS.items():
            cur.execute(q("""INSERT INTO indicator
                (indicator_code, country_code, name, definition, population, unit,
                 aggregation_rule, domain, is_derived) VALUES (?,?,?,?,?,?,?,?,?)"""),
                (code, ind["country_code"], ind["name"], ind["definition"], ind["population"],
                 ind["unit"], ind["aggregation_rule"], ind["domain"], int(ind.get("derived", False))))
            cur.execute(q("SELECT indicator_id FROM indicator WHERE indicator_code = ?"), (code,))
            ind_id[code] = cur.fetchone()[0]

        # ---- category (only groups that occur in the data) -------------------------------
        cat_id: dict[str, int] = {}
        for label in sorted({r["population_group"] for r in approved}):
            cur.execute(q("INSERT INTO category (category_dimension, category_label) VALUES (?,?)"),
                        ("age_group", label))
            cur.execute(q("""SELECT category_id FROM category
                             WHERE category_dimension = ? AND category_label = ?"""),
                        ("age_group", label))
            cat_id[label] = cur.fetchone()[0]

        # ---- observation -----------------------------------------------------------------
        obs_rows = [(r["dataset_id"], geo_id[r["geography_code"]], per_id[r["period_label"]],
                     ind_id[r["indicator_code"]], cat_id[r["population_group"]],
                     r["value"], r["value_status"], int(r.get("is_reporting_source", 1)),
                     r.get("evidence"), r.get("notes")) for r in approved]
        cur.executemany(q("""INSERT INTO observation
            (dataset_id, geography_id, period_id, indicator_id, category_id, value,
             value_status, is_reporting_source, evidence, notes)
            VALUES (?,?,?,?,?,?,?,?,?,?)"""), obs_rows)

        # ---- policy_context (FR-14) --------------------------------------------------------
        for it in policy_items:
            cur.execute(q("""INSERT INTO policy_context
                (dataset_id, geography_id, topic, summary, effective_date, review_date,
                 source_title, source_url, evidence) VALUES (?,?,?,?,?,?,?,?,?)"""),
                ("provincial_policy_pages", geo_id["CA-" + it["province_code"]], it["topic"],
                 it["summary"], it.get("effective_date"), it["review_date"],
                 it["source_title"], it["source_url"], it.get("evidence")))

        # ---- comparison_rule (FR-10) -------------------------------------------------------
        rules = config.COMPARISON_RULES
        for r in rules["rules"]:
            cur.execute(q("""INSERT INTO comparison_rule
                (rule_code, label, ca_indicator_id, us_indicator_id, decision,
                 check_definition, check_unit, check_period, rationale, review_date)
                VALUES (?,?,?,?,?,?,?,?,?,?)"""),
                (r["rule_code"], r["label"], ind_id.get(r["ca_indicator"]),
                 ind_id.get(r["us_indicator"]), r["decision"],
                 r["checks"]["definition_population"], r["checks"]["unit_denominator"],
                 r["checks"]["period_coverage"], r["rationale"], rules["review_date"]))

        # ---- etl_run + dq_issue (AC-02) ----------------------------------------------------
        cur.execute(q("""INSERT INTO etl_run (run_id, started_at, status, rows_staged,
                         rows_approved, rows_quarantined) VALUES (?,?,?,?,?,?)"""),
                    (config.RUN_ID, started, "running", n_staged, len(approved), n_quarantined))
        cur.executemany(q("""INSERT INTO dq_issue (run_id, dataset_id, check_name, severity,
                             record_key, field_name, detail, quarantined)
                             VALUES (?,?,?,?,?,?,?,?)"""),
                        [(i["run_id"], i["dataset_id"], i["check_name"], i["severity"],
                          i["record_key"], i["field_name"], i["detail"], i["quarantined"])
                         for i in report.issues])

        # ---- post-load reconciliation (D.4.2 7.1: COMMIT only when it succeeds) -----------
        cur.execute("SELECT COUNT(*) FROM observation")
        n_db = cur.fetchone()[0]
        if n_db != len(approved):
            raise ReconciliationError(f"row count {n_db} != approved {len(approved)}")
        # spot-check: every approved non-null value must be retrievable unchanged
        mismatches = 0
        for r in approved:
            if r["value"] is None:
                continue
            cur.execute(q("""SELECT o.value FROM observation o
                JOIN indicator i ON i.indicator_id = o.indicator_id
                JOIN geography g ON g.geography_id = o.geography_id
                JOIN reporting_period p ON p.period_id = o.period_id
                JOIN category c ON c.category_id = o.category_id
                WHERE i.indicator_code=? AND g.geography_code=? AND p.period_label=?
                  AND c.category_label=? AND o.dataset_id=?"""),
                (r["indicator_code"], r["geography_code"], r["period_label"],
                 r["population_group"], r["dataset_id"]))
            row = cur.fetchone()
            if row is None or abs(float(row[0]) - r["value"]) > 1e-6:
                mismatches += 1
        if mismatches:
            raise ReconciliationError(f"{mismatches} value(s) differ after load")

        cur.execute(q("UPDATE etl_run SET status = ?, finished_at = ? WHERE run_id = ?"),
                    ("committed", _now(), config.RUN_ID))
        conn.commit()
        log.info("Load committed: %d observations, %d policy notes, %d rules",
                 n_db, len(policy_items), len(rules["rules"]))
        return {"observations": n_db, "policy_items": len(policy_items),
                "comparison_rules": len(rules["rules"]), "status": "committed"}

    except Exception:
        conn.rollback()
        log.exception("Load failed - transaction rolled back")
        try:  # record the failed run outside the rolled-back transaction
            cur.execute(q("""INSERT INTO etl_run (run_id, started_at, finished_at, status,
                             rows_staged, rows_approved, rows_quarantined)
                             VALUES (?,?,?,?,?,?,?)"""),
                        (config.RUN_ID, started, _now(), "rolled_back",
                         n_staged, len(approved), n_quarantined))
            conn.commit()
        except Exception:
            pass
        raise


def integrity_checks(conn) -> dict:
    """
    Diagnostic referential-integrity queries (D.4.2 s.7.2; AC-04). With FKs enforced these
    should all return 0 - they are kept as an independent check, not a substitute.
    """
    checks = {
        "orphan_geography": """SELECT COUNT(*) FROM observation o LEFT JOIN geography g
                               ON o.geography_id = g.geography_id WHERE g.geography_id IS NULL""",
        "orphan_period": """SELECT COUNT(*) FROM observation o LEFT JOIN reporting_period p
                            ON o.period_id = p.period_id WHERE p.period_id IS NULL""",
        "orphan_indicator": """SELECT COUNT(*) FROM observation o LEFT JOIN indicator i
                               ON o.indicator_id = i.indicator_id WHERE i.indicator_id IS NULL""",
        "orphan_dataset": """SELECT COUNT(*) FROM observation o LEFT JOIN source_dataset s
                             ON o.dataset_id = s.dataset_id WHERE s.dataset_id IS NULL""",
        "duplicate_grain": """SELECT COUNT(*) FROM (SELECT indicator_id, geography_id, period_id,
                              category_id, dataset_id, COUNT(*) c FROM observation
                              GROUP BY indicator_id, geography_id, period_id, category_id, dataset_id
                              HAVING COUNT(*) > 1) d""",
        "null_value_reported": """SELECT COUNT(*) FROM observation
                                  WHERE value_status IN ('reported','derived') AND value IS NULL""",
        "negative_values": "SELECT COUNT(*) FROM observation WHERE value < 0",
    }
    cur = conn.cursor()
    out = {}
    for name, sql in checks.items():
        cur.execute(sql)
        out[name] = cur.fetchone()[0]
    return out
