"""
kidney_pipeline - data pipeline for BSMM 8730 Group 6
"Why Are Patients Waiting So Long to Get New Kidneys in Canada?"

Module map (requirement IDs from D.4.1 User Requirements):

    config.py            paths, registries, DB settings from environment (NFR-09, D.4.2 8.3)
    provenance.py        source manifest: URL, period, retrieval date, SHA-256 (FR-02, NFR-07)
    acquire_cihi.py      CIHI Excel/CSV + HTML-table extracts (FR-01)
    acquire_optn_srtr.py OPTN/SRTR JSON + optional OPTN CSV exports (FR-01)
    scrape_policy.py     Requests/BeautifulSoup provincial policy scraper (FR-01, FR-14)
    standardize.py       field names, geography codes, periods, units (FR-04)
    quality.py           missing / duplicate / format / range / FK checks, quarantine (FR-03, NFR-01)
    analytics.py         derived indicators (per-million rates) (FR-06, FR-10)
    db_common.py         shared, parameterized, transactional loader logic (FR-05, NFR-06)
    load_mysql.py        MySQL 8 loader (FR-05)
    load_sqlite.py       SQLite fallback loader (no server required)
    validate.py          independent recalculation and reconciliation (NFR-02, AC-05)
    export_dashboard.py  exports reporting views to the web dashboard (FR-07..FR-13)
"""

__version__ = "1.0.0"
