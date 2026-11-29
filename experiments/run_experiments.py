"""
run_experiments.py - experimental evaluation reported in the D.5 Final Report (Section VII).

    python experiments/run_experiments.py            # writes experiments/results.json and figures

E1  Stage timing     : median wall time of each pipeline stage over 5 offline runs.
E2  Ablations        : what goes wrong when one integration rule is switched off
                       (source selection, same-release YoY guard, NULL-not-zero, duplicate quarantine).
E3  Scalability      : quality gate, transactional SQLite load and reporting-view queries
                       at 1x-200x the real data volume (synthetic copies of the approved rows).
E4  Index ablation   : dashboard-style filtered query with and without ix_obs_filter.

Everything runs on the offline copies in data/raw, so the numbers are reproducible.
"""

from __future__ import annotations

import json
import logging
import sqlite3
import statistics
import sys
import time
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
logging.disable(logging.CRITICAL)

from kidney_pipeline import (acquire_cihi, acquire_optn_srtr, analytics, config,  # noqa: E402
                             export_dashboard, load_sqlite, quality, scrape_policy,
                             standardize, validate)

OUT = ROOT / "experiments"
BENCH_DB = config.PROCESSED_DIR / "_bench.db"


def ms(t0: float) -> float:
    return round((time.perf_counter() - t0) * 1000, 1)


# ------------------------------------------------------------------------------------------
# E1  stage timing
# ------------------------------------------------------------------------------------------
def one_run() -> tuple[dict, dict]:
    t = {}
    t0 = time.perf_counter()
    staged, table_issues = acquire_cihi.acquire(offline=True)
    staged += acquire_optn_srtr.acquire(offline=True)
    policy = scrape_policy.acquire(offline=True)
    t["acquire"] = ms(t0)

    t0 = time.perf_counter()
    records = standardize.standardize(staged)
    t["standardize"] = ms(t0)

    t0 = time.perf_counter()
    report = quality.QualityReport()
    approved, quarantined = quality.run_checks(records, report)
    approved = quality.select_reporting_source(approved, report)
    t["quality_gate"] = ms(t0)

    t0 = time.perf_counter()
    population, pq = analytics.load_population(report)
    derived = analytics.derive_rates(approved, population)
    d_ok, d_bad = quality.run_checks(derived, report)
    approved += d_ok
    quarantined += pq + d_bad
    t["derive_rates"] = ms(t0)

    t0 = time.perf_counter()
    load_sqlite.load(approved, policy, report, len(staged), len(quarantined), path=BENCH_DB)
    t["load_sqlite"] = ms(t0)

    t0 = time.perf_counter()
    conn = load_sqlite.connect(BENCH_DB)
    export_dashboard.build_payload(conn)
    conn.close()
    t["export_payload"] = ms(t0)

    t0 = time.perf_counter()
    validate.run(db_path=BENCH_DB)
    t["validate"] = ms(t0)
    ctx = {"staged": len(staged), "records": records, "approved": approved,
           "quarantined": len(quarantined), "issues": len(report.issues), "policy": policy}
    return t, ctx


def e1(runs: int = 5) -> tuple[dict, dict]:
    times = defaultdict(list)
    ctx = None
    for _ in range(runs):
        t, ctx = one_run()
        for k, v in t.items():
            times[k].append(v)
    med = {k: statistics.median(v) for k, v in times.items()}
    med["total"] = round(sum(med.values()), 1)
    return med, ctx


