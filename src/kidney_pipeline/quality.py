"""
quality.py - data-quality gate: checks, issue log and quarantine.

Requirements addressed
    FR-03  Identify missing values, duplicate records and inconsistent formats.
    NFR-01 Validate required fields, data types, duplicates and key relationships before
           data is approved for analysis.
    NFR-06 Prevent duplicates at the observation grain and invalid relationships.
    AC-02  Data-quality checks produce a record of missing values, duplicates and format
           issues  ->  data/processed/dq_issues.csv  +  dq_issue table.
    D.4.2 s.7.1 pseudocode "IF a critical check fails: write issue details to the
           validation log; quarantine affected records for review."

Severity policy
    critical -> record is quarantined (written to data/quarantine/, NOT loaded)
    warning  -> record is loaded, issue is logged (e.g. a missing/suppressed value kept as NULL)
    info     -> informational (e.g. exact duplicate removed, source-selection decision)
"""

from __future__ import annotations

import csv
import logging
from collections import defaultdict
from datetime import date

from . import config

log = logging.getLogger(__name__)

GRAIN = ("indicator_code", "geography_code", "period_label", "population_group", "dataset_id")
REQUIRED = ("dataset_id", "indicator_code", "geography_code", "reporting_year", "period_label")

# Source preference when two approved sources report the same indicator/geography/period/
# group (D.4.2 s.6.2: "reporting views must select the approved source to prevent double
# counting"). Lower number = preferred.
# Rationale: national time series come from the long, internally consistent series first
# (annual statistics 2014-2023, then the historical 1981-2024 tables, whose values match the
# annual series exactly); provincial values and 2025 come from the most recent release.
SOURCE_PRIORITY = {
    "cihi_annual_2014_2023": 1,
    "cihi_xlsx_historical_1981_2024": 2,
    "cihi_xlsx_dialysis_2015_2024": 3,
    "cihi_xlsx_summary_2025": 4,     # latest release: revised 2021-2024 provincial values
    "cihi_xlsx_summary_2024": 5,
    "cihi_summary_2025": 6,          # page key figures (same numbers as the 2025 tables)
    "optn_national_data_csv": 1,    # full OPTN series preferred over values quoted in the ADR
    "srtr_adr_2024": 2,
}


class QualityReport:
    """Collects issues during a run; written to CSV and to the dq_issue table."""

    def __init__(self) -> None:
        self.issues: list[dict] = []

    def add(self, check: str, severity: str, rec: dict | None, detail: str,
            field: str | None = None, quarantined: bool = False) -> None:
        key = "|".join(str(rec.get(k)) for k in GRAIN) if rec else None
        self.issues.append({
            "run_id": config.RUN_ID,
            "dataset_id": rec.get("dataset_id") if rec else None,
            "check_name": check,
            "severity": severity,
            "record_key": key,
            "field_name": field,
            "detail": detail,
            "quarantined": int(quarantined),
        })

    def counts(self) -> dict:
        c: dict = defaultdict(int)
        for i in self.issues:
            c[(i["check_name"], i["severity"])] += 1
        return dict(c)


def run_checks(records: list[dict], report: QualityReport) -> tuple[list[dict], list[dict]]:
    """
    Apply every check. Returns (approved, quarantined). Each quarantined record carries
    a `quarantine_reason` field.
    """
    approved: list[dict] = []
    quarantined: list[dict] = []
    max_year = date.today().year + 1

    # ---- record-level checks -------------------------------------------------------------
    for r in records:
        reasons: list[str] = []

        # 1. Required fields (NFR-01)
        for f in REQUIRED:
            if r.get(f) in (None, ""):
                reasons.append(f"required field '{f}' missing")
                report.add("required_field", "critical", r, f"'{f}' is empty", f, True)

        # 2. Format issues found during standardization (FR-03)
        for issue in r.get("std_issues", []):
            reasons.append(issue)
            report.add("format", "critical", r, issue, "value_raw", True)

        # 3. Key relationships against the dictionaries (NFR-01 'key relationships')
        if r.get("dataset_id") not in config.SOURCES:
            reasons.append("unknown dataset_id")
            report.add("foreign_key", "critical", r, "dataset_id not in config/sources.json",
                       "dataset_id", True)
        ind = config.INDICATORS.get(r.get("indicator_code"))
        if ind and r.get("country_code") and ind["country_code"] != r["country_code"]:
            reasons.append("indicator/geography country mismatch")
            report.add("foreign_key", "critical", r,
                       f"indicator {ind['indicator_code']} is {ind['country_code']}, "
                       f"geography is {r['country_code']}", "geography_code", True)

        # 4. Type / range (NFR-01, D.4.2 6.2 'counts must be non-negative')
        v = r.get("value")
        if v is not None:
            if v < 0:
                reasons.append("negative value")
                report.add("range", "critical", r, f"negative value {v}", "value", True)
            if ind and ind["unit"] == "percent" and v > 100:
                reasons.append("percent > 100")
                report.add("range", "critical", r, f"percent value {v} > 100", "value", True)
        y = r.get("reporting_year")
        if y is not None and not (1980 <= y <= max_year):
            reasons.append("year out of range")
            report.add("range", "critical", r, f"year {y} outside 1980-{max_year}",
                       "reporting_year", True)

        # 5. Missing / suppressed values: kept as NULL, never zero (D.4.1 s.6)
        if not reasons and r.get("value_status") in ("missing", "suppressed"):
            report.add("missing_value", "warning", r,
                       f"value is {r['value_status']} (raw '{r.get('raw_value')}'); stored as NULL",
                       "value", False)

        if reasons:
            q = dict(r)
            q["quarantine_reason"] = "; ".join(reasons)
            quarantined.append(q)
        else:
            approved.append(r)

    # ---- duplicate check at the observation grain (FR-03, NFR-06) ------------------------
    by_key: dict[tuple, list[dict]] = defaultdict(list)
    for r in approved:
        by_key[tuple(r[k] for k in GRAIN)].append(r)
    deduped: list[dict] = []
    for key, group in by_key.items():
        if len(group) == 1:
            deduped.append(group[0])
            continue
        values = {g["value"] for g in group}
        if len(values) == 1:
            # exact duplicate - keep one copy, log it
            deduped.append(group[0])
            report.add("duplicate", "info", group[0],
                       f"{len(group) - 1} exact duplicate(s) removed", None, False)
        else:
            # conflicting duplicates - quarantine all for review (cannot choose silently)
            for g in group:
                q = dict(g)
                q["quarantine_reason"] = f"conflicting duplicate values {sorted(values)}"
                quarantined.append(q)
                report.add("duplicate", "critical", g,
                           f"conflicting values at same grain: {sorted(values)}", "value", True)
    approved = deduped

    # ---- reconciliation: component totals (D.4.2 7.1 'reconcile selected source values')
    approved, quarantined = _reconcile_eskd_totals(approved, quarantined, report)

    log.info("Quality gate: %d approved, %d quarantined, %d issues logged",
             len(approved), len(quarantined), len(report.issues))
    return approved, quarantined


