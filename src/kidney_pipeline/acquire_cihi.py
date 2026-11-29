"""
acquire_cihi.py - acquisition of Canadian data from the Canadian Institute for Health
Information (CIHI): structured national files (Excel/CSV) and published HTML tables.

Requirements addressed
    FR-01  Programmatically collect and import kidney transplant, wait-list, donor and
           outcome datasets from approved public sources - here the "structured national
           files (CIHI Excel/CSV)" part.
    FR-02  Each file is registered in the source manifest with URL, period, retrieval date
           and SHA-256 (via provenance.register_file).
    D.4.2 7.1  "Save original input without altering it" - raw files are never edited;
           all reshaping happens on in-memory copies.

Inputs
    data/raw/cihi/*.xlsx                     official CIHI data tables (downloaded or manual)
    data/raw/cihi/sheet_extracts/*.tsv       verified cell-for-cell extracts of the same sheets
    data/raw/cihi_html_extracts/*.csv        CIHI HTML tables kept in their published layout

Output
    A list of *staged records* - one dict per published cell, still using the source's own
    labels. standardize.py maps these labels onto the project data dictionary (FR-04).

Staged record keys
    dataset_id, source_file, source_table, geography_raw, period_raw, measure_raw,
    population_raw, value_raw, unit_raw, period_type_raw, evidence
"""

from __future__ import annotations

import csv
import logging
import re
from pathlib import Path

import requests

from . import config, provenance

log = logging.getLogger(__name__)

YEAR_RE = re.compile(r"^(19|20)\d{2}$")
EXTRACT_DIR = config.RAW_CIHI_XLSX_DIR / "sheet_extracts"


# ======================================================================================
# 1. Download the CIHI Excel data tables (FR-01)
# ======================================================================================

def download_cihi_xlsx(force: bool = False, offline: bool = False) -> list[Path]:
    """
    Download every CIHI Excel source in config/sources.json whose source_type is
    'structured_excel'. Files already present are reused ('cached') unless force=True.

    If the download fails (no network, proxy block, HTTP error) the pipeline falls back to
    the verified sheet extracts (section 3) instead of stopping; if neither exists the
    source is recorded as 'missing' so the gap is documented, not hidden (D.4.1 s.6).
    """
    found: list[Path] = []
    for ds_id, meta in config.SOURCES.items():
        if meta["source_type"] != "structured_excel":
            continue
        target = config.ROOT / meta["local_paths"][0]
        if target.exists() and not force:
            found.append(target)        # registered in read_cihi_tables()
            continue
        if offline:
            log.info("CIHI workbook not present and --offline set: %s", target.name)
            continue
        try:
            log.info("Downloading %s", meta["url"])
            resp = requests.get(meta["url"], headers=config.HTTP_HEADERS,
                                timeout=config.HTTP_TIMEOUT)
            resp.raise_for_status()
            # Guard against an HTML error page being saved as .xlsx
            if not resp.content.startswith(b"PK"):
                raise ValueError("response is not an .xlsx (zip) file")
            target.write_bytes(resp.content)
            found.append(target)        # registered (with hash) in read_cihi_tables()
        except Exception as exc:  # network errors are expected in restricted environments
            log.warning("Could not download %s (%s). The verified sheet extracts in %s "
                        "will be used if present.", meta["url"], exc, EXTRACT_DIR)
    return found


def _mtime_date(path: Path) -> str:
    """File modification date as ISO string (used as retrieval date for manual downloads)."""
    from datetime import datetime
    return datetime.fromtimestamp(path.stat().st_mtime).date().isoformat()


# ======================================================================================
# 2. CIHI HTML tables transcribed in their published (wide) layout
# ======================================================================================

