"""
load_mysql.py - loads validated data into MySQL 8 (primary storage).

Requirements addressed
    FR-05  The system shall store validated, structured data in a MySQL database.
    NFR-06 Schema keys/constraints (sql/schema.sql) are enforced by InnoDB.
    D.4.2 s.8.2  "Parameterized database operations using the approved connector;
           transactional loads; separate staging and approved data."
    D.4.2 s.8.3  Credentials are read from environment variables / .env (see
           docs/database_connection.md) - never written in code or committed to Git.

Connector
    PyMySQL (pure Python, `pip install PyMySQL`) is used by default. If it is not
    installed, mysql-connector-python is tried. Both use the '%s' placeholder style.

Usage
    python run_pipeline.py --db mysql        (whole pipeline)
"""

from __future__ import annotations

import logging

from . import config
from .db_common import integrity_checks, load_all, split_sql

log = logging.getLogger(__name__)


def _connect(database: str | None):
    """Return a DB-API connection to the configured MySQL server (autocommit off)."""
    params = dict(config.MYSQL)
    if database is None:
        params.pop("database")
    try:
        import pymysql
        return pymysql.connect(host=params["host"], port=params["port"], user=params["user"],
                               password=params["password"], database=params.get("database"),
                               charset="utf8mb4", autocommit=False)
    except ImportError:
        import mysql.connector
        return mysql.connector.connect(**params, autocommit=False)


def create_schema() -> None:
    """
    Execute sql/schema.sql statement by statement (it creates the database itself).
    DDL statements auto-commit in MySQL, which is why the schema runs before the
    transactional data load.
    """
    conn = _connect(database=None)
    try:
        cur = conn.cursor()
        for stmt in split_sql((config.SQL_DIR / "schema.sql").read_text(encoding="utf-8")):
            cur.execute(stmt)
        conn.commit()
    finally:
        conn.close()


def load(approved, policy_items, report, n_staged, n_quarantined) -> dict:
    """Rebuild the MySQL schema and load the approved data in one transaction."""
    create_schema()
    conn = _connect(config.MYSQL["database"])
    try:
        summary = load_all(conn, "%s", approved, policy_items, report, n_staged, n_quarantined)
        summary["integrity"] = integrity_checks(conn)
        cur = conn.cursor()
        cur.execute("SELECT VERSION()")
        summary["engine"] = f"MySQL {cur.fetchone()[0]}"
        log.info("MySQL load complete: %s", summary)
        return summary
    finally:
        conn.close()
