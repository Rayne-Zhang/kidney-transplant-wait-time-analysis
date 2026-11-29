"""
validate.py - independent recalculation and reconciliation of dashboard numbers.

Requirements addressed
    NFR-02 Accuracy: dashboard totals and calculated indicators shall match independently
           verified calculations based on the same source data and definitions.
    AC-05  Selected dashboard indicators match independently calculated results for the
           same dataset and reporting period.
    AC-04  Database checks identify invalid key relationships (integrity queries re-run).
    D.4.2 s.7.4  "Analyst independently recalculates selected indicators and records the
           result against AC-05."

Independence
    This module deliberately does NOT import acquire_*, standardize, quality or analytics.
    It re-reads the RAW files with the standard csv/json libraries and its own parsing,
    recomputes each figure, and compares three numbers per check:
        expected  (raw file, recalculated here)
        database  (SQLite/MySQL reporting view)
        dashboard (dashboard/data/dashboard_data.json - exactly what the web page renders)
    A check passes only if all three agree within tolerance.

Outputs
    data/processed/validation_results.csv
    docs/validation_report.md
Run alone:  python run_pipeline.py --validate-only
"""

from __future__ import annotations

import csv
import json
import logging
import sqlite3
from datetime import datetime, timezone
from pathlib import Path

from . import config

log = logging.getLogger(__name__)

TOL = 0.01  # absolute tolerance (values are counts or rates rounded to 2 dp)


# ---------------------------------------------------------------------------------------
# Independent raw-file readers
# ---------------------------------------------------------------------------------------

def _num(text: str) -> float:
    return float(str(text).replace(",", "").strip())


def _raw_wide(name: str) -> dict[str, dict[int, float]]:
    """{row label: {year: value}} from a CIHI wide CSV in data/raw/cihi_html_extracts/."""
    with open(config.RAW_CIHI_HTML_DIR / name, newline="", encoding="utf-8") as fh:
        rows = list(csv.reader(fh))
    years = [int(y) for y in rows[0][1:]]
    return {r[0]: {y: _num(v) for y, v in zip(years, r[1:])} for r in rows[1:] if r}


def _raw_population() -> dict[tuple[str, int], float]:
    """Exact published population (precision 'exact' preferred, then rounded)."""
    out: dict[tuple[str, int], tuple[int, float]] = {}
    rank = {"exact": 0, "rounded_0.1M": 1}
    with open(config.RAW_POPULATION_DIR / "population_reference.csv", newline="", encoding="utf-8") as fh:
        for r in csv.DictReader(fh):
            if r["precision"] not in rank:
                continue            # derived values are not used as denominators
            txt = r["population_as_published"].lower()
            val = float(txt.replace("million", "").replace(",", "")) * (1e6 if "million" in txt else 1)
            key = (r["country_code"], int(r["reference_date"][:4]))
            if key not in out or rank[r["precision"]] < out[key][0]:
                out[key] = (rank[r["precision"]], val)
    return {k: v[1] for k, v in out.items()}


def _raw_srtr() -> dict[tuple[str, str, int], float]:
    with open(config.RAW_OPTN_DIR / "srtr_adr_2024_kidney_overview_extract.json", encoding="utf-8") as fh:
        recs = json.load(fh)["records"]
    return {(r["indicator"], r["population"], r["year"]): float(r["value"]) for r in recs}


def _raw_cihi_sheet(stem: str, sheet: str) -> list[list[str]]:
    """Read a CIHI sheet extract (tab-separated) with plain string handling."""
    path = config.RAW_CIHI_XLSX_DIR / "sheet_extracts" / f"{stem}__{sheet.replace(' ', '_')}.tsv"
    return [ln.split("\t") for ln in path.read_text(encoding="utf-8").split("\n")]


def _kidney_total(grid, row_label: str) -> dict[str, float]:
    """{province: kidney single + en bloc total} for the given row label (Total/Active/Deaths)."""
    header = grid[1]
    kc = [i for i, h in enumerate(header) if h.lower().startswith(("kidney single", "en bloc kidney"))]
    out, prov = {}, None
    for row in grid[2:]:
        if row[0] in ("Notes", "Note"):
            break
        prov = row[0] or prov
        if len(row) > 1 and row[1] == row_label:
            out[prov] = sum(float(row[i]) for i in kc if row[i] not in ("n/a", "", "—"))
    return out


