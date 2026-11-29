"""
acquire_optn_srtr.py - acquisition of U.S. benchmark data from OPTN / SRTR (HRSA).

Requirements addressed
    FR-01  "semi-structured international registries (US OPTN/SRTR JSON/APIs)".
    FR-02  Source, reporting period and retrieval date registered in the manifest.
    D.4.2 7.1  "The exact API/JSON access method required by FR-01 must be confirmed for each
           source." Outcome of that confirmation (documented in docs/data_sources.md):
             * SRTR publishes national kidney figures in the OPTN/SRTR Annual Data Report
               (HTML/PDF). There is no open, unauthenticated JSON API for these aggregates,
               so the published values are staged in a JSON file
               (data/raw/optn_srtr/srtr_adr_2024_kidney_overview_extract.json), one record
               per value, each with an evidence string pointing back to the report text.
             * The OPTN National Data portal offers CSV exports (no stable direct URL).
               Any export saved as data/raw/optn_srtr/optn_<measure>*.csv is parsed here.

Output
    Staged records with the same keys as acquire_cihi.py (see that module's docstring).
"""

from __future__ import annotations

import csv
import json
import logging
import re
from pathlib import Path

from . import config, provenance

log = logging.getLogger(__name__)

SRTR_JSON = config.RAW_OPTN_DIR / "srtr_adr_2024_kidney_overview_extract.json"

# File-name prefix of an OPTN National Data CSV export -> measure label understood by
# standardize.MEASURE_MAP. Row labels inside the export refine the measure.
OPTN_FILE_RULES = {
    "optn_transplants": {
        "all donor types": "OPTN kidney transplants",
        "deceased donor": "OPTN deceased-donor kidney transplants",
        "living donor": "OPTN living-donor kidney transplants",
    },
    "optn_additions": {"all": "OPTN kidney waiting list additions"},
    "optn_removals": {"died": "OPTN kidney removals due to death",
                      "death": "OPTN kidney removals due to death"},
}


def read_srtr_json(path: Path = SRTR_JSON) -> list[dict]:
    """Parse the semi-structured SRTR JSON into staged records."""
    with open(path, encoding="utf-8") as fh:
        payload = json.load(fh)
    src = payload["source"]
    staged = []
    for rec in payload["records"]:
        staged.append({
            "dataset_id": "srtr_adr_2024",
            "source_file": str(path.relative_to(config.ROOT)),
            "source_table": f"SRTR ADR 2024 - {rec.get('chapter', '')} chapter",
            "geography_raw": "United States",
            "period_raw": str(rec["year"]),
            "period_type_raw": "calendar_year",
            "measure_raw": rec["indicator"],          # already a project indicator code
            "population_raw": rec.get("population", "all ages"),
            "value_raw": rec["value"],
            "unit_raw": rec.get("unit", "count"),
            "evidence": rec.get("evidence", ""),
        })
    provenance.register_file("srtr_adr_2024", path, "cached")
    log.info("SRTR JSON staged: %d records from %s", len(staged), src["title"])
    return staged


def read_optn_csv_exports() -> list[dict]:
    """
    Parse optional OPTN National Data CSV exports placed in data/raw/optn_srtr/.
    Typical export layout: first column = category label, following columns = years
    (OPTN sometimes adds a 'To Date' column, which is skipped).
    """
    staged: list[dict] = []
    files = sorted(config.RAW_OPTN_DIR.glob("optn_*.csv"))
    for path in files:
        rule = next((v for k, v in OPTN_FILE_RULES.items() if path.stem.startswith(k)), None)
        if rule is None:
            log.warning("No OPTN rule for %s - skipped", path.name)
            continue
        with open(path, newline="", encoding="utf-8-sig") as fh:
            rows = [r for r in csv.reader(fh) if any(c.strip() for c in r)]
        hdr_i = next((i for i, r in enumerate(rows)
                      if sum(bool(re.fullmatch(r"(19|20)\d{2}", c.strip())) for c in r) >= 2), None)
        if hdr_i is None:
            log.warning("No year header found in %s", path.name)
            continue
        header = rows[hdr_i]
        for r in rows[hdr_i + 1:]:
            label = r[0].strip().lower()
            measure = next((m for key, m in rule.items() if key in label), None)
            if measure is None:
                continue
            for col, cell in zip(header[1:], r[1:]):
                if not re.fullmatch(r"(19|20)\d{2}", col.strip()):
                    continue
                staged.append({
                    "dataset_id": "optn_national_data_csv",
                    "source_file": str(path.relative_to(config.ROOT)),
                    "source_table": path.stem,
                    "geography_raw": "United States",
                    "period_raw": col.strip(),
                    "period_type_raw": "calendar_year",
                    "measure_raw": measure,
                    "population_raw": "all ages",
                    "value_raw": cell,
                    "unit_raw": "count",
                    "evidence": f"{path.name}: row '{r[0].strip()}', column '{col.strip()}'",
                })
        provenance.register_file("optn_national_data_csv", path, "cached")
    if not files:
        provenance.register_file("optn_national_data_csv", None, "missing")
    return staged


def acquire(offline: bool = False) -> list[dict]:
    """Entry point used by run_pipeline.py."""
    return read_srtr_json() + read_optn_csv_exports()
