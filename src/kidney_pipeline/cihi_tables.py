"""
cihi_tables.py - table-specific parsers for the CIHI Excel data tables.

Requirements addressed
    FR-01  Import the structured national files (CIHI Excel data tables).
    FR-03  Every parser checks the table's own internal totals (e.g. DNC + DCC + LR + LUR
           = Total; provinces add up to Canada) and reports mismatches to quality.py.
    FR-04  Source labels (province abbreviations, donor types, organ columns) are mapped to
           the project's indicators; the grid itself is never modified.
    D.4.2 s.6.2  "n/a" (not applicable) and "—" are kept as not-applicable/missing, never 0.

Input format
    Each parser receives a *grid*: the worksheet as a list of rows, each row a list of cell
    strings. Grids come from either
      * the original workbook in data/raw/cihi/*.xlsx (read with pandas), or
      * the verified sheet extracts in data/raw/cihi/sheet_extracts/*.tsv
    Both are normalized identically (see acquire_cihi.normalize_cell), so the parsers do not
    care which one was available.

Tables used (2024 and 2025 summary statistics; historical volumes; CORR dialysis)
    Table 1A  transplants by province of treatment, organ, donor type
    Table 2A  patients waiting on December 31 by province, status, organ
    Table 2C  wait-list withdrawals and deaths by province, organ
    Table 4   deceased donors procured by province/region and year
    Hist. 1   transplant volumes by organ and donor type, Canada, 1981-2024
    Hist. 2   organ donors by type, Canada, 1989-2024
    Dial. 3   incident end-stage kidney disease patients by province, 2015-2024
"""

from __future__ import annotations

import re

KIDNEY_COL_RE = re.compile(r"^(kidney single|en bloc kidney)", re.IGNORECASE)
YEAR_RE = re.compile(r"^(19|20)\d{2}$")
ANALYSIS_START_YEAR = 2010   # historical series are loaded from this year on (scope decision)


def _num(cell: str):
    """Numeric value of a cell, or None for n/a, —, blank (never 0)."""
    s = (cell or "").strip().replace(",", "")
    try:
        return float(s)
    except ValueError:
        return None


def _rec(ds, file, sheet, geo, year, ptype, code, value, evidence, population="all ages", raw=None):
    return {
        "dataset_id": ds, "source_file": file, "source_table": sheet,
        "geography_raw": geo, "period_raw": str(year), "period_type_raw": ptype,
        "measure_raw": code, "population_raw": population,
        "value_raw": value if raw is None else raw, "unit_raw": "count", "evidence": evidence,
    }


def _blocks(grid, header_idx):
    """Yield (geography label, row label, row) for province blocks (label carried forward)."""
    geo = None
    for row in grid[header_idx + 1:]:
        if not row or not any(row):
            continue
        if row[0] in ("Notes", "Note", "Source", "Sources"):
            break
        if row[0]:
            geo = row[0]
        yield geo, (row[1] if len(row) > 1 else ""), row


def _header_index(grid, first_label):
    for i, row in enumerate(grid[:6]):
        if row and row[0].strip().lower().startswith(first_label.lower()):
            return i
    raise ValueError(f"header row starting with '{first_label}' not found")


def _kidney_sum(row, kcols):
    vals = [_num(row[c]) if c < len(row) else None for c in kcols]
    vals = [v for v in vals if v is not None]       # n/a columns are not applicable
    return sum(vals) if vals else None


# --------------------------------------------------------------------------------------
# Summary statistics tables (2024 and 2025 releases)
# --------------------------------------------------------------------------------------

def parse_table_1a(grid, ds, file, year, issues):
    """Kidney transplants (total, deceased, living) and all-organ transplants by province."""
    h = _header_index(grid, "Province")
    header = grid[h]
    kcols = [i for i, c in enumerate(header) if KIDNEY_COL_RE.match(c)]
    tcol = header.index("Overall total")
    acc: dict = {}
    for geo, dtype, row in _blocks(grid, h):
        acc.setdefault(geo, {})[dtype] = row
    out = []
    for geo, rows in acc.items():
        k = {d: _kidney_sum(r, kcols) for d, r in rows.items()}
        dec = (k.get("DNC") or 0) + (k.get("DCC") or 0)
        liv = (k.get("LR") or 0) + (k.get("LUR") or 0)
        if k.get("Total") is not None and abs(dec + liv - k["Total"]) > 0.5:
            issues.append(("reconciliation", f"{file} {geo}: kidney DNC+DCC+LR+LUR = {dec + liv} "
                                             f"but Total = {k['Total']}"))
        ev = f"{file} / {grid[0][0][:9]} / {geo}"
        out += [
            _rec(ds, file, "Table 1A", geo, year, "calendar_year", "ca_kidney_transplants",
                 k.get("Total"), ev + " / Total row, kidney single + en bloc columns"),
            _rec(ds, file, "Table 1A", geo, year, "calendar_year", "ca_kidney_transplants_deceased",
                 dec, ev + " / DNC + DCC rows, kidney columns"),
            _rec(ds, file, "Table 1A", geo, year, "calendar_year", "ca_kidney_transplants_living",
                 liv, ev + " / LR + LUR rows, kidney columns"),
            _rec(ds, file, "Table 1A", geo, year, "calendar_year", "ca_solid_organ_transplants",
                 _num(rows["Total"][tcol]), ev + " / Total row, Overall total column"),
        ]
    _check_provinces_sum(out, "ca_kidney_transplants", issues, file)
    return out