PROV = {"British Columbia": "CA-BC", "Alberta": "CA-AB", "Saskatchewan": "CA-SK", "Manitoba": "CA-MB",
        "Ontario": "CA-ON", "Quebec": "CA-QC", "Nova Scotia": "CA-NS", "Canada": "CA"}


# ---------------------------------------------------------------------------------------
# Lookups in the database and the dashboard JSON
# ---------------------------------------------------------------------------------------

def _db_value(conn, geo, ind, year, group="all ages"):
    cur = conn.cursor()
    cur.execute("""SELECT value FROM vw_observation_report WHERE geography_code=? AND
                   indicator_code=? AND reporting_year=? AND population_group=?""",
                (geo, ind, year, group))
    row = cur.fetchone()
    return None if row is None or row[0] is None else float(row[0])


def _db_yoy(conn, geo, ind, year):
    cur = conn.cursor()
    cur.execute("""SELECT yoy_pct_change FROM vw_yoy_change WHERE geography_code=? AND
                   indicator_code=? AND reporting_year=? AND population_group='all ages'""",
                (geo, ind, year))
    row = cur.fetchone()
    return None if row is None or row[0] is None else float(row[0])


def _dash_value(dash, geo, ind, year, group="all ages"):
    for o in dash["observations"]:
        if (o["geography_code"], o["indicator_code"], o["reporting_year"], o["population_group"]) \
                == (geo, ind, year, group):
            return o["value"]
    return None


def _dash_yoy(dash, geo, ind, year):
    for y in dash["yoy"]:
        if (y["geography_code"], y["indicator_code"], y["reporting_year"], y["population_group"]) \
                == (geo, ind, year, "all ages"):
            return y["yoy_pct_change"]
    return None


# ---------------------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------------------

