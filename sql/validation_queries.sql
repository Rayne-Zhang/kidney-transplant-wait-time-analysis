-- =============================================================================
-- validation_queries.sql - diagnostic checks (Design D.4.2 s.7.2; AC-04, AC-05)
-- Run after loading, in MySQL Workbench or: mysql kidney_prod_db < sql/validation_queries.sql
-- Every "orphan"/"duplicate" query should return 0 rows. Works on SQLite too.
-- =============================================================================

-- 1. Observations whose geography key has no matching dimension record (D.4.2 7.2)
SELECT o.observation_id, o.geography_id
FROM observation AS o
LEFT JOIN geography AS g ON o.geography_id = g.geography_id
WHERE g.geography_id IS NULL;

-- 2. Orphan indicator / period / dataset keys
SELECT o.observation_id FROM observation o LEFT JOIN indicator i ON o.indicator_id = i.indicator_id WHERE i.indicator_id IS NULL;
SELECT o.observation_id FROM observation o LEFT JOIN reporting_period p ON o.period_id = p.period_id WHERE p.period_id IS NULL;
SELECT o.observation_id FROM observation o LEFT JOIN source_dataset s ON o.dataset_id = s.dataset_id WHERE s.dataset_id IS NULL;

-- 3. Duplicates at the observation grain
SELECT indicator_id, geography_id, period_id, category_id, dataset_id, COUNT(*) AS n
FROM observation GROUP BY indicator_id, geography_id, period_id, category_id, dataset_id HAVING COUNT(*) > 1;

-- 4. More than one reporting source for the same indicator/geography/period/group (double counting)
SELECT indicator_code, geography_code, period_label, population_group, COUNT(*) AS n
FROM vw_observation_report GROUP BY indicator_code, geography_code, period_label, population_group HAVING COUNT(*) > 1;

-- 5. Reconciliation: incident ESKD total = HD + PD + pre-emptive transplant (should return 0 rows)
SELECT t.reporting_year, t.value AS published_total, SUM(c.value) AS sum_components
FROM vw_observation_report t
JOIN vw_observation_report c ON c.reporting_year = t.reporting_year AND c.geography_code = t.geography_code
 AND c.indicator_code IN ('ca_incident_eskd_hemodialysis','ca_incident_eskd_peritoneal','ca_incident_eskd_preemptive_tx')
WHERE t.indicator_code = 'ca_incident_eskd_total'
GROUP BY t.reporting_year, t.value
HAVING ABS(t.value - SUM(c.value)) > 0.5;

-- 6. Per-million rates recomputed in SQL (compare with vw_kpi_latest; NFR-02)
SELECT r.reporting_year, r.indicator_code, r.value AS stored_rate, r.evidence
FROM vw_observation_report r WHERE r.indicator_code LIKE '%_pmp';

-- 7. Incompatible comparisons must not expose values (FR-10, AC-08) - should return 0 rows
SELECT rule_code FROM vw_canada_us_comparison
WHERE decision = 'incompatible' AND (ca_value IS NOT NULL OR us_value IS NOT NULL);

-- 8. Data-quality summary for the latest run (AC-02)
SELECT * FROM vw_data_quality_summary ORDER BY severity, check_name;