def _reconcile_eskd_totals(approved, quarantined, report):
    """
    The published 'Total renal replacement' must equal hemodialysis + peritoneal dialysis +
    pre-emptive transplant for the same year. A mismatch quarantines that year's total.
    """
    comp = ("ca_incident_eskd_hemodialysis", "ca_incident_eskd_peritoneal",
            "ca_incident_eskd_preemptive_tx")
    # key = (dataset, geography, year): only compare figures from the same published table
    vals: dict[tuple, dict] = defaultdict(dict)
    for r in approved:
        if r["indicator_code"] in comp + ("ca_incident_eskd_total",) and r["value"] is not None:
            vals[(r["dataset_id"], r["geography_code"], r["reporting_year"])][r["indicator_code"]] = r["value"]
    bad = set()
    for key, d in vals.items():
        if all(c in d for c in comp) and "ca_incident_eskd_total" in d:
            s = sum(d[c] for c in comp)
            if abs(s - d["ca_incident_eskd_total"]) > 0.5:
                bad.add(key)
            else:
                report.add("reconciliation", "info", None,
                           f"ESKD total {key[2]} ({key[0]}) = sum of components ({int(s)})")
    keep = []
    for r in approved:
        if r["indicator_code"] == "ca_incident_eskd_total" and \
                (r["dataset_id"], r["geography_code"], r["reporting_year"]) in bad:
            q = dict(r)
            q["quarantine_reason"] = "total does not equal sum of components"
            quarantined.append(q)
            report.add("reconciliation", "critical", r, q["quarantine_reason"], "value", True)
        else:
            keep.append(r)
    return keep, quarantined


def select_reporting_source(approved: list[dict], report: QualityReport) -> list[dict]:
    """
    Flag one approved source per (indicator, geography, period, group) as the reporting
    source (is_reporting_source = 1). Other overlapping records are kept for provenance
    with is_reporting_source = 0.
    """
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for r in approved:
        groups[(r["indicator_code"], r["geography_code"], r["period_label"],
                r["population_group"])].append(r)
    for key, grp in groups.items():
        grp.sort(key=lambda r: SOURCE_PRIORITY.get(r["dataset_id"], 99))
        for i, r in enumerate(grp):
            r["is_reporting_source"] = 1 if i == 0 else 0
        if len(grp) > 1:
            vals = {r["dataset_id"]: r["value"] for r in grp}
            distinct = {v for v in vals.values() if v is not None}
            if len(distinct) > 1:
                # Same measure, different published values: a revision between releases.
                # Not an error (both are kept for provenance) but it must be visible (FR-03).
                report.add("cross_release_revision", "warning", grp[0],
                           f"{key[0]} {key[1]} {key[2]}: values differ by release {vals}; "
                           f"reporting source = {grp[0]['dataset_id']}", "value")
            else:
                report.add("source_selection", "info", grp[0],
                           f"{len(grp)} sources agree for {key}; reporting source = {grp[0]['dataset_id']}")
    return approved


def write_outputs(approved: list[dict], quarantined: list[dict], report: QualityReport) -> None:
    """Write approved, quarantined and issue files for review (AC-02)."""
    fields = ["dataset_id", "indicator_code", "geography_code", "reporting_year",
              "period_label", "period_type", "population_group", "value", "value_status",
              "is_reporting_source", "raw_value", "source_file", "source_table", "evidence", "notes"]
    _write_csv(config.PROCESSED_DIR / "observations_approved.csv", approved, fields)
    qfields = fields + ["quarantine_reason"]
    _write_csv(config.QUARANTINE_DIR / "quarantine_latest.csv", quarantined, qfields)
    _write_csv(config.QUARANTINE_DIR / f"quarantine_{config.RUN_ID}.csv", quarantined, qfields)
    _write_csv(config.PROCESSED_DIR / "dq_issues.csv", report.issues,
               ["run_id", "dataset_id", "check_name", "severity", "record_key",
                "field_name", "detail", "quarantined"])


def _write_csv(path, rows, fields):
    with open(path, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
