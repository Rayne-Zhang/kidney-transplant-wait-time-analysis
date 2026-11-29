"""
tests/test_pipeline.py - automated tests (pytest) for the data pipeline.

Run:  python -m pytest -q          (from the repository root)

Each test names the requirement / acceptance criterion it evidences.
Synthetic records used here are TEST FIXTURES ONLY - they exercise the quality gate's
failure paths and are never written to data/ or loaded into the database.
"""

import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from kidney_pipeline import config, quality, standardize  # noqa: E402
from kidney_pipeline.db_common import split_sql  # noqa: E402


# ----------------------------------------------------------------------------- FR-04
@pytest.mark.parametrize("raw,code", [
    ("Ontario", "CA-ON"), ("Que.", "CA-QC"), ("B.C.", "CA-BC"), ("Québec", "CA-QC"),
    ("Newfoundland and Labrador*", "CA-NL"), ("United States", "US"), ("Canada", "CA"),
])
def test_geography_normalization(raw, code):
    """FR-04 / AC-03: geographic labels are standardized to ISO-style codes."""
    assert standardize.normalize_geography(raw) == code


@pytest.mark.parametrize("raw,value,status", [
    ("4,021", 4021.0, "reported"), (151, 151.0, "reported"), ("71", 71.0, "reported"),
    ("x", None, "suppressed"), ("—", None, "missing"), ("", None, "missing"),
])
def test_parse_value_never_zero_fills(raw, value, status):
    """D.4.1 s.6: missing/suppressed stay NULL with a status - never converted to 0."""
    v, s, _ = standardize.parse_value(raw)
    assert v == value and s == status


def _rec(**kw):
    base = dict(dataset_id="cihi_annual_2014_2023", geography_code="CA", country_code="CA",
                reporting_year=2020, period_label="CY2020", period_type="calendar_year",
                indicator_code="ca_deceased_donors", population_group="all ages",
                value=100.0, value_status="reported", raw_value="100", std_issues=[],
                source_file="test", source_table="test", evidence="test", notes=None)
    base.update(kw)
    return base


# ----------------------------------------------------------------------------- FR-03 / NFR-01
def test_quality_gate_quarantines_bad_records():
    """FR-03, NFR-01, AC-02: format, range, FK and required-field failures are quarantined."""
    recs = [
        _rec(),                                                     # good
        _rec(reporting_year=2021, period_label="CY2021", value=-5),  # negative count
        _rec(reporting_year=2022, period_label="CY2022", std_issues=["unparseable value 'abc'"]),
        _rec(reporting_year=2019, period_label="CY2019", geography_code="US", country_code="US"),
        _rec(reporting_year=2018, period_label="CY2018", indicator_code=None),
    ]
    rep = quality.QualityReport()
    ok, bad = quality.run_checks(recs, rep)
    assert len(ok) == 1 and len(bad) == 4
    checks = {i["check_name"] for i in rep.issues if i["severity"] == "critical"}
    assert {"range", "format", "foreign_key", "required_field"} <= checks


def test_duplicates_exact_removed_conflicting_quarantined():
    """FR-03 / NFR-06: exact duplicates are de-duplicated; conflicting ones quarantined."""
    rep = quality.QualityReport()
    ok, bad = quality.run_checks([_rec(), _rec()], rep)
    assert len(ok) == 1 and not bad
    rep = quality.QualityReport()
    ok, bad = quality.run_checks([_rec(), _rec(value=101.0)], rep)
    assert not ok and len(bad) == 2


def test_missing_value_kept_as_null_with_warning():
    """D.4.1 s.6: a suppressed value is loaded as NULL and logged as a warning."""
    rep = quality.QualityReport()
    ok, bad = quality.run_checks([_rec(value=None, value_status="suppressed", raw_value="x")], rep)
    assert len(ok) == 1 and ok[0]["value"] is None
    assert any(i["check_name"] == "missing_value" for i in rep.issues)


def test_eskd_reconciliation_detects_bad_total():
    """D.4.2 7.1 reconciliation: total must equal the sum of its components."""
    recs = [_rec(indicator_code="ca_incident_eskd_hemodialysis", value=10.0),
            _rec(indicator_code="ca_incident_eskd_peritoneal", value=5.0),
            _rec(indicator_code="ca_incident_eskd_preemptive_tx", value=1.0),
            _rec(indicator_code="ca_incident_eskd_total", value=99.0)]
    rep = quality.QualityReport()
    ok, bad = quality.run_checks(recs, rep)
    assert len(bad) == 1 and bad[0]["indicator_code"] == "ca_incident_eskd_total"


# ----------------------------------------------------------------------------- NFR-06 schema
@pytest.fixture()
def db():
    conn = sqlite3.connect(":memory:")
    conn.execute("PRAGMA foreign_keys = ON")
    conn.executescript((ROOT / "sql" / "schema_sqlite.sql").read_text(encoding="utf-8"))
    yield conn
    conn.close()


def test_schema_rejects_orphan_foreign_key(db):
    """NFR-06 / AC-04: an observation pointing to a non-existent geography is rejected."""
    with pytest.raises(sqlite3.IntegrityError):
        db.execute("""INSERT INTO observation (dataset_id, geography_id, period_id, indicator_id,
                      category_id, value, value_status) VALUES ('nope', 999, 1, 1, 1, 5, 'reported')""")


