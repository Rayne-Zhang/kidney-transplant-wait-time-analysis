"""
config.py - central configuration for the pipeline.

Requirements addressed
    NFR-09 Maintainability : every path is defined once, relative to the repository root,
                             so the workflow is reproducible from a fresh clone.
    D.4.2 section 8.3      : credentials are read from environment variables (or a local
                             .env file that is git-ignored), never hard-coded.
"""

from __future__ import annotations

import json
import os
from datetime import datetime, timezone
from pathlib import Path

# --------------------------------------------------------------------------------------
# Repository layout
# --------------------------------------------------------------------------------------
# src/kidney_pipeline/config.py -> parents[2] is the repository root.
ROOT = Path(__file__).resolve().parents[2]

CONFIG_DIR = ROOT / "config"
DATA_DIR = ROOT / "data"
RAW_DIR = DATA_DIR / "raw"
PROCESSED_DIR = DATA_DIR / "processed"
QUARANTINE_DIR = DATA_DIR / "quarantine"
SQL_DIR = ROOT / "sql"
DASHBOARD_DIR = ROOT / "dashboard"
LOG_DIR = ROOT / "logs"

RAW_CIHI_XLSX_DIR = RAW_DIR / "cihi"
RAW_CIHI_HTML_DIR = RAW_DIR / "cihi_html_extracts"
RAW_OPTN_DIR = RAW_DIR / "optn_srtr"
RAW_POPULATION_DIR = RAW_DIR / "population"
RAW_POLICY_DIR = RAW_DIR / "policy"

SQLITE_PATH = PROCESSED_DIR / "kidney.db"

for _d in (PROCESSED_DIR, QUARANTINE_DIR, LOG_DIR, RAW_CIHI_XLSX_DIR, RAW_POLICY_DIR):
    _d.mkdir(parents=True, exist_ok=True)

# --------------------------------------------------------------------------------------
# Registries (single source of truth for sources, indicators and comparison rules)
# --------------------------------------------------------------------------------------

def load_json(name: str) -> dict:
    """Load a JSON registry from the config/ folder."""
    with open(CONFIG_DIR / name, encoding="utf-8") as fh:
        return json.load(fh)


SOURCES = {d["dataset_id"]: d for d in load_json("sources.json")["datasets"]}
INDICATORS = {i["indicator_code"]: i for i in load_json("indicators.json")["indicators"]}
COMPARISON_RULES = load_json("comparison_rules.json")

# --------------------------------------------------------------------------------------
# Run identity - every ETL run gets a UTC timestamp id written to etl_run / dq_issue
# --------------------------------------------------------------------------------------
RUN_ID = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")

# HTTP etiquette for acquisition and scraping (NFR-10 Compliance)
HTTP_HEADERS = {
    "User-Agent": "BSMM8730-Group6-KidneyResearch/1.0 (academic project; contact via GitHub repo)"
}
HTTP_TIMEOUT = 30  # seconds


# --------------------------------------------------------------------------------------
# Database settings (MySQL). Read from environment / .env - never commit real values.
# --------------------------------------------------------------------------------------

def _load_dotenv(path: Path = ROOT / ".env") -> None:
    """Minimal .env reader so python-dotenv is not a hard dependency."""
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


_load_dotenv()

MYSQL = {
    "host": os.getenv("MYSQL_HOST", "localhost"),
    "port": int(os.getenv("MYSQL_PORT", "3306")),
    "user": os.getenv("MYSQL_USER", "root"),
    "password": os.getenv("MYSQL_PASSWORD", ""),
    "database": os.getenv("MYSQL_DATABASE", "kidney_prod_db"),
}
