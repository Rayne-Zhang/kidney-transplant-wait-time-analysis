"""
standardize.py - maps staged source records onto the project data dictionary.

Requirements addressed
    FR-04  Standardize relevant field names, date formats, geographic labels and categories.
    FR-03  Inconsistent formats found while parsing (e.g. a value that is not a number)
           are attached to the record as `std_issues` so quality.py can log/quarantine them.
    D.4.1 s.6 / D.4.2 s.6.2  Missing or suppressed values are NEVER converted to zero: they
           stay None with an explicit value_status.

Standardized record keys (one per observation)
    dataset_id, geography_code, geography_name, geography_level, country_code,
    reporting_year, period_label, period_type, indicator_code, population_group,
    value, value_status, raw_value, source_file, source_table, evidence, notes, std_issues
"""

from __future__ import annotations

import re
import unicodedata

from . import config

# --------------------------------------------------------------------------------------
# Geography dictionary - ISO 3166-2 style codes used across the database and dashboard.
# --------------------------------------------------------------------------------------
GEOGRAPHIES = [
    # code,   name,                          level,               country, parent
    ("CA",    "Canada",                      "country",           "CA", None),
    ("CA-NL", "Newfoundland and Labrador",   "province_territory", "CA", "CA"),
    ("CA-PE", "Prince Edward Island",        "province_territory", "CA", "CA"),
    ("CA-NS", "Nova Scotia",                 "province_territory", "CA", "CA"),
    ("CA-NB", "New Brunswick",               "province_territory", "CA", "CA"),
    ("CA-QC", "Quebec",                      "province_territory", "CA", "CA"),
    ("CA-ON", "Ontario",                     "province_territory", "CA", "CA"),
    ("CA-MB", "Manitoba",                    "province_territory", "CA", "CA"),
    ("CA-SK", "Saskatchewan",                "province_territory", "CA", "CA"),
    ("CA-AB", "Alberta",                     "province_territory", "CA", "CA"),
    ("CA-BC", "British Columbia",            "province_territory", "CA", "CA"),
    ("CA-YT", "Yukon",                       "province_territory", "CA", "CA"),
    ("CA-NT", "Northwest Territories",       "province_territory", "CA", "CA"),
    ("CA-NU", "Nunavut",                     "province_territory", "CA", "CA"),
    ("CA-ATL", "Atlantic region (NL, PE, NS, NB)", "region",          "CA", "CA"),
    ("CA-OATL", "Other Atlantic (NL, PE, NB)",  "region",            "CA", "CA"),
    ("US",    "United States",               "country",           "US", None),
]
GEO_BY_CODE = {g[0]: g for g in GEOGRAPHIES}

# Spelling variants / abbreviations seen in CIHI, OPTN and provincial sources -> code
_GEO_ALIASES = {
    "canada": "CA", "canada excluding quebec": "CA", "total": "CA",
    "newfoundland and labrador": "CA-NL", "nl": "CA-NL", "n.l.": "CA-NL", "newfoundland": "CA-NL",
    "prince edward island": "CA-PE", "pei": "CA-PE", "p.e.i.": "CA-PE",
    "nova scotia": "CA-NS", "ns": "CA-NS", "n.s.": "CA-NS",
    "new brunswick": "CA-NB", "nb": "CA-NB", "n.b.": "CA-NB",
    "quebec": "CA-QC", "que.": "CA-QC", "qc": "CA-QC",
    "ontario": "CA-ON", "ont.": "CA-ON", "on": "CA-ON",
    "manitoba": "CA-MB", "man.": "CA-MB", "mb": "CA-MB",
    "saskatchewan": "CA-SK", "sask.": "CA-SK", "sk": "CA-SK",
    "alberta": "CA-AB", "alta.": "CA-AB", "ab": "CA-AB",
    "british columbia": "CA-BC", "b.c.": "CA-BC", "bc": "CA-BC",
    "yukon": "CA-YT", "yt": "CA-YT",
    "northwest territories": "CA-NT", "n.w.t.": "CA-NT", "nt": "CA-NT",
    "nunavut": "CA-NU", "nvt.": "CA-NU", "nu": "CA-NU",
    "other atlantic": "CA-OATL", "atlantic": "CA-ATL",
    "canada (without que.)": "CA",
    "united states": "US", "u.s.": "US", "usa": "US", "us": "US",
}


def normalize_geography(raw: str) -> str | None:
    """Return the geography code for a raw label, or None if it cannot be resolved."""
    s = unicodedata.normalize("NFKD", str(raw)).encode("ascii", "ignore").decode().lower()
    s = re.sub(r"[\d\*†‡§]+$", "", s).strip()          # strip footnote markers
    s = re.sub(r"\s+", " ", s)
    if s in _GEO_ALIASES:
        return _GEO_ALIASES[s]
    for alias, code in sorted(_GEO_ALIASES.items(), key=lambda kv: -len(kv[0])):
        if len(alias) > 3 and alias in s:
            return code
    return None