def _read_wide_table(path: Path, dataset_id: str, table_name: str, unit: str,
                     population_raw: str) -> list[dict]:
    """
    Read a CIHI table whose first column is the measure label and whose remaining
    columns are years (the layout used on cihi.ca), and melt it into one staged record
    per (measure, year). Values are kept as published text (e.g. "4,021"); numeric
    conversion and format checks happen in standardize.py / quality.py (FR-03, FR-04).
    """
    records: list[dict] = []
    with open(path, newline="", encoding="utf-8") as fh:
        rows = list(csv.reader(fh))
    header = rows[0]
    for row in rows[1:]:
        if not row or not row[0].strip():
            continue
        measure = row[0].strip()
        for col_label, cell in zip(header[1:], row[1:]):
            records.append({
                "dataset_id": dataset_id,
                "source_file": str(path.relative_to(config.ROOT)),
                "source_table": table_name,
                "geography_raw": "Canada",
                "period_raw": col_label.strip(),
                "period_type_raw": "calendar_year",
                "measure_raw": measure,
                "population_raw": population_raw,
                "value_raw": cell,
                "unit_raw": unit,
                "evidence": f"{table_name}: row '{measure}', column '{col_label.strip()}'",
            })
    return records


def read_cihi_html_extracts() -> list[dict]:
    """
    Stage the CIHI HTML-table extracts (dataset cihi_annual_2014_2023) and the key figures
    stated in page text (cihi_annual_2014_2023 and cihi_summary_2025).
    """
    staged: list[dict] = []
    d = config.RAW_CIHI_HTML_DIR

    eskd = d / "cihi_annual_stats_2014_2023_eskd_incident.csv"
    donors = d / "cihi_annual_stats_2014_2023_donors_transplants.csv"
    keyfig = d / "cihi_key_figures_text.csv"

    staged += _read_wide_table(eskd, "cihi_annual_2014_2023",
                               "Incident ESKD patients by initial treatment",
                               "patients", "Canada excluding Quebec")
    staged += _read_wide_table(donors, "cihi_annual_2014_2023",
                               "Number of organ donors and solid organ transplants",
                               "count", "Canada")

    with open(keyfig, newline="", encoding="utf-8") as fh:
        for row in csv.DictReader(fh):
            staged.append({
                "dataset_id": row["source_key"],
                "source_file": str(keyfig.relative_to(config.ROOT)),
                "source_table": "page key figures",
                "geography_raw": "Canada",
                "period_raw": row["reporting_year"],
                "period_type_raw": row["period_type"],
                "measure_raw": row["indicator_label"],
                "population_raw": "Canada",
                "value_raw": row["value_as_published"],
                "unit_raw": row["unit"],
                "evidence": row["quote_or_note"],
            })

    # Register each HTML-derived dataset once in the manifest (FR-02)
    provenance.register_file("cihi_annual_2014_2023", donors, "cached")
    provenance.register_file("cihi_summary_2025", keyfig, "cached")
    log.info("CIHI HTML extracts staged: %d records", len(staged))
    return staged


# ======================================================================================
# 3. CIHI Excel data tables -> grids -> table-specific parsers (cihi_tables.py)
# ======================================================================================
# For every workbook registered in cihi_tables.SHEETS the pipeline looks for:
#   1. the original workbook data/raw/cihi/<file>.xlsx (downloaded above or saved manually);
#      each listed sheet is read with pandas and normalized cell by cell;
#   2. otherwise the verified sheet extracts data/raw/cihi/sheet_extracts/<file>__<sheet>.tsv.
#      These were produced from the same workbooks (retrieved 2026-11-28) by copying every
#      cell verbatim; extract_manifest.csv stores each extract's SHA-256 and xlsx_manifest.csv
#      the SHA-256 and size of the original workbook, so the extract can be re-verified
#      against a fresh download at any time.
# Both routes produce identical grids, so parsing does not depend on which one was used.

def normalize_cell(v) -> str:
    """Cell -> trimmed string with internal whitespace collapsed (same rule as the extracts)."""
    import math
    if v is None or (isinstance(v, float) and math.isnan(v)):
        return ""
    if isinstance(v, float) and v.is_integer():
        v = int(v)
    return re.sub(r"\s+", " ", str(v)).strip()


def _grid_from_xlsx(path: Path, sheet: str) -> list[list[str]]:
    import pandas as pd
    # keep_default_na=False: CIHI's literal "n/a" cells must stay "n/a" (pandas would turn them into NaN).
    df = pd.read_excel(path, sheet_name=sheet, header=None, dtype=object, keep_default_na=False)
    grid = []
    for row in df.itertuples(index=False):
        cells = [normalize_cell(v) for v in row]
        while cells and cells[-1] == "":
            cells.pop()
        grid.append(cells)
    while grid and not grid[-1]:
        grid.pop()
    return grid