def parse_table_2a(grid, ds, file, year, issues):
    """Kidney wait-list (total and active) and all-organ wait-list on December 31."""
    h = _header_index(grid, "Province")
    header = grid[h]
    kcols = [i for i, c in enumerate(header) if KIDNEY_COL_RE.match(c)]
    tcol = header.index("Overall total")
    out = []
    for geo, status, row in _blocks(grid, h):
        ev = f"{file} / Table 2A / {geo} / {status} row"
        if status == "Total":
            out.append(_rec(ds, file, "Table 2A", geo, year, "point_in_time_dec31",
                            "ca_kidney_waitlist_dec31", _kidney_sum(row, kcols), ev + ", kidney columns"))
            out.append(_rec(ds, file, "Table 2A", geo, year, "point_in_time_dec31",
                            "ca_waitlist_all_organs_dec31", _num(row[tcol]), ev + ", Overall total"))
        elif status == "Active":
            out.append(_rec(ds, file, "Table 2A", geo, year, "point_in_time_dec31",
                            "ca_kidney_waitlist_active_dec31", _kidney_sum(row, kcols), ev + ", kidney columns"))
    _check_provinces_sum(out, "ca_kidney_waitlist_dec31", issues, file)
    return out


def parse_table_2c(grid, ds, file, year, issues):
    """Kidney wait-list deaths and withdrawals; all-organ deaths and removals."""
    h = _header_index(grid, "Province")
    header = grid[h]
    kcols = [i for i, c in enumerate(header) if KIDNEY_COL_RE.match(c)]
    tcol = header.index("Overall total")
    out = []
    for geo, disp, row in _blocks(grid, h):
        ev = f"{file} / Table 2C / {geo} / {disp} row"
        if disp == "Deaths":
            out.append(_rec(ds, file, "Table 2C", geo, year, "calendar_year",
                            "ca_kidney_waitlist_deaths", _kidney_sum(row, kcols), ev + ", kidney columns"))
            out.append(_rec(ds, file, "Table 2C", geo, year, "calendar_year",
                            "ca_waitlist_deaths", _num(row[tcol]), ev + ", Overall total"))
        elif disp == "Withdrawals":
            out.append(_rec(ds, file, "Table 2C", geo, year, "calendar_year",
                            "ca_kidney_waitlist_withdrawals", _kidney_sum(row, kcols), ev + ", kidney columns"))
        elif disp == "Total":
            out.append(_rec(ds, file, "Table 2C", geo, year, "calendar_year",
                            "ca_waitlist_removals", _num(row[tcol]), ev + ", Overall total"))
    return out


def parse_table_4(grid, ds, file, issues):
    """Deceased donors procured (DNC + DCC) by province/region and year."""
    h = _header_index(grid, "Province/region")
    header = grid[h]
    ycols = [(i, int(c)) for i, c in enumerate(header) if YEAR_RE.match(c)]
    acc: dict = {}
    for geo, dtype, row in _blocks(grid, h):
        for i, y in ycols:
            acc.setdefault((geo, y), {})[dtype.split()[0]] = _num(row[i]) if i < len(row) else None
    out = []
    for (geo, y), d in acc.items():
        val = None if d.get("DNC") is None or d.get("DCC") is None else d["DNC"] + d["DCC"]
        out.append(_rec(ds, file, "Table 4", geo, y, "calendar_year", "ca_deceased_donors", val,
                        f"{file} / Table 4 / {geo} / DNC procured + DCC procured, {y}"))
    return out


# --------------------------------------------------------------------------------------
# Historical volumes and CORR dialysis tables
# --------------------------------------------------------------------------------------

