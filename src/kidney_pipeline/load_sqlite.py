"""
load_sqlite.py - SQLite fallback loader (no database server required).

Purpose
    Lets a grader or team member reproduce the full workflow with nothing but Python
    (sqlite3 is in the standard library). The schema in sql/schema_sqlite.sql is a
    line-for-line port of sql/schema.sql (same tables, keys, constraints and views), so
    the dashboard export and validation scripts behave identically on either engine.

Requirements addressed
    FR-05  (fallback path) validated data stored in a relational database.
    NFR-06 PRAGMA foreign_keys = ON makes SQLite enforce every FOREIGN KEY.
    NFR-09 Reproducible from a fresh clone.

Output
    data/processed/kidney.db
"""

from __future__ import annotations

import logging
import sqlite3
from pathlib import Path

from . import config
from .db_common import integrity_checks, load_all

log = logging.getLogger(__name__)


def connect(path: Path = config.SQLITE_PATH) -> sqlite3.Connection:
    """Open the SQLite database with foreign-key enforcement switched on."""
    conn = sqlite3.connect(path)
    conn.execute("PRAGMA foreign_keys = ON")
    return conn


def create_schema(conn: sqlite3.Connection) -> None:
    """(Re)build all tables and views from sql/schema_sqlite.sql."""
    conn.executescript((config.SQL_DIR / "schema_sqlite.sql").read_text(encoding="utf-8"))


def load(approved, policy_items, report, n_staged, n_quarantined,
         path: Path = config.SQLITE_PATH) -> dict:
    """Rebuild the SQLite database and load the approved data transactionally."""
    if path.exists():
        path.unlink()           # full rebuild each run = deterministic, reproducible output
    conn = connect(path)
    try:
        create_schema(conn)
        summary = load_all(conn, "?", approved, policy_items, report, n_staged, n_quarantined)
        summary["integrity"] = integrity_checks(conn)
        summary["engine"] = f"SQLite {sqlite3.sqlite_version}"
        summary["path"] = str(path.relative_to(config.ROOT))
        log.info("SQLite load complete: %s", summary)
        return summary
    finally:
        conn.close()