def test_schema_rejects_zero_filled_missing(db):
    """NFR-06: CHECK forbids a 'missing' status with a non-NULL value."""
    db.execute("INSERT INTO source_dataset (dataset_id, organization, title, url, source_type) "
               "VALUES ('d','o','t','https://x','csv')")
    db.execute("INSERT INTO geography (geography_code, geography_name, geography_level, country_code) "
               "VALUES ('CA','Canada','country','CA')")
    db.execute("INSERT INTO reporting_period (period_label, period_type, reporting_year, start_date, end_date) "
               "VALUES ('CY2020','calendar_year',2020,'2020-01-01','2020-12-31')")
    db.execute("INSERT INTO indicator (indicator_code, country_code, name, definition, population, unit, "
               "aggregation_rule, domain) VALUES ('i','CA','n','d','p','u','a','donor')")
    db.execute("INSERT INTO category (category_dimension, category_label) VALUES ('age_group','all ages')")
    with pytest.raises(sqlite3.IntegrityError):
        db.execute("INSERT INTO observation (dataset_id, geography_id, period_id, indicator_id, category_id, "
                   "value, value_status) VALUES ('d',1,1,1,1,0,'missing')")


def test_mysql_schema_parses_into_statements():
    """NFR-09: schema.sql splits cleanly into statements for the MySQL loader."""
    stmts = split_sql((ROOT / "sql" / "schema.sql").read_text(encoding="utf-8"))
    assert sum(s.upper().startswith("CREATE TABLE") for s in stmts) == 10
    assert sum(s.upper().startswith("CREATE VIEW") for s in stmts) == 7


# ----------------------------------------------------------------------------- end-to-end
def test_built_database_passes_integrity_checks():
    """AC-04 / AC-13: the database produced by run_pipeline.py has no orphan or duplicate keys."""
    if not config.SQLITE_PATH.exists():
        pytest.skip("run `python run_pipeline.py` first")
    from kidney_pipeline.db_common import integrity_checks
    conn = sqlite3.connect(config.SQLITE_PATH)
    assert all(v == 0 for v in integrity_checks(conn).values())
    conn.close()


def test_no_identifiable_patient_fields():
    """NFR-05 / AC-14: no column in the database can hold person-level identifiers."""
    if not config.SQLITE_PATH.exists():
        pytest.skip("run `python run_pipeline.py` first")
    conn = sqlite3.connect(config.SQLITE_PATH)
    cols = {r[1].lower() for t in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
            for r in conn.execute(f"PRAGMA table_info('{t[0]}')")}
    conn.close()
    forbidden = {"patient_id", "name_first", "name_last", "health_card", "dob", "date_of_birth",
                 "postal_code", "mrn", "sin", "ssn"}
    assert not (cols & forbidden)


# ----------------------------------------------------------------------------- FR-01 / FR-14
def test_policy_scraper_extracts_coded_excerpts():
    """FR-01 / FR-14: BeautifulSoup parser keeps policy paragraphs, drops navigation, codes topics."""
    from kidney_pipeline.scrape_policy import extract_excerpts
    html = """<html><head><title>Organ donation</title></head><body><nav>Menu home contact register</nav>
      <p>Under the new law you will be seen as having consented to organ donation unless you opt out.</p>
      <p>You can register your decision online or at a Service office near you today.</p>
      <p>Short.</p></body></html>"""
    title, ex = extract_excerpts(html)
    assert title == "Organ donation"
    topics = [e["suggested_topic"] for e in ex]
    assert topics == ["Consent model", "Registration channel"]


# ----------------------------------------------------------------------------- CIHI Excel tables
def test_cihi_table_1a_provinces_add_up_and_kidney_columns_only():
    """FR-03 / FR-04: kidney transplants sum only kidney columns; provinces add up to Canada."""
    from kidney_pipeline import cihi_tables
    from kidney_pipeline.acquire_cihi import EXTRACT_DIR, _grid_from_tsv
    grid = _grid_from_tsv(EXTRACT_DIR / "summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en__Table_1A.tsv")
    issues = []
    recs = cihi_tables.parse_table_1a(grid, "cihi_xlsx_summary_2025", "x.xlsx", 2025, issues)
    kid = {r["geography_raw"]: r["value_raw"] for r in recs if r["measure_raw"] == "ca_kidney_transplants"}
    assert kid["Ontario"] == 26 + 743 + 0 + 3          # single ped + adult + en bloc ped + adult
    assert kid["Canada"] == sum(v for g, v in kid.items() if g != "Canada")
    assert any(i[0] == "reconciliation_ok" for i in issues)
    assert not any(i[0] == "reconciliation" for i in issues)


def test_cihi_not_applicable_cells_are_not_zero():
    """D.4.2 6.2: 'n/a' and '—' are not applicable/missing, never 0."""
    from kidney_pipeline.cihi_tables import _num
    assert _num("n/a") is None and _num("—") is None and _num("") is None and _num("12") == 12.0