# --------------------------------------------------------------------------------------
# Measure dictionary - source labels -> project indicator codes (config/indicators.json)
# --------------------------------------------------------------------------------------
MEASURE_MAP = {
    # CIHI annual statistics HTML tables
    "Hemodialysis": "ca_incident_eskd_hemodialysis",
    "Peritoneal dialysis": "ca_incident_eskd_peritoneal",
    "Pre-emptive kidney transplant": "ca_incident_eskd_preemptive_tx",
    "Total renal replacement": "ca_incident_eskd_total",
    "Deceased donors": "ca_deceased_donors",
    "Living donors": "ca_living_donors",
    "Transplants": "ca_solid_organ_transplants",
    # CIHI page key figures
    "Canadians waiting for a solid organ transplant": "ca_waitlist_all_organs_dec31",
    "Canadians on organ wait-lists": "ca_waitlist_all_organs_dec31",
    "Kidney share of solid organ wait-list": "ca_waitlist_kidney_share_pct",
    "Patients on dialysis": "ca_dialysis_prevalent",
    "Patients living with a functioning kidney transplant": "ca_functioning_kidney_graft",
    "Organ transplants (all organs)": "ca_solid_organ_transplants",
    "Deceased-donor share of transplants": "ca_transplants_deceased_share_pct",
    "Kidney share of transplants": "ca_transplants_kidney_share_pct",
    "Active share of wait-list": "ca_waitlist_active_share_pct",
    "Patients removed from wait-lists": "ca_waitlist_removals",
    "Share of wait-list removals who died while waiting": "ca_waitlist_removals_died_pct",
    # CIHI Excel tables: cihi_tables.py emits project indicator codes directly
    # OPTN CSV exports (acquire_optn_srtr.OPTN_FILE_RULES)
    "OPTN kidney transplants": "us_kidney_transplants",
    "OPTN deceased-donor kidney transplants": "us_deceased_donor_kidney_transplants",
    "OPTN living-donor kidney transplants": "us_living_donor_kidney_transplants",
    "OPTN kidney waiting list additions": "us_kidney_waitlist_additions",
    "OPTN kidney removals due to death": "us_kidney_waitlist_removals_death",
}

# Tokens that mean "no published value" in CIHI / OPTN tables -> value_status
_SUPPRESSED = {"x", "s", "suppressed", "*", "<5", "≤5", "f"}
_MISSING = {"", "-", "—", "–", "..", "...", "n/a", "na", "nan", "none", "not available"}

POPULATION_GROUPS = {"all ages": "all ages", "adult": "adult", "pediatric": "pediatric",
                     "paediatric": "pediatric"}


def parse_value(raw) -> tuple[float | None, str, str | None]:
    """
    Convert a published value to a number.
    Returns (value, value_status, issue). `issue` describes a format problem (FR-03).
    """
    if raw is None:
        return None, "missing", None
    if isinstance(raw, (int, float)):
        if raw != raw:  # NaN
            return None, "missing", None
        return float(raw), "reported", None
    s = str(raw).strip().replace(" ", " ")
    low = s.lower()
    if low in _MISSING:
        return None, "missing", None
    if low in _SUPPRESSED:
        return None, "suppressed", None
    cleaned = re.sub(r"[,\s%$]", "", s)          # thousands separators, % signs
    cleaned = re.sub(r"[\*†‡§]+$", "", cleaned)   # trailing footnote markers
    try:
        return float(cleaned), "reported", None
    except ValueError:
        return None, "missing", f"unparseable value '{s}'"


def period_for(year: int, period_type: str) -> tuple[str, str, str]:
    """Return (period_label, start_date, end_date) for a year and period type (FR-04)."""
    if period_type == "point_in_time_dec31":
        return f"DEC31-{year}", f"{year}-12-31", f"{year}-12-31"
    if period_type == "point_in_time_jul1":
        return f"JUL1-{year}", f"{year}-07-01", f"{year}-07-01"
    return f"CY{year}", f"{year}-01-01", f"{year}-12-31"


def standardize(staged: list[dict]) -> list[dict]:
    """Map every staged record to the standard schema; never drops a record silently."""
    out = []
    for s in staged:
        issues: list[str] = []

        # --- indicator ----------------------------------------------------------------
        code = s["measure_raw"] if s["measure_raw"] in config.INDICATORS \
            else MEASURE_MAP.get(s["measure_raw"])
        if code is None:
            issues.append(f"unmapped measure '{s['measure_raw']}'")

        # --- geography ------------------------------------------------------------------
        geo = normalize_geography(s["geography_raw"])
        if geo is None:
            issues.append(f"unknown geography '{s['geography_raw']}'")
        g = GEO_BY_CODE.get(geo, (None, None, None, None, None))

        # --- period ---------------------------------------------------------------------
        year = None
        m = re.search(r"(19|20)\d{2}", str(s["period_raw"]))
        if m:
            year = int(m.group(0))
        else:
            issues.append(f"unparseable period '{s['period_raw']}'")
        ptype = s.get("period_type_raw") or "calendar_year"
        plabel = period_for(year, ptype)[0] if year else None

        # --- value ------------------------------------------------------------------------
        value, status, v_issue = parse_value(s["value_raw"])
        if v_issue:
            issues.append(v_issue)

        # --- population group / category --------------------------------------------------
        pop_raw = str(s.get("population_raw", "")).lower()
        group = POPULATION_GROUPS.get(pop_raw, "all ages")

        # --- unit consistency check against the indicator dictionary (FR-04) -------------
        notes = None
        if code and s.get("unit_raw") == "percent" and config.INDICATORS[code]["unit"] != "percent":
            issues.append("unit mismatch: source percent vs dictionary unit")
        if s.get("population_raw") == "Canada excluding Quebec":
            notes = "Excludes Quebec (CORR coverage)."

        out.append({
            "dataset_id": s["dataset_id"],
            "geography_code": geo,
            "geography_name": g[1],
            "geography_level": g[2],
            "country_code": g[3],
            "reporting_year": year,
            "period_label": plabel,
            "period_type": ptype,
            "indicator_code": code,
            "population_group": group,
            "value": value,
            "value_status": status,
            "raw_value": s["value_raw"],
            "source_file": s["source_file"],
            "source_table": s["source_table"],
            "evidence": s.get("evidence"),
            "notes": notes,
            "std_issues": issues,
        })
    return out