def _grid_from_tsv(path: Path) -> list[list[str]]:
    return [line.split("\t") for line in path.read_text(encoding="utf-8").split("\n")]


def _compare_with_extract(grid, tsv: Path, label: str, issues: list) -> None:
    """
    When both the workbook and the stored extract exist, every cell must agree (numbers are
    compared as numbers, so 142.3 == 142.30000000000001). A mismatch means CIHI changed the
    published file: it is reported as a critical reconciliation issue for review.
    """
    if not tsv.exists():
        return
    ext = _grid_from_tsv(tsv)
    diffs = 0
    for r in range(max(len(grid), len(ext))):
        a = grid[r] if r < len(grid) else []
        b = ext[r] if r < len(ext) else []
        for c in range(max(len(a), len(b))):
            x = a[c] if c < len(a) else ""
            y = b[c] if c < len(b) else ""
            if x == y:
                continue
            try:
                if abs(float(x) - float(y)) < 1e-9:
                    continue
            except ValueError:
                pass
            diffs += 1
    if diffs:
        issues.append(("reconciliation", f"{label}: workbook differs from stored extract in {diffs} cell(s)"))
    else:
        issues.append(("reconciliation_ok", f"{label}: workbook matches stored extract cell for cell"))


def _xlsx_manifest() -> dict:
    p = config.RAW_CIHI_XLSX_DIR / "xlsx_manifest.csv"
    if not p.exists():
        return {}
    with open(p, newline="", encoding="utf-8") as fh:
        return {r["xlsx_file"]: r for r in csv.DictReader(fh)}


def read_cihi_tables(xlsx_paths: list[Path], issues: list) -> list[dict]:
    """Parse every registered CIHI sheet; record which route (xlsx or extract) was used."""
    from . import cihi_tables
    manifest = _xlsx_manifest()
    staged: list[dict] = []
    for ds_id in config.SOURCES:
        meta = config.SOURCES[ds_id]
        if meta["source_type"] != "structured_excel":
            continue
        xlsx = config.ROOT / meta["local_paths"][0]
        stem = xlsx.stem
        sheets = cihi_tables.SHEETS.get(ds_id, [])
        if xlsx.exists():
            route = "xlsx"
        elif sheets and all((EXTRACT_DIR / f"{stem}__{s.replace(' ', '_')}.tsv").exists() for s, _ in sheets):
            route = "extract"
        elif xlsx.name in manifest:
            route = "verified_not_parsed"
        else:
            provenance.register_file(ds_id, None, "missing")
            continue
        if route == "xlsx":
            provenance.register_file(ds_id, xlsx, "cached", retrieval_date=_mtime_date(xlsx))
        else:
            m = manifest.get(xlsx.name, {})
            provenance.register_external(ds_id, EXTRACT_DIR if route == "extract" else None,
                                         m.get("sha256", ""), int(m.get("bytes") or 0),
                                         m.get("retrieved_on") or None,
                                         "sheet_extracts" if route == "extract" else "verified_not_parsed")
        for sheet, parser in sheets:
            if route == "xlsx":
                grid = _grid_from_xlsx(xlsx, sheet)
                src = str(xlsx.relative_to(config.ROOT))
                _compare_with_extract(grid, EXTRACT_DIR / f"{stem}__{sheet.replace(' ', '_')}.tsv",
                                      f"{xlsx.name} / {sheet}", issues)
            else:
                tsv = EXTRACT_DIR / f"{stem}__{sheet.replace(' ', '_')}.tsv"
                grid = _grid_from_tsv(tsv)
                src = str(tsv.relative_to(config.ROOT))
            recs = parser(grid, ds_id, xlsx.name, issues)
            for r in recs:
                r["source_file"] = src
            staged += recs
            log.info("CIHI %s / %s via %s: %d records", xlsx.name, sheet, route, len(recs))
    return staged


# ======================================================================================
# Entry point used by run_pipeline.py
# ======================================================================================

def acquire(offline: bool = False) -> tuple[list[dict], list]:
    """Run all CIHI acquisition steps. Returns (staged records, table-check issues)."""
    xlsx_paths = download_cihi_xlsx(offline=offline)
    staged = read_cihi_html_extracts()
    issues: list = []
    staged += read_cihi_tables(xlsx_paths, issues)
    return staged, issues
