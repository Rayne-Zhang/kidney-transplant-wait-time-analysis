"""
provenance.py - records where every input came from.

Requirements addressed
    FR-02  The system shall record each dataset's source, reporting period and retrieval date.
    NFR-07 Each reported indicator shall be traceable to its source dataset, reporting
           period and documented calculation.
    AC-01  All selected datasets are imported and their source and reporting period documented.

How it works
    Every acquisition module calls `register_file()` after it has saved (or found) a raw
    input file. The function hashes the file (SHA-256) so a later change to the published
    source can be detected, and appends a row to data/processed/source_manifest.csv.
    The manifest is also loaded into the `source_dataset` table.
"""

from __future__ import annotations

import csv
import hashlib
from datetime import date
from pathlib import Path

from . import config

MANIFEST_PATH = config.PROCESSED_DIR / "source_manifest.csv"
MANIFEST_FIELDS = [
    "run_id", "dataset_id", "organization", "title", "url", "source_type",
    "access_method", "reporting_period", "retrieval_date", "local_path",
    "file_sha256", "file_bytes", "status",
]

# In-memory manifest for the current run (written once at the end by `write_manifest`).
_entries: list[dict] = []


def sha256_of(path: Path) -> str:
    """Return the SHA-256 hex digest of a file (streamed, so large Excel files are fine)."""
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def register_file(dataset_id: str, local_path: Path | None, status: str,
                  retrieval_date: str | None = None) -> dict:
    """
    Record one source file in the manifest (FR-02).

    status:  'downloaded'  - fetched by the pipeline during this run
             'cached'      - already present in data/raw (e.g. manual download / prior run)
             'missing'     - optional source not available; recorded so the gap is visible
    retrieval_date: ISO date. Defaults to the registry value, else today for downloads.
    """
    meta = config.SOURCES[dataset_id]
    if retrieval_date is None:
        retrieval_date = meta.get("retrieval_date") or (
            date.today().isoformat() if status == "downloaded" else "")
    entry = {
        "run_id": config.RUN_ID,
        "dataset_id": dataset_id,
        "organization": meta["organization"],
        "title": meta["title"],
        "url": meta["url"],
        "source_type": meta["source_type"],
        "access_method": meta.get("access_method", ""),
        "reporting_period": meta.get("reporting_period", ""),
        "retrieval_date": retrieval_date,
        "local_path": str(local_path.relative_to(config.ROOT)) if local_path else "",
        "file_sha256": sha256_of(local_path) if local_path and local_path.exists() else "",
        "file_bytes": local_path.stat().st_size if local_path and local_path.exists() else 0,
        "status": status,
    }
    _entries.append(entry)
    return entry


def register_external(dataset_id: str, local_dir, sha256: str, size: int,
                      retrieval_date: str | None, status: str) -> dict:
    """
    Record a source whose original file is identified by a hash recorded at retrieval time
    (data/raw/cihi/xlsx_manifest.csv) rather than by a file present in this checkout, e.g.
    when the verified sheet extracts are used instead of the workbook itself.
    """
    meta = config.SOURCES[dataset_id]
    entry = {
        "run_id": config.RUN_ID, "dataset_id": dataset_id,
        "organization": meta["organization"], "title": meta["title"], "url": meta["url"],
        "source_type": meta["source_type"], "access_method": meta.get("access_method", ""),
        "reporting_period": meta.get("reporting_period", ""),
        "retrieval_date": retrieval_date or "",
        "local_path": str(local_dir.relative_to(config.ROOT)) if local_dir else "",
        "file_sha256": sha256, "file_bytes": size, "status": status,
    }
    _entries.append(entry)
    return entry


def entries() -> list[dict]:
    """Manifest rows collected so far in this run."""
    return list(_entries)


def dataset_meta(dataset_id: str) -> dict:
    """
    Merge the static registry entry with this run's manifest information, giving the
    row that is written to the `source_dataset` table.
    """
    meta = dict(config.SOURCES[dataset_id])
    rows = [e for e in _entries if e["dataset_id"] == dataset_id and e["status"] != "missing"]
    meta["file_sha256"] = rows[0]["file_sha256"] if len(rows) == 1 else None
    if rows and rows[0]["retrieval_date"]:
        meta["retrieval_date"] = rows[0]["retrieval_date"]
    return meta


def write_manifest() -> Path:
    """Write data/processed/source_manifest.csv for this run (overwrites previous run)."""
    with open(MANIFEST_PATH, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=MANIFEST_FIELDS)
        w.writeheader()
        w.writerows(_entries)
    return MANIFEST_PATH


def reset() -> None:
    """Clear the in-memory manifest (used by tests)."""
    _entries.clear()
