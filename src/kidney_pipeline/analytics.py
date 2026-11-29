"""
analytics.py - derived indicators (per-million-population rates).

Requirements addressed
    FR-06  Support queries for the indicators selected for the dashboard.
    FR-10  Canada-U.S. comparisons need a common unit: raw counts for two countries of very
           different size are not comparable, so donors are scaled per million population.
    NFR-07 Each derived value carries its formula, numerator source and denominator source
           in the `evidence` field (documented calculation).
    D.4.2 s.6.2  Rates are recalculated from counts - never averaged.

Population denominators come from data/raw/population/population_reference.csv
(Statistics Canada and U.S. Census Bureau). Population records go through their own
quality check: if two values exist for the same country and date, the exact published
value is used and the derived/superseded one is quarantined (logged, not used).
"""

from __future__ import annotations

import csv
import logging
import re

from . import config, provenance
from .quality import QualityReport

log = logging.getLogger(__name__)

POP_CSV = config.RAW_POPULATION_DIR / "population_reference.csv"

# derived indicator -> numerator indicator
RATE_DEFINITIONS = {
    "ca_deceased_donors_pmp": "ca_deceased_donors",
    "ca_living_donors_pmp": "ca_living_donors",
    "us_deceased_donors_pmp": "us_deceased_donors_all_organs",
    "us_living_donors_pmp": "us_living_donors_all_organs",
    "ca_kidney_transplants_pmp": "ca_kidney_transplants",
    "us_kidney_transplants_pmp": "us_kidney_transplants",
}

_PRECISION_RANK = {"exact": 0, "rounded_0.1M": 1, "derived": 2}


def _parse_population(text: str) -> float:
    """'40,097,761' -> 40097761 ; '340.1 million' -> 340100000."""
    t = text.strip().lower()
    m = re.match(r"([\d.,]+)\s*million", t)
    if m:
        return float(m.group(1).replace(",", "")) * 1_000_000
    return float(t.replace(",", ""))


def load_population(report: QualityReport) -> tuple[dict, list[dict]]:
    """
    Return ({(country, year): row}, quarantined_rows). Conflicting rows for the same
    country/date are resolved in favour of the most precise published figure.
    """
    with open(POP_CSV, newline="", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))
    for ds in sorted({r["source_key"] for r in rows}):
        provenance.register_file(ds, POP_CSV, "cached")

    by_key: dict[tuple, list[dict]] = {}
    for r in rows:
        r["population"] = _parse_population(r["population_as_published"])
        r["year"] = int(r["reference_date"][:4])
        by_key.setdefault((r["country_code"], r["year"]), []).append(r)

    chosen, quarantined = {}, []
    for key, grp in by_key.items():
        grp.sort(key=lambda r: _PRECISION_RANK.get(r["precision"], 9))
        chosen[key] = grp[0]
        for other in grp[1:]:
            reason = (f"population conflict for {key}: {other['population_as_published']} "
                      f"({other['precision']}, {other['vintage']}) superseded by "
                      f"{grp[0]['population_as_published']} ({grp[0]['precision']})")
            report.add("duplicate", "critical",
                       {"dataset_id": other["source_key"], "indicator_code": "population",
                        "geography_code": key[0], "period_label": other["reference_date"],
                        "population_group": "all ages"}, reason, "population", True)
            quarantined.append({
                "dataset_id": other["source_key"], "indicator_code": "population",
                "geography_code": key[0], "reporting_year": key[1],
                "period_label": f"JUL1-{key[1]}", "value": other["population"],
                "raw_value": other["population_as_published"],
                "source_file": str(POP_CSV.relative_to(config.ROOT)),
                "evidence": other["quote"], "quarantine_reason": reason,
            })
    return chosen, quarantined


def derive_rates(approved: list[dict], population: dict) -> list[dict]:
    """
    Compute donors per million population for every year where both the numerator
    (reporting-source value, all ages, national) and the July 1 population exist.
    """
    derived = []
    numerators = {
        (r["indicator_code"], r["reporting_year"]): r
        for r in approved
        if r.get("is_reporting_source", 1) == 1 and r["value"] is not None
        and r["population_group"] == "all ages" and r["geography_code"] in ("CA", "US")
    }
    for rate_code, num_code in RATE_DEFINITIONS.items():
        country = rate_code[:2].upper()
        for (code, year), num in numerators.items():
            if code != num_code or (country, year) not in population:
                continue
            pop = population[(country, year)]
            value = round(num["value"] / pop["population"] * 1_000_000, 2)
            derived.append({
                "dataset_id": num["dataset_id"],
                "geography_code": country,
                "country_code": country,
                "reporting_year": year,
                "period_label": f"CY{year}",
                "period_type": "calendar_year",
                "indicator_code": rate_code,
                "population_group": "all ages",
                "value": value,
                "value_status": "derived",
                "is_reporting_source": 1,
                "raw_value": None,
                "source_file": num["source_file"],
                "source_table": "derived by analytics.py",
                "evidence": (f"{num_code} {year} = {num['value']:,.0f} ({num['dataset_id']}) / "
                             f"population {pop['population_as_published']} on {pop['reference_date']} "
                             f"({pop['source_key']}) x 1,000,000"),
                "notes": "U.S. population published rounded to 0.1 million." if country == "US" else None,
                "std_issues": [],
            })
    log.info("Derived indicators computed: %d", len(derived))
    return derived