# ------------------------------------------------------------------------------------------
# E2  ablations on the real data
# ------------------------------------------------------------------------------------------
def e2(records: list[dict]) -> dict:
    out = {}
    report = quality.QualityReport()
    approved, _ = quality.run_checks(records, report)

    # A1 - no source selection: every approved source row would reach the reports
    groups = defaultdict(list)
    for r in approved:
        groups[(r["indicator_code"], r["geography_code"], r["period_label"], r["population_group"])].append(r)
    multi = {k: g for k, g in groups.items() if len(g) > 1}
    conflicting = {k: g for k, g in multi.items() if len({x["value"] for x in g}) > 1}
    worst = None
    for k, g in multi.items():
        vals = [x["value"] for x in g if x["value"] is not None]
        if len(vals) > 1:
            inflation = (sum(vals) - vals[0]) / vals[0] * 100 if vals[0] else 0
            if worst is None or inflation > worst[1]:
                worst = (k, round(inflation, 1), len(vals))
    out["A1_no_source_selection"] = {
        "keys_with_multiple_sources": len(multi),
        "keys_with_conflicting_values": len(conflicting),
        "extra_rows_double_counted": sum(len(g) - 1 for g in multi.values()),
        "worst_sum_inflation_pct": worst[1] if worst else 0,
        "worst_key": list(worst[0]) if worst else None,
    }

    # A2 - YoY without the same-release guard, on the selected reporting series
    sel = quality.select_reporting_source([dict(r) for r in approved], quality.QualityReport())
    rep = [r for r in sel if r.get("is_reporting_source") == 1 and r["value"] is not None]
    series = defaultdict(list)
    for r in rep:
        series[(r["indicator_code"], r["geography_code"], r["population_group"])].append(r)
    naive = guarded = cross = 0
    examples = []
    for k, s in series.items():
        s.sort(key=lambda r: r["reporting_year"])
        for a, b in zip(s, s[1:]):
            if b["reporting_year"] != a["reporting_year"] + 1 or not a["value"]:
                continue
            naive += 1
            if a["dataset_id"] == b["dataset_id"]:
                guarded += 1
            else:
                cross += 1
                if k[0] == "ca_kidney_transplants" and k[1] == "CA":
                    examples.append({"series": k[0], "from": a["reporting_year"], "to": b["reporting_year"],
                                     "naive_pct": round((b["value"] - a["value"]) / a["value"] * 100, 1),
                                     "prev_source": a["dataset_id"], "curr_source": b["dataset_id"]})
    out["A2_no_same_release_yoy_guard"] = {"yoy_values_naive": naive, "yoy_values_guarded": guarded,
                                           "cross_release_yoy_suppressed": cross, "examples": examples}

    # A3 - zero-fill instead of NULL for missing cells
    missing = [r for r in approved if r["value"] is None]
    out["A3_zero_fill"] = {"missing_cells": len(missing),
                           "indicators": sorted({r["indicator_code"] for r in missing}),
                           "note": "each would load as 0 and pull national/provincial minima and averages down"}

    # A4 - no duplicate quarantine: the population file holds two different Canada totals for
    # the same date; without quarantine either could become the per-million denominator.
    pq_report = quality.QualityReport()
    _, pop_quarantine = analytics.load_population(pq_report)
    conflicts = [{"geography": q.get("geography_code"), "period": q.get("period_label"),
                  "value": q.get("value"), "reason": q.get("quarantine_reason")} for q in pop_quarantine]
    out["A4_no_duplicate_quarantine"] = {"quarantined_population_rows": conflicts}
    return out


# ------------------------------------------------------------------------------------------
# E3 / E4  scalability and index ablation
# ------------------------------------------------------------------------------------------
QUERIES = {
    "report_view_scan": "SELECT COUNT(*) FROM vw_observation_report",
    "kpi_latest": "SELECT COUNT(*) FROM vw_kpi_latest",
    "yoy_window": "SELECT COUNT(*) FROM vw_yoy_change",
    "kpi_latest_window_rewrite": ("SELECT COUNT(*) FROM (SELECT ROW_NUMBER() OVER (PARTITION BY geography_code, "
                                  "indicator_code, population_group ORDER BY reporting_year DESC) AS rn "
                                  "FROM vw_observation_report WHERE value IS NOT NULL) t WHERE rn = 1"),
    "dashboard_filter": ("SELECT COUNT(*) FROM observation o JOIN geography g ON g.geography_id = o.geography_id "
                         "JOIN reporting_period p ON p.period_id = o.period_id "
                         "WHERE g.geography_code = 'CA-ON' AND p.reporting_year BETWEEN 2018 AND 2025"),
}


def time_query(conn, sql, reps=5):
    best = []
    for _ in range(reps):
        t0 = time.perf_counter()
        conn.execute(sql).fetchall()
        best.append((time.perf_counter() - t0) * 1000)
    return round(statistics.median(best), 2)