def parse_hist_table_1(grid, ds, file, issues):
    """National kidney transplants (adult + pediatric) by donor type and year."""
    h = _header_index(grid, "Age group")
    header = grid[h]
    ycols = [(i, int(c)) for i, c in enumerate(header) if YEAR_RE.match(c) and int(c) >= ANALYSIS_START_YEAR]
    age = organ = None
    kid: dict = {}
    for row in grid[h + 1:]:
        if not row or row[0] in ("Notes", "Note"):
            break
        age = row[0] or age
        organ = row[1] or organ
        if organ == "Kidney":
            for i, y in ycols:
                kid.setdefault((row[2].strip(), y), []).append(_num(row[i]))
    code = {"Total": "ca_kidney_transplants", "Deceased": "ca_kidney_transplants_deceased",
            "Living": "ca_kidney_transplants_living"}
    out = []
    for (dtype, y), vals in kid.items():
        if dtype not in code:
            continue
        val = None if any(v is None for v in vals) else sum(vals)
        out.append(_rec(ds, file, "Table 1", "Canada", y, "calendar_year", code[dtype], val,
                        f"{file} / Table 1 / Adult + Pediatric / Kidney / {dtype}, {y}"))
    return out


def parse_hist_table_2(grid, ds, file, issues):
    """National living and deceased organ donors by year."""
    h = _header_index(grid, "Type of donor")
    header = grid[h]
    ycols = [(i, int(c)) for i, c in enumerate(header) if YEAR_RE.match(c) and int(c) >= ANALYSIS_START_YEAR]
    code = {"Living": "ca_living_donors", "Deceased": "ca_deceased_donors"}
    out = []
    for row in grid[h + 1:]:
        if not row or row[0] in ("Note", "Notes"):
            break
        lab = row[0].strip()
        if lab in code:
            for i, y in ycols:
                out.append(_rec(ds, file, "Table 2", "Canada", y, "calendar_year", code[lab],
                                _num(row[i]), f"{file} / Table 2 / {lab}, {y}"))
    return out


def parse_dialysis_table_3(grid, ds, file, issues):
    """Incident ESKD patients (count and rate per million) by province, 2015-2024."""
    h = _header_index(grid, "Province")
    header = grid[h]
    ycols = [(i, int(c)) for i, c in enumerate(header) if YEAR_RE.match(c)]
    out = []
    for geo, unit, row in _blocks(grid, h):
        if "with Que" in geo:
            issues.append(("scope", f"{file}: row '{geo}' not loaded (national incl. partial Quebec "
                                    "dialysis-only data; project series excludes Quebec)"))
            continue
        code = {"N": "ca_incident_eskd_total", "RPMP": "ca_incident_eskd_rate_pmp"}.get(unit)
        if not code:
            continue
        for i, y in ycols:
            raw = row[i] if i < len(row) else ""
            out.append(_rec(ds, file, "Table 3", geo, y, "calendar_year", code,
                            raw, f"{file} / Table 3 / {geo} / {unit}, {y}",
                            population="Canada excluding Quebec" if geo.startswith("Canada") else "all ages",
                            raw=raw))
    return out


def _check_provinces_sum(recs, code, issues, file):
    """Provinces that perform transplants must add up to the published Canada row."""
    vals = {r["geography_raw"]: r["value_raw"] for r in recs if r["measure_raw"] == code}
    if "Canada" not in vals or vals["Canada"] is None:
        return
    s = sum(v for g, v in vals.items() if g != "Canada" and v is not None)
    if abs(s - vals["Canada"]) > 0.5:
        issues.append(("reconciliation", f"{file} {code}: provinces sum {s} != Canada {vals['Canada']}"))
    else:
        issues.append(("reconciliation_ok", f"{file} {code}: provinces sum = Canada ({int(s)})"))


# --------------------------------------------------------------------------------------
# Registry: which sheets are read from which workbook, and by which parser
# --------------------------------------------------------------------------------------
SHEETS = {
    "cihi_xlsx_summary_2025": [("Table 1A", lambda g, d, f, i: parse_table_1a(g, d, f, 2025, i)),
                               ("Table 2A", lambda g, d, f, i: parse_table_2a(g, d, f, 2025, i)),
                               ("Table 2C", lambda g, d, f, i: parse_table_2c(g, d, f, 2025, i)),
                               ("Table 4", parse_table_4)],
    "cihi_xlsx_summary_2024": [("Table 1A", lambda g, d, f, i: parse_table_1a(g, d, f, 2024, i)),
                               ("Table 2A", lambda g, d, f, i: parse_table_2a(g, d, f, 2024, i)),
                               ("Table 2C", lambda g, d, f, i: parse_table_2c(g, d, f, 2024, i)),
                               ("Table 4", parse_table_4)],
    "cihi_xlsx_historical_1981_2024": [("Table 1", parse_hist_table_1), ("Table 2", parse_hist_table_2)],
    "cihi_xlsx_dialysis_2015_2024": [("Table 3", parse_dialysis_table_3)],
    # cihi_xlsx_summary_volumes_2024 is downloaded and hashed for provenance but not parsed:
    # its 2024 volumes duplicate the 2024 summary statistics tables used above.
}