def run(db_path: Path = config.SQLITE_PATH) -> dict:
    conn = sqlite3.connect(db_path)
    dash = json.loads((config.DASHBOARD_DIR / "data" / "dashboard_data.json").read_text(encoding="utf-8"))
    results: list[dict] = []

    def check(check_id, description, expected, db_val, dash_val, ac="AC-05"):
        ok = all(v is not None for v in (expected, db_val, dash_val)) and \
            abs(expected - db_val) <= TOL and abs(expected - dash_val) <= TOL
        results.append({"check_id": check_id, "requirement": ac, "description": description,
                        "expected_recalculated": expected, "database_view": db_val,
                        "dashboard_json": dash_val, "result": "PASS" if ok else "FAIL"})

    donors = _raw_wide("cihi_annual_stats_2014_2023_donors_transplants.csv")
    eskd = _raw_wide("cihi_annual_stats_2014_2023_eskd_incident.csv")
    pop = _raw_population()
    srtr = _raw_srtr()

    # V-01..: every CIHI annual donor/transplant value, 2014-2023 (trend visuals, FR-07/09)
    label_to_ind = {"Deceased donors": "ca_deceased_donors", "Living donors": "ca_living_donors",
                    "Transplants": "ca_solid_organ_transplants"}
    n = 0
    for label, ind in label_to_ind.items():
        for year, v in donors[label].items():
            n += 1
            check(f"V-{n:02d}", f"CA {label} {year} (raw table value)", v,
                  _db_value(conn, "CA", ind, year), _dash_value(dash, "CA", ind, year))

    # ESKD totals recomputed from components (independent sum)
    comp = ["Hemodialysis", "Peritoneal dialysis", "Pre-emptive kidney transplant"]
    for year in eskd["Hemodialysis"]:
        n += 1
        expected = sum(eskd[c][year] for c in comp)
        check(f"V-{n:02d}", f"CA incident ESKD total {year} = HD + PD + pre-emptive Tx", expected,
              _db_value(conn, "CA", "ca_incident_eskd_total", year),
              _dash_value(dash, "CA", "ca_incident_eskd_total", year))

    # Year-over-year % change, recomputed (D.4.2 7.3 formula)
    for year in range(2015, 2024):
        n += 1
        cur_v, prev_v = donors["Deceased donors"][year], donors["Deceased donors"][year - 1]
        expected = round((cur_v - prev_v) / prev_v * 100, 2)
        check(f"V-{n:02d}", f"CA deceased donors YoY % change {year}", expected,
              _db_yoy(conn, "CA", "ca_deceased_donors", year),
              _dash_yoy(dash, "CA", "ca_deceased_donors", year))

    # Per-million rates (FR-10 comparison values)
    rate_checks = [
        ("ca_deceased_donors_pmp", "CA", 2023, donors["Deceased donors"][2023]),
        ("ca_living_donors_pmp", "CA", 2023, donors["Living donors"][2023]),
        ("us_deceased_donors_pmp", "US", 2024, srtr[("us_deceased_donors_all_organs", "all ages", 2024)]),
        ("us_living_donors_pmp", "US", 2024, srtr[("us_living_donors_all_organs", "all ages", 2024)]),
    ]
    for ind, geo, year, numerator in rate_checks:
        n += 1
        expected = round(numerator / pop[(geo, year)] * 1e6, 2)
        check(f"V-{n:02d}", f"{ind} {year} = {numerator:,.0f} / {pop[(geo, year)]:,.0f} x 1e6",
              expected, _db_value(conn, geo, ind, year), _dash_value(dash, geo, ind, year))

    # U.S. consistency: all-ages kidney transplants 2024 = adult + pediatric (SRTR)
    n += 1
    expected = srtr[("us_kidney_transplants", "adult", 2024)] + srtr[("us_kidney_transplants", "pediatric", 2024)]
    check(f"V-{n:02d}", "US kidney transplants 2024: all ages = adult + pediatric", expected,
          _db_value(conn, "US", "us_kidney_transplants", 2024),
          _dash_value(dash, "US", "us_kidney_transplants", 2024))

    # Provincial CIHI Excel tables (2024 + 2025): kidney transplants and kidney wait-list,
    # recomputed from the raw sheet cells; Canada = sum of provinces is checked as well.
    for year, stem in ((2025, "summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en"),
                       (2024, "corr-transplant-wait-list-donor-stats-2024-data-tables-en")):
        for sheet, label, ind in (("Table 1A", "Total", "ca_kidney_transplants"),
                                  ("Table 2A", "Total", "ca_kidney_waitlist_dec31")):
            tot = _kidney_total(_raw_cihi_sheet(stem, sheet), label)
            for prov, v in tot.items():
                geo = PROV[prov]
                if geo == "CA" and ind == "ca_kidney_transplants" and year == 2024:
                    continue  # national 2024 reporting source is the historical series (checked below)
                n += 1
                check(f"V-{n:02d}", f"{prov} {ind} {year} (sum of kidney columns, {sheet})", v,
                      _db_value(conn, geo, ind, year), _dash_value(dash, geo, ind, year))
            n += 1
            prov_sum = sum(v for p_, v in tot.items() if p_ != "Canada")
            check(f"V-{n:02d}", f"{ind} {year}: provinces add up to Canada ({sheet})", tot["Canada"],
                  prov_sum, prov_sum)

    # Historical national kidney transplants 2024 = adult + pediatric (Table 1)
    hist = _raw_cihi_sheet("historical-odt-volumes-1981-2024-data-tables-en", "Table 1")
    yi = hist[1].index("2024")
    kid = [r for r in hist if len(r) > 2 and r[2] == "Total"]
    age, organ, totals = None, None, []
    for r in hist[2:]:
        if r[0] in ("Notes",):
            break
        age, organ = r[0] or age, r[1] or organ
        if organ == "Kidney" and r[2] == "Total":
            totals.append(float(r[yi]))
    n += 1
    check(f"V-{n:02d}", "CA kidney transplants 2024 = adult + pediatric (historical Table 1)", sum(totals),
          _db_value(conn, "CA", "ca_kidney_transplants", 2024), _dash_value(dash, "CA", "ca_kidney_transplants", 2024))

    # 2024 per-million comparison values (same year on both sides)
    h2 = _raw_cihi_sheet("historical-odt-volumes-1981-2024-data-tables-en", "Table 2")
    yi2 = h2[1].index("2024")
    ca_dec_2024 = float(next(r for r in h2 if r[0] == "Deceased")[yi2])
    ca_liv_2024 = float(next(r for r in h2 if r[0] == "Living")[yi2])
    for ind, num in (("ca_deceased_donors_pmp", ca_dec_2024), ("ca_living_donors_pmp", ca_liv_2024),
                     ("ca_kidney_transplants_pmp", sum(totals))):
        n += 1
        exp = round(num / pop[("CA", 2024)] * 1e6, 2)
        check(f"V-{n:02d}", f"{ind} 2024 = {num:,.0f} / {pop[('CA', 2024)]:,.0f} x 1e6", exp,
              _db_value(conn, "CA", ind, 2024), _dash_value(dash, "CA", ind, 2024))
    n += 1
    exp = round(srtr[("us_kidney_transplants", "all ages", 2024)] / pop[("US", 2024)] * 1e6, 2)
    check(f"V-{n:02d}", "us_kidney_transplants_pmp 2024", exp,
          _db_value(conn, "US", "us_kidney_transplants_pmp", 2024), _dash_value(dash, "US", "us_kidney_transplants_pmp", 2024))

    # Comparison view must hide values for incompatible rules (FR-10 / AC-08)
    cur = conn.cursor()
    cur.execute("""SELECT COUNT(*) FROM vw_canada_us_comparison WHERE decision='incompatible'
                   AND (ca_value IS NOT NULL OR us_value IS NOT NULL)""")
    leaked_db = cur.fetchone()[0]
    leaked_dash = sum(1 for c in dash["comparison"] if c["decision"] == "incompatible"
                      and (c["ca_value"] is not None or c["us_value"] is not None))
    n += 1
    check(f"V-{n:02d}", "Incompatible comparisons expose no side-by-side values", 0.0,
          float(leaked_db), float(leaked_dash), ac="AC-08")

    # Row-count reconciliation DB view vs dashboard
    cur.execute("SELECT COUNT(*) FROM vw_observation_report")
    n_db = cur.fetchone()[0]
    n += 1
    check(f"V-{n:02d}", "Observation rows: database view vs dashboard data", float(n_db),
          float(n_db), float(len(dash["observations"])), ac="AC-05")

    conn.close()
    passed = sum(r["result"] == "PASS" for r in results)
    summary = {"checks": len(results), "passed": passed, "failed": len(results) - passed}
    _write(results, summary)
    log.info("Validation: %s", summary)
    return summary


def _write(results, summary):
    with open(config.PROCESSED_DIR / "validation_results.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=list(results[0].keys()))
        w.writeheader()
        w.writerows(results)
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    lines = [
        "# Validation report (NFR-02 / AC-05)", "",
        f"Generated by `src/kidney_pipeline/validate.py` on {ts}, run `{config.RUN_ID}`.", "",
        "Each figure is recalculated from the **raw files** by independent code and compared with the "
        "**database reporting view** and the **dashboard data file** that the web page renders.", "",
        f"**Result: {summary['passed']} of {summary['checks']} checks passed, {summary['failed']} failed.**", "",
        "| Check | Req. | Description | Recalculated | DB view | Dashboard | Result |",
        "|---|---|---|---:|---:|---:|---|",
    ]
    fmt = lambda v: "-" if v is None else (f"{v:,.0f}" if float(v).is_integer() else f"{v:,.2f}")
    for r in results:
        lines.append(f"| {r['check_id']} | {r['requirement']} | {r['description']} | "
                     f"{fmt(r['expected_recalculated'])} | {fmt(r['database_view'])} | "
                     f"{fmt(r['dashboard_json'])} | {r['result']} |")
    (config.ROOT / "docs" / "validation_report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
