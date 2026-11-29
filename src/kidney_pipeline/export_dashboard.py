"""
export_dashboard.py - publishes the reporting views to the web dashboard.

Requirements addressed
    FR-06  The dashboard reads ONLY the database reporting views (vw_*), never raw files.
    FR-07..FR-13  Supplies everything the dashboard pages need: trends, filters (years and
           geographies), donor/transplant indicators, gated Canada-U.S. comparisons,
           sources/definitions/limitations, and the rows used for CSV export.
    NFR-07 Each exported observation keeps dataset_id, source URL, retrieval date and
           evidence, so any number on screen can be traced to its source.
    NFR-05 Only public aggregate values are exported - no person-level data exist in the DB.

Inputs
    dashboard/template.html                page markup/CSS/JS with the empty data slot
                                           /*__DATA_START__*/null/*__DATA_END__*/

Outputs
    dashboard/data/dashboard_data.json     the data contract (also read by validate.py)
    dashboard/index.html                   stand-alone page (full HTML document, data inlined):
                                           double-click to open locally, or serve with GitHub Pages
    dashboard/dashboard_artifact.html      same page without the document skeleton, used for
                                           the hosted claude.ai Artifact (the host adds it)
"""

from __future__ import annotations

import json
import logging
import re
import sqlite3
from datetime import datetime, timezone

from . import config
from .standardize import GEOGRAPHIES

log = logging.getLogger(__name__)

DATA_JSON = config.DASHBOARD_DIR / "data" / "dashboard_data.json"
TEMPLATE_HTML = config.DASHBOARD_DIR / "template.html"
INDEX_HTML = config.DASHBOARD_DIR / "index.html"
ARTIFACT_HTML = config.DASHBOARD_DIR / "dashboard_artifact.html"
SKELETON_HEAD = ('<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n'
                 '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">\n'
                 '</head>\n<body>\n')
SKELETON_TAIL = "\n</body>\n</html>\n"
MARK_RE = re.compile(r"/\*__DATA_START__\*/.*?/\*__DATA_END__\*/", re.DOTALL)


def _rows(conn, sql: str) -> list[dict]:
    cur = conn.cursor()
    cur.execute(sql)
    cols = [c[0] for c in cur.description]
    out = []
    for row in cur.fetchall():
        d = dict(zip(cols, row))
        for k, v in d.items():               # Decimal (MySQL) -> float for JSON
            if v is not None and type(v).__name__ == "Decimal":
                d[k] = float(v)
            elif hasattr(v, "isoformat"):
                d[k] = v.isoformat()
        out.append(d)
    return out


def build_payload(conn) -> dict:
    """Query every reporting view and assemble the dashboard data contract."""
    obs = _rows(conn, """SELECT country_code, geography_code, geography_name, reporting_year,
                         period_label, period_type, indicator_code, indicator_name, unit, domain,
                         is_derived, population_group, value, value_status, evidence, notes,
                         dataset_id, source_organization, source_title, source_url, retrieval_date
                         FROM vw_observation_report
                         ORDER BY country_code, indicator_code, population_group, reporting_year""")
    yoy = _rows(conn, """SELECT geography_code, indicator_code, population_group, reporting_year,
                         value, prev_value, prev_year, yoy_pct_change, yoy_status FROM vw_yoy_change""")
    comparison = _rows(conn, "SELECT * FROM vw_canada_us_comparison ORDER BY rule_code")
    sources = _rows(conn, """SELECT * FROM vw_sources_definitions
                             ORDER BY indicator_code, dataset_id""")
    policy = _rows(conn, "SELECT * FROM vw_policy_context ORDER BY geography_code, topic")
    dq = _rows(conn, "SELECT * FROM vw_data_quality_summary ORDER BY severity, check_name")
    runs = _rows(conn, "SELECT * FROM etl_run ORDER BY started_at DESC")
    datasets = _rows(conn, """SELECT dataset_id, organization, title, url, source_type,
                              access_method, reporting_period, retrieval_date, coverage_note, terms
                              FROM source_dataset ORDER BY dataset_id""")
    years = sorted({o["reporting_year"] for o in obs})
    return {
        "meta": {
            "project": "Why Are Patients Waiting So Long to Get New Kidneys in Canada?",
            "course": "BSMM 8730 - Group 6",
            "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
            "run": runs[0] if runs else None,
            "years": years,
            "default_year_range": [min(years), max(years)] if years else None,
            "geographies": [{"code": g[0], "name": g[1], "level": g[2], "country": g[3]}
                            for g in GEOGRAPHIES],
        },
        "observations": obs,
        "yoy": yoy,
        "comparison": comparison,
        "sources": sources,
        "datasets": datasets,
        "policy": policy,
        "data_quality": dq,
        "indicators": config.INDICATORS,
    }


def export(conn=None) -> dict:
    """Write dashboard_data.json and inline it into dashboard/index.html."""
    own = conn is None
    if own:
        conn = sqlite3.connect(config.SQLITE_PATH)
    try:
        payload = build_payload(conn)
    finally:
        if own:
            conn.close()
    DATA_JSON.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    DATA_JSON.write_text(json.dumps(payload, ensure_ascii=False, indent=1), encoding="utf-8")
    template = TEMPLATE_HTML.read_text(encoding="utf-8")
    safe = text.replace("</", "<\\/")          # never break out of the <script> block
    page, n = MARK_RE.subn(lambda _: f"/*__DATA_START__*/{safe}/*__DATA_END__*/", template)
    if n != 1:
        raise RuntimeError("data markers not found exactly once in dashboard/template.html")
    ARTIFACT_HTML.write_text(page, encoding="utf-8")
    INDEX_HTML.write_text(SKELETON_HEAD + page + SKELETON_TAIL, encoding="utf-8")
    log.info("Dashboard data exported: %d observations, %d comparison rules",
             len(payload["observations"]), len(payload["comparison"]))
    return payload