def e3(approved: list[dict], policy: list[dict], scales=(1, 10, 50, 100, 200)) -> list[dict]:
    rows = []
    for s in scales:
        data = []
        for i in range(s):
            for r in approved:
                c = dict(r)
                if i:
                    c["population_group"] = f"{r['population_group']} #{i}"
                data.append(c)
        report = quality.QualityReport()
        t0 = time.perf_counter()
        ok, bad = quality.run_checks(data, report)
        ok = quality.select_reporting_source(ok, report)
        t_gate = ms(t0)
        t0 = time.perf_counter()
        load_sqlite.load(ok, policy, report, len(data), len(bad), path=BENCH_DB)
        t_load = ms(t0)
        conn = load_sqlite.connect(BENCH_DB)
        q = {k: time_query(conn, v) for k, v in QUERIES.items()}
        q["kpi_rows_view_vs_rewrite"] = [conn.execute(QUERIES["kpi_latest"]).fetchone()[0],
                                         conn.execute(QUERIES["kpi_latest_window_rewrite"]).fetchone()[0]]
        conn.execute("DROP INDEX IF EXISTS ix_obs_filter")
        q["dashboard_filter_no_index"] = time_query(conn, QUERIES["dashboard_filter"])
        n = conn.execute("SELECT COUNT(*) FROM observation").fetchone()[0]
        plan = conn.execute("EXPLAIN QUERY PLAN SELECT o.value FROM observation o JOIN indicator i ON i.indicator_id = o.indicator_id "
                            "JOIN geography g ON g.geography_id = o.geography_id JOIN reporting_period p ON p.period_id = o.period_id "
                            "JOIN category c ON c.category_id = o.category_id WHERE i.indicator_code='ca_kidney_transplants' "
                            "AND g.geography_code='CA' AND p.period_label='CY2024' AND c.category_label='all ages' "
                            "AND o.dataset_id='cihi_xlsx_historical_1981_2024'").fetchall()
        q["reconcile_lookup_plan"] = " | ".join(r[-1] for r in plan)
        conn.close()
        rows.append({"scale": s, "observations": n, "quality_gate_ms": t_gate, "load_ms": t_load,
                     "gate_rows_per_s": round(len(data) / (t_gate / 1000)),
                     "load_rows_per_s": round(n / (t_load / 1000)), **{(f"q_{k}_ms" if isinstance(v, float) else k): v for k, v in q.items()},
                     "db_mb": round(BENCH_DB.stat().st_size / 1e6, 2)})
        print("scale", s, rows[-1], flush=True)
    return rows


def figures(scal: list[dict]) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    plt.rcParams.update({"font.family": "serif", "font.size": 8})
    x = [r["observations"] for r in scal]
    fig, ax = plt.subplots(figsize=(3.4, 2.3))
    ax.loglog(x, [r["quality_gate_ms"] for r in scal], "o-", label="Quality gate")
    ax.loglog(x, [r["load_ms"] for r in scal], "s-", label="Transactional load + reconciliation")
    ax.loglog(x, [r["q_yoy_window_ms"] for r in scal], "^-", label="vw_yoy_change (window)")
    ax.loglog(x, [r["q_dashboard_filter_ms"] for r in scal], "d-", label="Filtered query (indexed)")
    ax.set_xlabel("Observations loaded")
    ax.set_ylabel("Time (ms)")
    ax.grid(True, which="both", lw=0.3, alpha=0.5)
    ax.legend(fontsize=6.5, frameon=False)
    fig.tight_layout()
    fig.savefig(OUT / "fig_scalability.pdf")
    fig.savefig(OUT / "fig_scalability.png", dpi=200)


def main():
    med, ctx = e1()
    print("E1", med, flush=True)
    abl = e2(ctx["records"])
    print("E2", json.dumps(abl, indent=1), flush=True)
    scal = e3(ctx["approved"], ctx["policy"])
    figures(scal)
    res = {"E1_stage_ms_median_of_5": med, "context": {k: ctx[k] for k in ("staged", "quarantined", "issues")},
           "approved": len(ctx["approved"]), "E2_ablations": abl, "E3_E4_scalability": scal,
           "environment": {"python": sys.version.split()[0], "sqlite": sqlite3.sqlite_version}}
    (OUT / "results.json").write_text(json.dumps(res, indent=2), encoding="utf-8")
    if BENCH_DB.exists():
        BENCH_DB.unlink()


if __name__ == "__main__":
    main()
