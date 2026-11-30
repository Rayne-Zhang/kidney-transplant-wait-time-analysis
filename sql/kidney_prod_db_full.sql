-- =============================================================================
-- kidney_prod_db_full.sql  -  MySQL 8.0: schema + REAL data, one file
-- BSMM 8730 Group 6 - Why Are Patients Waiting So Long to Get New Kidneys in Canada?
--
-- All rows come from cited public sources (CIHI, OPTN/SRTR, Statistics Canada,
-- U.S. Census Bureau) via the project pipeline (run_pipeline.py). No synthetic data.
-- Source of each value: see observation.evidence and table source_dataset.
--
-- How to run in MySQL Workbench: open this file, then Query > Execute (All)
-- (the plain lightning bolt, not the one with the cursor). Creates/rebuilds
-- the database kidney_prod_db. Separate from kidney_wait_final / kidney_wait_demo.
-- =============================================================================
-- =============================================================================
-- schema.sql  -  MySQL 8.0 database definition
-- Project : Why Are Patients Waiting So Long to Get New Kidneys in Canada?
-- Course  : BSMM 8730 - Data Acquisition and Management, Group 6
--
-- Implements the observation-based data model of Design D.4.2 section 6:
--   SourceDataset, Geography, ReportingPeriod, Indicator, Category,
--   Observation, PolicyContext, ComparisonRule  (+ ETL run log and DQ issue log)
--
-- Requirement traceability
--   FR-05  validated, structured data stored in MySQL
--   FR-06  reporting views that answer the dashboard's indicator queries
--   FR-10  comparison_rule table + vw_canada_us_comparison gate Canada-U.S. views
--   FR-11  vw_sources_definitions exposes sources, periods, definitions
--   NFR-01 CHECK constraints + dq_issue log (data quality)
--   NFR-06 primary keys, foreign keys, UNIQUE grain constraint (data integrity)
--   NFR-07 every observation references its dataset, period and indicator
--
-- Usage:   mysql -u <user> -p < sql/schema.sql
--          (or run it in MySQL Workbench; the Python loader also executes it)
-- A SQLite-compatible copy lives in sql/schema_sqlite.sql.
-- =============================================================================

CREATE DATABASE IF NOT EXISTS kidney_prod_db
  CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE kidney_prod_db;

-- Drop views first, then tables in reverse dependency order (idempotent rebuild).
DROP VIEW IF EXISTS vw_data_quality_summary;
DROP VIEW IF EXISTS vw_policy_context;
DROP VIEW IF EXISTS vw_sources_definitions;
DROP VIEW IF EXISTS vw_canada_us_comparison;
DROP VIEW IF EXISTS vw_kpi_latest;
DROP VIEW IF EXISTS vw_yoy_change;
DROP VIEW IF EXISTS vw_observation_report;

DROP TABLE IF EXISTS dq_issue;
DROP TABLE IF EXISTS etl_run;
DROP TABLE IF EXISTS comparison_rule;
DROP TABLE IF EXISTS policy_context;
DROP TABLE IF EXISTS observation;
DROP TABLE IF EXISTS category;
DROP TABLE IF EXISTS indicator;
DROP TABLE IF EXISTS reporting_period;
DROP TABLE IF EXISTS geography;
DROP TABLE IF EXISTS source_dataset;

-- -----------------------------------------------------------------------------
-- 1. source_dataset : provenance of each source extract (FR-02, NFR-07)
-- -----------------------------------------------------------------------------
CREATE TABLE source_dataset (
    dataset_id        VARCHAR(64)   NOT NULL,
    organization      VARCHAR(200)  NOT NULL,
    title             VARCHAR(400)  NOT NULL,
    url               VARCHAR(500)  NOT NULL,
    source_type       VARCHAR(40)   NOT NULL,
    access_method     VARCHAR(300)  NULL,
    reporting_period  VARCHAR(120)  NULL,
    retrieval_date    DATE          NULL,
    coverage_note     TEXT          NULL,
    terms             VARCHAR(300)  NULL,
    file_sha256       CHAR(64)      NULL,
    loaded_at         DATETIME      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_source_dataset PRIMARY KEY (dataset_id),
    CONSTRAINT ck_source_url CHECK (url LIKE 'http%')
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 2. geography : country / province-territory / state (FR-04, FR-08)
-- -----------------------------------------------------------------------------
CREATE TABLE geography (
    geography_id        INT          NOT NULL AUTO_INCREMENT,
    geography_code      VARCHAR(10)  NOT NULL,          -- ISO-style code, e.g. CA, CA-ON, US
    geography_name      VARCHAR(100) NOT NULL,
    geography_level     VARCHAR(20)  NOT NULL,
    country_code        CHAR(2)      NOT NULL,
    parent_geography_id INT          NULL,
    CONSTRAINT pk_geography PRIMARY KEY (geography_id),
    CONSTRAINT uq_geography_code UNIQUE (geography_code),
    CONSTRAINT ck_geo_level   CHECK (geography_level IN ('country','province_territory','region','state')),
    CONSTRAINT ck_geo_country CHECK (country_code IN ('CA','US')),
    CONSTRAINT fk_geo_parent FOREIGN KEY (parent_geography_id)
        REFERENCES geography (geography_id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 3. reporting_period : annual periods vs point-in-time snapshots (D.4.2 6.1)
-- -----------------------------------------------------------------------------
CREATE TABLE reporting_period (
    period_id       INT          NOT NULL AUTO_INCREMENT,
    period_label    VARCHAR(40)  NOT NULL,              -- e.g. CY2023, DEC31-2023
    period_type     VARCHAR(30)  NOT NULL,
    reporting_year  SMALLINT     NOT NULL,
    start_date      DATE         NOT NULL,
    end_date        DATE         NOT NULL,
    CONSTRAINT pk_reporting_period PRIMARY KEY (period_id),
    CONSTRAINT uq_period_label UNIQUE (period_label),
    CONSTRAINT ck_period_type  CHECK (period_type IN ('calendar_year','point_in_time_dec31','point_in_time_jul1')),
    CONSTRAINT ck_period_dates CHECK (end_date >= start_date),
    CONSTRAINT ck_period_year  CHECK (reporting_year BETWEEN 1980 AND 2100)
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 4. indicator : meaning and valid handling of each measure (NFR-07, FR-11)
-- -----------------------------------------------------------------------------
CREATE TABLE indicator (
    indicator_id      INT           NOT NULL AUTO_INCREMENT,
    indicator_code    VARCHAR(80)   NOT NULL,
    country_code      CHAR(2)       NOT NULL,
    name              VARCHAR(200)  NOT NULL,
    definition        TEXT          NOT NULL,
    population        VARCHAR(200)  NOT NULL,
    unit              VARCHAR(60)   NOT NULL,
    aggregation_rule  VARCHAR(200)  NOT NULL,
    domain            VARCHAR(20)   NOT NULL,
    is_derived        TINYINT(1)    NOT NULL DEFAULT 0,
    CONSTRAINT pk_indicator PRIMARY KEY (indicator_id),
    CONSTRAINT uq_indicator_code UNIQUE (indicator_code),
    CONSTRAINT ck_ind_country CHECK (country_code IN ('CA','US')),
    CONSTRAINT ck_ind_domain  CHECK (domain IN ('donor','transplant','waitlist','dialysis','outcome')),
    CONSTRAINT ck_ind_derived CHECK (is_derived IN (0,1))
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 5. category : only categories supported by the source (D.4.2 6.1)
-- -----------------------------------------------------------------------------
CREATE TABLE category (
    category_id         INT          NOT NULL AUTO_INCREMENT,
    category_dimension  VARCHAR(40)  NOT NULL,          -- e.g. age_group
    category_label      VARCHAR(80)  NOT NULL,          -- e.g. all ages, adult, pediatric
    CONSTRAINT pk_category PRIMARY KEY (category_id),
    CONSTRAINT uq_category UNIQUE (category_dimension, category_label)
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 6. observation : one published (or pipeline-derived) value at the agreed grain
--    grain = indicator x geography x period x category x dataset
-- -----------------------------------------------------------------------------
CREATE TABLE observation (
    observation_id       BIGINT         NOT NULL AUTO_INCREMENT,
    dataset_id           VARCHAR(64)    NOT NULL,
    geography_id         INT            NOT NULL,
    period_id            INT            NOT NULL,
    indicator_id         INT            NOT NULL,
    category_id          INT            NOT NULL,
    value                DECIMAL(18,4)  NULL,           -- NULL when missing/suppressed: never 0
    value_status         VARCHAR(20)    NOT NULL,
    is_reporting_source  TINYINT(1)     NOT NULL DEFAULT 1,   -- approved source for the reporting views
    evidence             TEXT           NULL,           -- published sentence / table cell reference
    notes                TEXT           NULL,
    CONSTRAINT pk_observation PRIMARY KEY (observation_id),
    CONSTRAINT uq_observation_grain UNIQUE (indicator_id, geography_id, period_id, category_id, dataset_id),
    CONSTRAINT fk_obs_dataset   FOREIGN KEY (dataset_id)   REFERENCES source_dataset (dataset_id),
    CONSTRAINT fk_obs_geography FOREIGN KEY (geography_id) REFERENCES geography (geography_id),
    CONSTRAINT fk_obs_period    FOREIGN KEY (period_id)    REFERENCES reporting_period (period_id),
    CONSTRAINT fk_obs_indicator FOREIGN KEY (indicator_id) REFERENCES indicator (indicator_id),
    CONSTRAINT fk_obs_category  FOREIGN KEY (category_id)  REFERENCES category (category_id),
    CONSTRAINT ck_obs_status CHECK (value_status IN ('reported','derived','missing','suppressed','not_applicable')),
    -- Missing/suppressed values stay NULL; reported/derived values must be present (D.4.2 6.2)
    CONSTRAINT ck_obs_value_status CHECK (
        (value_status IN ('reported','derived') AND value IS NOT NULL) OR
        (value_status IN ('missing','suppressed','not_applicable') AND value IS NULL)),
    CONSTRAINT ck_obs_nonnegative CHECK (value IS NULL OR value >= 0),
    CONSTRAINT ck_obs_reporting CHECK (is_reporting_source IN (0,1))
) ENGINE=InnoDB;

CREATE INDEX ix_obs_filter ON observation (geography_id, period_id, indicator_id);

-- -----------------------------------------------------------------------------
-- 7. policy_context : reviewed provincial policy notes, kept apart from numbers
-- -----------------------------------------------------------------------------
CREATE TABLE policy_context (
    context_id      INT           NOT NULL AUTO_INCREMENT,
    dataset_id      VARCHAR(64)   NOT NULL,
    geography_id    INT           NOT NULL,
    topic           VARCHAR(80)   NOT NULL,
    summary         TEXT          NOT NULL,
    effective_date  DATE          NULL,
    review_date     DATE          NOT NULL,
    source_title    VARCHAR(300)  NOT NULL,
    source_url      VARCHAR(500)  NOT NULL,
    evidence        TEXT          NULL,
    CONSTRAINT pk_policy_context PRIMARY KEY (context_id),
    CONSTRAINT uq_policy UNIQUE (geography_id, topic, source_url(255)),
    CONSTRAINT fk_policy_dataset   FOREIGN KEY (dataset_id)   REFERENCES source_dataset (dataset_id),
    CONSTRAINT fk_policy_geography FOREIGN KEY (geography_id) REFERENCES geography (geography_id),
    CONSTRAINT ck_policy_url CHECK (source_url LIKE 'http%')
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 8. comparison_rule : Canada-U.S. compatibility decisions (FR-10, AC-08)
-- -----------------------------------------------------------------------------
CREATE TABLE comparison_rule (
    comparison_rule_id  INT           NOT NULL AUTO_INCREMENT,
    rule_code           VARCHAR(10)   NOT NULL,
    label               VARCHAR(150)  NOT NULL,
    ca_indicator_id     INT           NULL,
    us_indicator_id     INT           NULL,
    decision            VARCHAR(15)   NOT NULL,
    check_definition    TEXT          NOT NULL,
    check_unit          TEXT          NOT NULL,
    check_period        TEXT          NOT NULL,
    rationale           TEXT          NOT NULL,
    review_date         DATE          NOT NULL,
    CONSTRAINT pk_comparison_rule PRIMARY KEY (comparison_rule_id),
    CONSTRAINT uq_rule_code UNIQUE (rule_code),
    CONSTRAINT fk_rule_ca FOREIGN KEY (ca_indicator_id) REFERENCES indicator (indicator_id),
    CONSTRAINT fk_rule_us FOREIGN KEY (us_indicator_id) REFERENCES indicator (indicator_id),
    CONSTRAINT ck_rule_decision CHECK (decision IN ('compatible','qualified','incompatible'))
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 9. etl_run + dq_issue : run log and quality-issue log (FR-03, NFR-01, AC-02)
-- -----------------------------------------------------------------------------
CREATE TABLE etl_run (
    run_id            VARCHAR(40)  NOT NULL,            -- UTC timestamp id, e.g. 20261128T210000Z
    started_at        DATETIME     NOT NULL,
    finished_at       DATETIME     NULL,
    status            VARCHAR(20)  NOT NULL,
    rows_staged       INT          NOT NULL DEFAULT 0,
    rows_approved     INT          NOT NULL DEFAULT 0,
    rows_quarantined  INT          NOT NULL DEFAULT 0,
    CONSTRAINT pk_etl_run PRIMARY KEY (run_id),
    CONSTRAINT ck_run_status CHECK (status IN ('running','committed','rolled_back','failed'))
) ENGINE=InnoDB;

CREATE TABLE dq_issue (
    issue_id     INT           NOT NULL AUTO_INCREMENT,
    run_id       VARCHAR(40)   NOT NULL,
    dataset_id   VARCHAR(64)   NULL,
    check_name   VARCHAR(60)   NOT NULL,
    severity     VARCHAR(10)   NOT NULL,
    record_key   VARCHAR(300)  NULL,
    field_name   VARCHAR(60)   NULL,
    detail       TEXT          NOT NULL,
    quarantined  TINYINT(1)    NOT NULL DEFAULT 0,
    CONSTRAINT pk_dq_issue PRIMARY KEY (issue_id),
    CONSTRAINT fk_issue_run FOREIGN KEY (run_id) REFERENCES etl_run (run_id),
    CONSTRAINT ck_issue_severity CHECK (severity IN ('critical','warning','info'))
) ENGINE=InnoDB;

-- =============================================================================
-- REPORTING VIEWS (FR-06). The dashboard reads ONLY these views.
-- =============================================================================

-- Flat, filterable observation view (FR-07, FR-08, FR-09). Only approved sources.
CREATE VIEW vw_observation_report AS
SELECT  o.observation_id,
        g.country_code,
        g.geography_code,
        g.geography_name,
        g.geography_level,
        p.reporting_year,
        p.period_label,
        p.period_type,
        i.indicator_code,
        i.name            AS indicator_name,
        i.unit,
        i.domain,
        i.is_derived,
        c.category_label  AS population_group,
        o.value,
        o.value_status,
        o.evidence,
        o.notes,
        s.dataset_id,
        s.organization    AS source_organization,
        s.title           AS source_title,
        s.url             AS source_url,
        s.retrieval_date
FROM observation o
JOIN geography        g ON g.geography_id = o.geography_id
JOIN reporting_period p ON p.period_id    = o.period_id
JOIN indicator        i ON i.indicator_id = o.indicator_id
JOIN category         c ON c.category_id  = o.category_id
JOIN source_dataset   s ON s.dataset_id   = o.dataset_id
WHERE o.is_reporting_source = 1;

-- Year-over-year % change, only where the design rule allows it (D.4.2 7.3):
-- same indicator / geography / category / source release, consecutive years, previous value > 0.
CREATE VIEW vw_yoy_change AS
SELECT  t.*,
        CASE WHEN t.prev_year = t.reporting_year - 1 AND t.prev_value > 0
              AND t.prev_dataset_id = t.dataset_id
             THEN ROUND((t.value - t.prev_value) * 1.0 / t.prev_value * 100, 2)  -- *1.0 avoids integer division in SQLite
             ELSE NULL END AS yoy_pct_change,
        CASE WHEN t.prev_year IS NULL                    THEN 'no previous observation'
             WHEN t.prev_year <> t.reporting_year - 1   THEN 'previous year not reported'
             WHEN t.prev_value IS NULL OR t.prev_value <= 0 THEN 'previous value zero or missing'
             WHEN t.prev_dataset_id <> t.dataset_id      THEN 'previous year from a different source release'
             ELSE 'ok' END AS yoy_status
FROM (
    SELECT  r.geography_code, r.indicator_code, r.indicator_name, r.unit,
            r.population_group, r.reporting_year, r.value, r.dataset_id,
            LAG(r.value)          OVER w AS prev_value,
            LAG(r.reporting_year) OVER w AS prev_year,
            LAG(r.dataset_id)     OVER w AS prev_dataset_id
    FROM vw_observation_report r
    WHERE r.value IS NOT NULL
    WINDOW w AS (PARTITION BY r.geography_code, r.indicator_code, r.population_group
                 ORDER BY r.reporting_year)
) t;

-- Latest available value per indicator/geography/group (KPI cards).
CREATE VIEW vw_kpi_latest AS
SELECT r.*
FROM vw_observation_report r
JOIN (SELECT geography_code, indicator_code, population_group, MAX(reporting_year) AS max_year
      FROM vw_observation_report WHERE value IS NOT NULL
      GROUP BY geography_code, indicator_code, population_group) m
  ON  m.geography_code = r.geography_code
  AND m.indicator_code = r.indicator_code
  AND m.population_group = r.population_group
  AND m.max_year = r.reporting_year;

-- Canada-U.S. comparison gated by the comparability decision (FR-10, AC-08).
-- Values are shown only for 'compatible' and 'qualified' rules; 'incompatible'
-- rules are listed with their rationale but no side-by-side numbers.
CREATE VIEW vw_canada_us_comparison AS
SELECT  cr.rule_code,
        cr.label,
        cr.decision,
        cr.rationale,
        cr.check_definition,
        cr.check_unit,
        cr.check_period,
        cr.review_date,
        ica.indicator_code AS ca_indicator_code,
        ius.indicator_code AS us_indicator_code,
        ica.unit           AS ca_unit,
        ius.unit           AS us_unit,
        (SELECT k.reporting_year FROM vw_kpi_latest k
          WHERE k.indicator_code = ica.indicator_code AND k.geography_code = 'CA'
            AND k.population_group = 'all ages' LIMIT 1)                        AS ca_year,
        CASE WHEN cr.decision <> 'incompatible' THEN
        (SELECT k.value FROM vw_kpi_latest k
          WHERE k.indicator_code = ica.indicator_code AND k.geography_code = 'CA'
            AND k.population_group = 'all ages' LIMIT 1) END                    AS ca_value,
        (SELECT k.reporting_year FROM vw_kpi_latest k
          WHERE k.indicator_code = ius.indicator_code AND k.geography_code = 'US'
            AND k.population_group = 'all ages' LIMIT 1)                        AS us_year,
        CASE WHEN cr.decision <> 'incompatible' THEN
        (SELECT k.value FROM vw_kpi_latest k
          WHERE k.indicator_code = ius.indicator_code AND k.geography_code = 'US'
            AND k.population_group = 'all ages' LIMIT 1) END                    AS us_value
FROM comparison_rule cr
LEFT JOIN indicator ica ON ica.indicator_id = cr.ca_indicator_id
LEFT JOIN indicator ius ON ius.indicator_id = cr.us_indicator_id;

-- Sources & definitions page (FR-11, AC-09, NFR-07).
CREATE VIEW vw_sources_definitions AS
SELECT  i.indicator_code,
        i.name AS indicator_name,
        i.definition,
        i.population,
        i.unit,
        i.aggregation_rule,
        i.is_derived,
        s.dataset_id,
        s.organization,
        s.title  AS source_title,
        s.url    AS source_url,
        s.retrieval_date,
        s.coverage_note,
        MIN(p.reporting_year) AS first_year,
        MAX(p.reporting_year) AS last_year,
        COUNT(*)              AS n_observations
FROM observation o
JOIN indicator        i ON i.indicator_id = o.indicator_id
JOIN source_dataset   s ON s.dataset_id   = o.dataset_id
JOIN reporting_period p ON p.period_id    = o.period_id
GROUP BY i.indicator_code, i.name, i.definition, i.population, i.unit, i.aggregation_rule,
         i.is_derived, s.dataset_id, s.organization, s.title, s.url, s.retrieval_date, s.coverage_note;

-- Provincial policy context (FR-14).
CREATE VIEW vw_policy_context AS
SELECT  g.geography_code, g.geography_name, pc.topic, pc.summary, pc.effective_date,
        pc.review_date, pc.source_title, pc.source_url, pc.evidence
FROM policy_context pc
JOIN geography g ON g.geography_id = pc.geography_id;

-- Data-quality summary per run / check (AC-02).
CREATE VIEW vw_data_quality_summary AS
SELECT  run_id, dataset_id, check_name, severity,
        COUNT(*)         AS n_issues,
        SUM(quarantined) AS n_quarantined
FROM dq_issue
GROUP BY run_id, dataset_id, check_name, severity;

-- Reporting-read account for the dashboard (separate read/write permissions, D.4.2 8.3).
-- Run once as an administrator; replace the password before use and keep it out of Git.
-- CREATE USER IF NOT EXISTS 'kidney_reader'@'%' IDENTIFIED BY '<change-me>';
-- GRANT SELECT ON kidney_prod_db.* TO 'kidney_reader'@'%';

-- =============================================================================
-- DATA
-- =============================================================================
USE kidney_prod_db;
SET FOREIGN_KEY_CHECKS = 0;
SET NAMES utf8mb4;

-- source_dataset: 13 rows
INSERT INTO source_dataset (dataset_id,organization,title,url,source_type,access_method,reporting_period,retrieval_date,coverage_note,terms,file_sha256,loaded_at) VALUES
('census_v2024','U.S. Census Bureau','New 2024 Population Estimates Show Nation''s Population Grew by About 1% to 340.1 Million Since 2023','https://www.census.gov/library/stories/2024/12/population-estimates.html','structured_html_text','Population figure transcribed from page text (published rounded to 0.1 million)','July 1, 2023 and July 1, 2024','2026-11-28',NULL,'Public U.S. government data.','f4b88cd8d246717e2c04ef9a0d7b46db9e87820c6f5079d8cd8dc72e74927ee0','2026-11-29 13:07:54'),
('cihi_annual_2014_2023','Canadian Institute for Health Information (CIHI)','Annual statistics on organ replacement in Canada, 2014 to 2023 (HTML summary tables)','https://www.cihi.ca/en/annual-statistics-on-organ-replacement-in-canada-2014-to-2023','structured_html_table','HTML table transcribed to CSV in its published (wide) layout','2014-2023 (calendar years)','2026-11-28','Incident ESKD table excludes Quebec (CORR coverage). Donor/transplant table is supplemented with Transplant Quebec data.','CIHI open data; attribution to CIHI required.','cde0e900b9c4e97652fdf9b54e93c94f70162adccf9a44270ee2068f4fec70c4','2026-11-29 13:07:54'),
('cihi_summary_2025','Canadian Institute for Health Information (CIHI)','Summary statistics on organ transplants, wait-lists and donors, 2025 (web page key figures)','https://www.cihi.ca/en/summary-statistics-on-organ-transplants-wait-lists-and-donors','structured_html_text','Key figures transcribed from page text','2025 (calendar year; wait-list as of Dec 31, 2025)','2026-11-28','Covers 10 organ donation organizations; percentages are rounded as published.','CIHI open data; attribution to CIHI required.','494e2f7c1b5471d2bc15bbca8f0f0e24c4241e9a2f919eff088d5cb7c062e93e','2026-11-29 13:07:54'),
('cihi_xlsx_dialysis_2015_2024','Canadian Institute for Health Information (CIHI)','Treatment of End-Stage Organ Failure in Canada, CORR 2015 to 2024: Dialysis and Pre-emptive Kidney Transplant - Data Tables','https://www.cihi.ca/sites/default/files/document/dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx','structured_excel','HTTPS download (Requests) into data/raw/cihi/; fallback: verified cell-for-cell sheet extracts in data/raw/cihi/sheet_extracts/ (SHA-256 of the original workbook in data/raw/cihi/xlsx_manifest.csv)','2015-2024','2026-11-29','Province of treatment; Canada total excludes Quebec. Quebec 2020-2024 is dialysis only.','CIHI open data; attribution to CIHI required.','1cdda08eb33a4c494d85acf3806b33cb8809695fb67f41159b4e2cab432c5774','2026-11-29 13:07:54'),
('cihi_xlsx_historical_1981_2024','Canadian Institute for Health Information (CIHI)','CanODT Historical ODT Volumes, 1981 to 2024 - Data Tables','https://www.cihi.ca/sites/default/files/document/historical-odt-volumes-1981-2024-data-tables-en.xlsx','structured_excel','HTTPS download (Requests) into data/raw/cihi/; fallback: verified cell-for-cell sheet extracts in data/raw/cihi/sheet_extracts/ (SHA-256 of the original workbook in data/raw/cihi/xlsx_manifest.csv)','1981-2024','2026-11-29','National. Quebec supplemented from hospital data (2012-2024). Loaded from 2010 on.','CIHI open data; attribution to CIHI required.','b5c749bc2d4aad564204b95d75dc210ccfc71ecd33cc5cdf787b79c12c3fbdf4','2026-11-29 13:07:54'),
('cihi_xlsx_summary_2024','Canadian Institute for Health Information (CIHI)','Summary Statistics on Organ Transplants, Wait-Lists, and Donors, 2024 - Data Tables','https://www.cihi.ca/sites/default/files/document/corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx','structured_excel','HTTPS download (Requests) into data/raw/cihi/; fallback: verified cell-for-cell sheet extracts in data/raw/cihi/sheet_extracts/ (SHA-256 of the original workbook in data/raw/cihi/xlsx_manifest.csv)','2024','2026-11-29','As the 2025 release; Table 4 reports one ''Atlantic'' region. Values for 2021-2023 were revised in the 2025 release (revisions logged).','CIHI open data; attribution to CIHI required.','500fb3fa96861cf4187ca1f480b710b33204c7376b7781efc59a48542c4a867f','2026-11-29 13:07:54'),
('cihi_xlsx_summary_2025','Canadian Institute for Health Information (CIHI)','Summary Statistics on Organ Transplants, Wait-Lists, and Donors, 2025 - Data Tables','https://www.cihi.ca/sites/default/files/document/summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx','structured_excel','HTTPS download (Requests) into data/raw/cihi/; fallback: verified cell-for-cell sheet extracts in data/raw/cihi/sheet_extracts/ (SHA-256 of the original workbook in data/raw/cihi/xlsx_manifest.csv)','2025','2026-11-29','Province of treatment (BC, AB, SK, MB, ON, QC, NS: the provinces that perform transplants); Table 4 by province/region of procurement incl. ''Other Atlantic''.','CIHI open data; attribution to CIHI required.','ea4cb986945d667120da8c30ee1cf68eab96c905898d324aea8a1b8e594654d2','2026-11-29 13:07:54'),
('cihi_xlsx_summary_volumes_2024','Canadian Institute for Health Information (CIHI)','Deceased Donation, Living Donation and Transplantation in Canada: Summary Volumes - Data Tables','https://www.cihi.ca/sites/default/files/document/deceased-and-living-donation-transplantation-canada-2024-data-tables-en.xlsx','structured_excel','HTTPS download (Requests) into data/raw/cihi/; fallback: verified cell-for-cell sheet extracts in data/raw/cihi/sheet_extracts/ (SHA-256 of the original workbook in data/raw/cihi/xlsx_manifest.csv)','2024','2026-11-29','Downloaded and hash-verified for provenance; not parsed because its 2024 volumes duplicate the 2024 summary statistics tables.','CIHI open data; attribution to CIHI required.','a26b0c821e4682b4b71ef3fedbadbcaf36d7739281000eb43f003b81effca5a2','2026-11-29 13:07:54'),
('optn_national_data_csv','Organ Procurement and Transplantation Network (OPTN), HRSA','OPTN National Data - Kidney (CSV exports from the data portal)','https://www.hrsa.gov/optn/data','structured_csv','Manual CSV export from the OPTN National Data portal into data/raw/optn_srtr/optn_*.csv','by year',NULL,'NOT LOADED IN THIS RUN (optional source; add the file to data/raw and re-run). ','Public U.S. government data; cite OPTN.',NULL,'2026-11-29 13:07:54'),
('provincial_policy_pages','Provincial governments / organ donation organizations','Provincial organ donation policy and registration pages (NS, ON, BC)','https://novascotia.ca/organ-and-tissue-donation-changes/','unstructured_web_text','Requests + BeautifulSoup scraping (src/kidney_pipeline/scrape_policy.py), then manual review','Policy as of review date','2026-11-28',NULL,'Public government web pages; quoted with attribution and link.','9628b721608ac3fb4534c1d9826a6df4f8d8123cf4de98e4f8acd72242c369bf','2026-11-29 13:07:54'),
('srtr_adr_2024','Scientific Registry of Transplant Recipients (SRTR) / OPTN, HRSA','OPTN/SRTR 2024 Annual Data Report: Kidney and Overview chapters','https://srtr.hrsa.gov/adr/2024/Kidney/','semi_structured_json','Published report values staged as JSON records with evidence strings','2013-2024 (selected years stated in report text)','2026-11-28','U.S. national. ''Candidates during year'' counts everyone listed at any time in the year, including multi-center listings.','Public U.S. government report; cite OPTN/SRTR Annual Data Report.','83641426f4ed6330738212cf344b8cddf9bbc1491e8f10c5f71336703583a913','2026-11-29 13:07:54'),
('statcan_demog_2023','Statistics Canada','Annual Demographic Estimates: Canada, Provinces and Territories, 2023 (91-215-X)','https://www150.statcan.gc.ca/n1/pub/91-215-x/91-215-x2023002-eng.htm','structured_html_text','Population figure transcribed from page text','July 1, 2023','2026-11-28',NULL,'Statistics Canada Open Licence.','f4b88cd8d246717e2c04ef9a0d7b46db9e87820c6f5079d8cd8dc72e74927ee0','2026-11-29 13:07:54'),
('statcan_demog_2024','Statistics Canada','Annual Demographic Estimates: Canada, Provinces and Territories, 2024 (91-215-X)','https://www150.statcan.gc.ca/n1/pub/91-215-x/91-215-x2024001-eng.htm','structured_html_text','Population figure transcribed from page text','July 1, 2024','2026-11-28',NULL,'Statistics Canada Open Licence.','f4b88cd8d246717e2c04ef9a0d7b46db9e87820c6f5079d8cd8dc72e74927ee0','2026-11-29 13:07:54');

-- geography: 17 rows
INSERT INTO geography (geography_id,geography_code,geography_name,geography_level,country_code,parent_geography_id) VALUES
(1,'CA','Canada','country','CA',NULL),
(2,'US','United States','country','US',NULL),
(3,'CA-NL','Newfoundland and Labrador','province_territory','CA',1),
(4,'CA-PE','Prince Edward Island','province_territory','CA',1),
(5,'CA-NS','Nova Scotia','province_territory','CA',1),
(6,'CA-NB','New Brunswick','province_territory','CA',1),
(7,'CA-QC','Quebec','province_territory','CA',1),
(8,'CA-ON','Ontario','province_territory','CA',1),
(9,'CA-MB','Manitoba','province_territory','CA',1),
(10,'CA-SK','Saskatchewan','province_territory','CA',1),
(11,'CA-AB','Alberta','province_territory','CA',1),
(12,'CA-BC','British Columbia','province_territory','CA',1),
(13,'CA-YT','Yukon','province_territory','CA',1),
(14,'CA-NT','Northwest Territories','province_territory','CA',1),
(15,'CA-NU','Nunavut','province_territory','CA',1),
(16,'CA-ATL','Atlantic region (NL, PE, NS, NB)','region','CA',1),
(17,'CA-OATL','Other Atlantic (NL, PE, NB)','region','CA',1);

-- reporting_period: 19 rows
INSERT INTO reporting_period (period_id,period_label,period_type,reporting_year,start_date,end_date) VALUES
(1,'CY2010','calendar_year',2010,'2010-01-01','2010-12-31'),
(2,'CY2011','calendar_year',2011,'2011-01-01','2011-12-31'),
(3,'CY2012','calendar_year',2012,'2012-01-01','2012-12-31'),
(4,'CY2013','calendar_year',2013,'2013-01-01','2013-12-31'),
(5,'CY2014','calendar_year',2014,'2014-01-01','2014-12-31'),
(6,'CY2015','calendar_year',2015,'2015-01-01','2015-12-31'),
(7,'CY2016','calendar_year',2016,'2016-01-01','2016-12-31'),
(8,'CY2017','calendar_year',2017,'2017-01-01','2017-12-31'),
(9,'CY2018','calendar_year',2018,'2018-01-01','2018-12-31'),
(10,'CY2019','calendar_year',2019,'2019-01-01','2019-12-31'),
(11,'CY2020','calendar_year',2020,'2020-01-01','2020-12-31'),
(12,'CY2021','calendar_year',2021,'2021-01-01','2021-12-31'),
(13,'CY2022','calendar_year',2022,'2022-01-01','2022-12-31'),
(14,'CY2023','calendar_year',2023,'2023-01-01','2023-12-31'),
(15,'CY2024','calendar_year',2024,'2024-01-01','2024-12-31'),
(16,'CY2025','calendar_year',2025,'2025-01-01','2025-12-31'),
(17,'DEC31-2023','point_in_time_dec31',2023,'2023-12-31','2023-12-31'),
(18,'DEC31-2024','point_in_time_dec31',2024,'2024-12-31','2024-12-31'),
(19,'DEC31-2025','point_in_time_dec31',2025,'2025-12-31','2025-12-31');

-- indicator: 42 rows
INSERT INTO indicator (indicator_id,indicator_code,country_code,name,definition,population,unit,aggregation_rule,domain,is_derived) VALUES
(1,'ca_incident_eskd_hemodialysis','CA','Incident ESKD patients starting on hemodialysis','Number of new end-stage kidney disease patients whose initial renal replacement therapy was hemodialysis.','Canada excluding Quebec (CORR)','patients','count','dialysis',0),
(2,'ca_incident_eskd_peritoneal','CA','Incident ESKD patients starting on peritoneal dialysis','Number of new ESKD patients whose initial renal replacement therapy was peritoneal dialysis.','Canada excluding Quebec (CORR)','patients','count','dialysis',0),
(3,'ca_incident_eskd_preemptive_tx','CA','Incident ESKD patients receiving a pre-emptive kidney transplant','Number of new ESKD patients whose first renal replacement therapy was a kidney transplant without prior dialysis.','Canada excluding Quebec (CORR)','patients','count','transplant',0),
(4,'ca_incident_eskd_total','CA','Incident ESKD patients, total renal replacement','Total new ESKD patients starting any renal replacement therapy (hemodialysis + peritoneal dialysis + pre-emptive transplant).','Canada excluding Quebec (CORR) / province of treatment (Quebec 2020+ dialysis only)','patients','count; must equal sum of the three components (reconciliation check)','dialysis',0),
(5,'ca_deceased_donors','CA','Deceased organ donors (all organs)','Number of deceased persons from whom at least one organ was recovered for transplant.','Canada (national series incl. Transplant Quebec data) / province or region of procurement','donors','count','donor',0),
(6,'ca_living_donors','CA','Living organ donors (all organs)','Number of living persons who donated an organ.','Canada (incl. Transplant Quebec data)','donors','count','donor',0),
(7,'ca_solid_organ_transplants','CA','Solid organ transplants (all organs)','Number of solid organ transplant procedures performed (all organ types).','Canada / province of treatment','transplants','count','transplant',0),
(8,'ca_waitlist_all_organs_dec31','CA','Patients on the solid organ wait-list (Dec 31 snapshot)','Number of patients active or on hold on a solid organ transplant wait-list on December 31.','Canada / province of treatment','patients','point_in_time; never sum across years','waitlist',0),
(9,'ca_waitlist_kidney_share_pct','CA','Kidney share of the solid organ wait-list','Percentage of wait-listed patients (Dec 31) who are waiting for a kidney only.','Canada','percent','ratio; not additive','waitlist',0),
(10,'ca_dialysis_prevalent','CA','Patients on dialysis (prevalent)','Number of patients being treated with dialysis in the reporting year.','Canada excluding Quebec (CORR)','patients','point_in_time','dialysis',0),
(11,'ca_functioning_kidney_graft','CA','Patients living with a functioning kidney transplant','Number of patients with a functioning kidney graft in the reporting year.','Canada excluding Quebec (CORR)','patients','point_in_time','transplant',0),
(12,'ca_transplants_deceased_share_pct','CA','Deceased-donor share of transplants','Percentage of all organ transplants that used a deceased-donor organ.','Canada (10 organ donation organizations)','percent','ratio; not additive','transplant',0),
(13,'ca_transplants_kidney_share_pct','CA','Kidney share of transplants','Percentage of all organ transplants that were kidney-only transplants.','Canada (10 organ donation organizations)','percent','ratio; not additive','transplant',0),
(14,'ca_waitlist_active_share_pct','CA','Active share of the wait-list','Percentage of wait-listed patients (Dec 31) with active (not on-hold) status.','Canada (10 organ donation organizations)','percent','ratio; not additive','waitlist',0),
(15,'ca_waitlist_removals','CA','Patients removed from wait-lists (without transplant)','Number of patients removed from organ wait-lists without a transplant during the year (withdrawals + deaths while waiting).','Canada / province of treatment','patients','count','waitlist',0),
(16,'ca_kidney_transplants','CA','Kidney transplants','Number of kidney-only transplants (single + en bloc, pediatric + adult; combination transplants excluded), deceased + living donor.','Canada / province of the organ donation organization','transplants','count; provincial values never added to a published national total','transplant',0),
(17,'ca_kidney_waitlist_dec31','CA','Patients on the kidney wait-list (Dec 31 snapshot)','Number of patients waiting for a kidney-only transplant (single + en bloc) on December 31, active or on hold.','Canada / province of the organ donation organization','patients','point_in_time; never sum across years','waitlist',0),
(18,'ca_waitlist_deaths','CA','Deaths on the wait-list','Number of wait-listed patients (any organ) who died while waiting during the year.','Canada / province of the organ donation organization','patients','count','outcome',0),
(19,'ca_waitlist_removals_died_pct','CA','Share of wait-list removals who died while waiting','Percentage of wait-list removals in the year where the patient died while waiting.','Canada (10 organ donation organizations), all organs','percent','ratio; not additive','outcome',0),
(20,'ca_deceased_donors_pmp','CA','Deceased donors per million population','ca_deceased_donors / Canada July 1 population x 1,000,000 (calculated by the pipeline).','Canada','donors per million population','rate; recalculate, never average','donor',1),
(21,'ca_living_donors_pmp','CA','Living donors per million population','ca_living_donors / Canada July 1 population x 1,000,000 (calculated by the pipeline).','Canada','donors per million population','rate; recalculate, never average','donor',1),
(22,'us_kidney_waitlist_candidates_during_year','US','Kidney candidates on the waiting list during the year','Number of kidney transplant candidates listed at any time during the year, including multi-center listings (SRTR).','United States','candidates','period count; not a Dec 31 snapshot','waitlist',0),
(23,'us_kidney_waitlist_additions','US','New kidney waiting list additions','Number of candidates newly added to the kidney waiting list during the year.','United States','candidates','count','waitlist',0),
(24,'us_kidney_transplants','US','Kidney transplants','Number of kidney transplants performed (deceased + living donor).','United States','transplants','count; all ages = adult + pediatric','transplant',0),
(25,'us_deceased_donor_kidney_transplants','US','Deceased-donor kidney transplants','Number of kidney transplants from deceased donors (OPTN National Data).','United States','transplants','count','transplant',0),
(26,'us_living_donor_kidney_transplants','US','Living-donor kidney transplants','Number of kidney transplants from living donors.','United States','transplants','count','transplant',0),
(27,'us_deceased_kidney_donors','US','Deceased donors with at least one kidney recovered','Number of deceased donors from whom at least one kidney was recovered.','United States','donors','count','donor',0),
(28,'us_deceased_donors_all_organs','US','Deceased organ donors (all organs)','Number of deceased donors (DBD + DCD), all organs.','United States','donors','count','donor',0),
(29,'us_living_donors_all_organs','US','Living organ donors (all organs)','Number of living donors, all organs.','United States','donors','count','donor',0),
(30,'us_kidney_waitlist_removals_death','US','Kidney candidates removed from the waiting list due to death','Number of adult kidney candidates removed from the list because they died.','United States, adult','candidates','count','outcome',0),
(31,'us_kidney_pretransplant_mortality_rate','US','Kidney pretransplant mortality rate','Deaths per 100 patient-years on the kidney waiting list (adult candidates).','United States, adult','deaths per 100 patient-years','rate; never average','outcome',0),
(32,'us_kidney_nonuse_pct','US','Recovered kidneys not transplanted (nonuse)','Percentage of recovered deceased-donor kidneys that were not transplanted.','United States','percent','ratio; not additive','donor',0),
(33,'us_deceased_donors_pmp','US','Deceased donors per million population','us_deceased_donors_all_organs / U.S. July 1 population x 1,000,000 (calculated by the pipeline; population published rounded to 0.1 million).','United States','donors per million population','rate; recalculate, never average','donor',1),
(34,'us_living_donors_pmp','US','Living donors per million population','us_living_donors_all_organs / U.S. July 1 population x 1,000,000 (calculated by the pipeline).','United States','donors per million population','rate; recalculate, never average','donor',1),
(35,'ca_kidney_transplants_deceased','CA','Kidney transplants from deceased donors','Kidney-only transplants from donors after neurologic (DNC) or circulatory (DCC) death determination.','Canada / province of treatment','transplants','count','transplant',0),
(36,'ca_kidney_transplants_living','CA','Kidney transplants from living donors','Kidney-only transplants from living related (LR) or unrelated (LUR, incl. paired exchange) donors.','Canada / province of treatment','transplants','count','transplant',0),
(37,'ca_kidney_waitlist_active_dec31','CA','Patients on the kidney wait-list with active status (Dec 31)','Kidney-only wait-list patients able to receive a transplant at any time, on December 31.','Canada / province of treatment','patients','point_in_time; never sum across years','waitlist',0),
(38,'ca_kidney_waitlist_deaths','CA','Deaths while waiting for a kidney','Patients waiting for a kidney-only transplant who died while active or on hold during the year.','Canada / province of treatment','patients','count','outcome',0),
(39,'ca_kidney_waitlist_withdrawals','CA','Withdrawals from the kidney wait-list','Patients removed from the kidney-only wait-list for clinical improvement, patient choice or being too ill.','Canada / province of treatment','patients','count','outcome',0),
(40,'ca_incident_eskd_rate_pmp','CA','Incident ESKD patients per million population','New ESKD patients starting dialysis or receiving a pre-emptive kidney transplant per million population, as published by CIHI.','Canada excluding Quebec / province of treatment','patients per million population','rate; as published, never averaged','dialysis',0),
(41,'ca_kidney_transplants_pmp','CA','Kidney transplants per million population','ca_kidney_transplants / Canada July 1 population x 1,000,000 (calculated by the pipeline).','Canada','transplants per million population','rate; recalculate, never average','transplant',1),
(42,'us_kidney_transplants_pmp','US','Kidney transplants per million population','us_kidney_transplants (all ages) / U.S. July 1 population x 1,000,000 (calculated by the pipeline; population published rounded to 0.1 million).','United States','transplants per million population','rate; recalculate, never average','transplant',1);

-- category: 3 rows
INSERT INTO category (category_id,category_dimension,category_label) VALUES
(1,'age_group','adult'),
(2,'age_group','all ages'),
(3,'age_group','pediatric');

-- observation: 675 rows
INSERT INTO observation (observation_id,dataset_id,geography_id,period_id,indicator_id,category_id,value,value_status,is_reporting_source,evidence,notes) VALUES
(1,'cihi_annual_2014_2023',1,5,1,2,4021,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2014''','Excludes Quebec (CORR coverage).'),
(2,'cihi_annual_2014_2023',1,6,1,2,4198,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2015''','Excludes Quebec (CORR coverage).'),
(3,'cihi_annual_2014_2023',1,7,1,2,4235,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2016''','Excludes Quebec (CORR coverage).'),
(4,'cihi_annual_2014_2023',1,8,1,2,4204,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2017''','Excludes Quebec (CORR coverage).'),
(5,'cihi_annual_2014_2023',1,9,1,2,4509,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2018''','Excludes Quebec (CORR coverage).'),
(6,'cihi_annual_2014_2023',1,10,1,2,4658,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2019''','Excludes Quebec (CORR coverage).'),
(7,'cihi_annual_2014_2023',1,11,1,2,4652,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2020''','Excludes Quebec (CORR coverage).'),
(8,'cihi_annual_2014_2023',1,12,1,2,4584,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2021''','Excludes Quebec (CORR coverage).'),
(9,'cihi_annual_2014_2023',1,13,1,2,4734,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2022''','Excludes Quebec (CORR coverage).'),
(10,'cihi_annual_2014_2023',1,14,1,2,4798,'reported',1,'Incident ESKD patients by initial treatment: row ''Hemodialysis'', column ''2023''','Excludes Quebec (CORR coverage).'),
(11,'cihi_annual_2014_2023',1,5,2,2,1070,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2014''','Excludes Quebec (CORR coverage).'),
(12,'cihi_annual_2014_2023',1,6,2,2,1150,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2015''','Excludes Quebec (CORR coverage).'),
(13,'cihi_annual_2014_2023',1,7,2,2,1276,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2016''','Excludes Quebec (CORR coverage).'),
(14,'cihi_annual_2014_2023',1,8,2,2,1324,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2017''','Excludes Quebec (CORR coverage).'),
(15,'cihi_annual_2014_2023',1,9,2,2,1363,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2018''','Excludes Quebec (CORR coverage).'),
(16,'cihi_annual_2014_2023',1,10,2,2,1352,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2019''','Excludes Quebec (CORR coverage).'),
(17,'cihi_annual_2014_2023',1,11,2,2,1452,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2020''','Excludes Quebec (CORR coverage).'),
(18,'cihi_annual_2014_2023',1,12,2,2,1417,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2021''','Excludes Quebec (CORR coverage).'),
(19,'cihi_annual_2014_2023',1,13,2,2,1212,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2022''','Excludes Quebec (CORR coverage).'),
(20,'cihi_annual_2014_2023',1,14,2,2,1264,'reported',1,'Incident ESKD patients by initial treatment: row ''Peritoneal dialysis'', column ''2023''','Excludes Quebec (CORR coverage).'),
(21,'cihi_annual_2014_2023',1,5,3,2,151,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2014''','Excludes Quebec (CORR coverage).'),
(22,'cihi_annual_2014_2023',1,6,3,2,162,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2015''','Excludes Quebec (CORR coverage).'),
(23,'cihi_annual_2014_2023',1,7,3,2,145,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2016''','Excludes Quebec (CORR coverage).'),
(24,'cihi_annual_2014_2023',1,8,3,2,176,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2017''','Excludes Quebec (CORR coverage).'),
(25,'cihi_annual_2014_2023',1,9,3,2,163,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2018''','Excludes Quebec (CORR coverage).'),
(26,'cihi_annual_2014_2023',1,10,3,2,177,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2019''','Excludes Quebec (CORR coverage).'),
(27,'cihi_annual_2014_2023',1,11,3,2,142,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2020''','Excludes Quebec (CORR coverage).'),
(28,'cihi_annual_2014_2023',1,12,3,2,169,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2021''','Excludes Quebec (CORR coverage).'),
(29,'cihi_annual_2014_2023',1,13,3,2,143,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2022''','Excludes Quebec (CORR coverage).'),
(30,'cihi_annual_2014_2023',1,14,3,2,181,'reported',1,'Incident ESKD patients by initial treatment: row ''Pre-emptive kidney transplant'', column ''2023''','Excludes Quebec (CORR coverage).'),
(31,'cihi_annual_2014_2023',1,5,4,2,5242,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2014''','Excludes Quebec (CORR coverage).'),
(32,'cihi_annual_2014_2023',1,6,4,2,5510,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2015''','Excludes Quebec (CORR coverage).'),
(33,'cihi_annual_2014_2023',1,7,4,2,5656,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2016''','Excludes Quebec (CORR coverage).'),
(34,'cihi_annual_2014_2023',1,8,4,2,5704,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2017''','Excludes Quebec (CORR coverage).'),
(35,'cihi_annual_2014_2023',1,9,4,2,6035,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2018''','Excludes Quebec (CORR coverage).'),
(36,'cihi_annual_2014_2023',1,10,4,2,6187,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2019''','Excludes Quebec (CORR coverage).'),
(37,'cihi_annual_2014_2023',1,11,4,2,6246,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2020''','Excludes Quebec (CORR coverage).'),
(38,'cihi_annual_2014_2023',1,12,4,2,6170,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2021''','Excludes Quebec (CORR coverage).'),
(39,'cihi_annual_2014_2023',1,13,4,2,6089,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2022''','Excludes Quebec (CORR coverage).'),
(40,'cihi_annual_2014_2023',1,14,4,2,6243,'reported',1,'Incident ESKD patients by initial treatment: row ''Total renal replacement'', column ''2023''','Excludes Quebec (CORR coverage).'),
(41,'cihi_annual_2014_2023',1,5,5,2,591,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2014''',NULL),
(42,'cihi_annual_2014_2023',1,6,5,2,649,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2015''',NULL),
(43,'cihi_annual_2014_2023',1,7,5,2,760,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2016''',NULL),
(44,'cihi_annual_2014_2023',1,8,5,2,803,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2017''',NULL),
(45,'cihi_annual_2014_2023',1,9,5,2,762,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2018''',NULL),
(46,'cihi_annual_2014_2023',1,10,5,2,820,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2019''',NULL),
(47,'cihi_annual_2014_2023',1,11,5,2,731,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2020''',NULL),
(48,'cihi_annual_2014_2023',1,12,5,2,736,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2021''',NULL),
(49,'cihi_annual_2014_2023',1,13,5,2,827,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2022''',NULL),
(50,'cihi_annual_2014_2023',1,14,5,2,951,'reported',1,'Number of organ donors and solid organ transplants: row ''Deceased donors'', column ''2023''',NULL),
(51,'cihi_annual_2014_2023',1,5,6,2,553,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2014''',NULL),
(52,'cihi_annual_2014_2023',1,6,6,2,563,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2015''',NULL),
(53,'cihi_annual_2014_2023',1,7,6,2,544,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2016''',NULL),
(54,'cihi_annual_2014_2023',1,8,6,2,535,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2017''',NULL),
(55,'cihi_annual_2014_2023',1,9,6,2,555,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2018''',NULL),
(56,'cihi_annual_2014_2023',1,10,6,2,614,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2019''',NULL),
(57,'cihi_annual_2014_2023',1,11,6,2,490,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2020''',NULL),
(58,'cihi_annual_2014_2023',1,12,6,2,594,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2021''',NULL),
(59,'cihi_annual_2014_2023',1,13,6,2,576,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2022''',NULL),
(60,'cihi_annual_2014_2023',1,14,6,2,594,'reported',1,'Number of organ donors and solid organ transplants: row ''Living donors'', column ''2023''',NULL),
(61,'cihi_annual_2014_2023',1,5,7,2,2359,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2014''',NULL),
(62,'cihi_annual_2014_2023',1,6,7,2,2517,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2015''',NULL),
(63,'cihi_annual_2014_2023',1,7,7,2,2834,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2016''',NULL),
(64,'cihi_annual_2014_2023',1,8,7,2,2930,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2017''',NULL),
(65,'cihi_annual_2014_2023',1,9,7,2,2785,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2018''',NULL),
(66,'cihi_annual_2014_2023',1,10,7,2,3016,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2019''',NULL),
(67,'cihi_annual_2014_2023',1,11,7,2,2594,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2020''',NULL),
(68,'cihi_annual_2014_2023',1,12,7,2,2752,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2021''',NULL),
(69,'cihi_annual_2014_2023',1,13,7,2,2886,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2022''',NULL),
(70,'cihi_annual_2014_2023',1,14,7,2,3369,'reported',1,'Number of organ donors and solid organ transplants: row ''Transplants'', column ''2023''',NULL),
(71,'cihi_annual_2014_2023',1,17,8,2,3427,'reported',1,'3,427 Canadians waiting for a solid organ transplant as of December 31, 2023',NULL),
(72,'cihi_annual_2014_2023',1,17,9,2,71,'reported',1,'71% kidney, 14% liver, 5% lung, 3% heart, 3% pancreas, 3% combination',NULL),
(73,'cihi_annual_2014_2023',1,14,10,2,29906,'reported',1,'29,906 on dialysis in 2023 (Quebec excluded per CORR coverage note)',NULL),
(74,'cihi_annual_2014_2023',1,14,11,2,19356,'reported',1,'19,356 with a functioning kidney transplant in 2023 (Quebec excluded)',NULL),
(75,'cihi_summary_2025',1,16,7,2,3174,'reported',0,'3,174 organ transplants in 2025 (10 organ donation organizations)',NULL),
(76,'cihi_summary_2025',1,16,12,2,81,'reported',1,'81% deceased donor, 19% living donor',NULL),
(77,'cihi_summary_2025',1,16,13,2,59,'reported',1,'59% kidney, 19% liver, 13% lung, 5% heart, 2% pancreas, 2% combination',NULL),
(78,'cihi_summary_2025',1,16,5,2,888,'reported',0,'888 deceased donors in 2025',NULL),
(79,'cihi_summary_2025',1,19,8,2,4344,'reported',0,'As of December 31, 2025, 4,344 Canadians on wait-lists',NULL),
(80,'cihi_summary_2025',1,19,14,2,68,'reported',1,'68% active, 32% on hold',NULL),
(81,'cihi_summary_2025',1,16,15,2,678,'reported',0,'In 2025, 678 Canadians removed from wait-lists',NULL),
(82,'cihi_summary_2025',1,16,19,2,31,'reported',1,'31% had died while waiting',NULL),
(83,'cihi_xlsx_summary_2025',12,16,16,2,347,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / British Columbia / Total row, kidney single + en bloc columns',NULL),
(84,'cihi_xlsx_summary_2025',12,16,35,2,262,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / British Columbia / DNC + DCC rows, kidney columns',NULL),
(85,'cihi_xlsx_summary_2025',12,16,36,2,85,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / British Columbia / LR + LUR rows, kidney columns',NULL),
(86,'cihi_xlsx_summary_2025',12,16,7,2,575,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / British Columbia / Total row, Overall total column',NULL),
(87,'cihi_xlsx_summary_2025',11,16,16,2,213,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Alberta / Total row, kidney single + en bloc columns',NULL),
(88,'cihi_xlsx_summary_2025',11,16,35,2,147,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Alberta / DNC + DCC rows, kidney columns',NULL),
(89,'cihi_xlsx_summary_2025',11,16,36,2,66,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Alberta / LR + LUR rows, kidney columns',NULL),
(90,'cihi_xlsx_summary_2025',11,16,7,2,390,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Alberta / Total row, Overall total column',NULL),
(91,'cihi_xlsx_summary_2025',10,16,16,2,29,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Saskatchewan / Total row, kidney single + en bloc columns',NULL),
(92,'cihi_xlsx_summary_2025',10,16,35,2,22,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Saskatchewan / DNC + DCC rows, kidney columns',NULL),
(93,'cihi_xlsx_summary_2025',10,16,36,2,7,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Saskatchewan / LR + LUR rows, kidney columns',NULL),
(94,'cihi_xlsx_summary_2025',10,16,7,2,29,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Saskatchewan / Total row, Overall total column',NULL),
(95,'cihi_xlsx_summary_2025',9,16,16,2,65,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Manitoba / Total row, kidney single + en bloc columns',NULL),
(96,'cihi_xlsx_summary_2025',9,16,35,2,45,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Manitoba / DNC + DCC rows, kidney columns',NULL),
(97,'cihi_xlsx_summary_2025',9,16,36,2,20,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Manitoba / LR + LUR rows, kidney columns',NULL),
(98,'cihi_xlsx_summary_2025',9,16,7,2,65,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Manitoba / Total row, Overall total column',NULL),
(99,'cihi_xlsx_summary_2025',8,16,16,2,772,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Ontario / Total row, kidney single + en bloc columns',NULL),
(100,'cihi_xlsx_summary_2025',8,16,35,2,530,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Ontario / DNC + DCC rows, kidney columns',NULL),
(101,'cihi_xlsx_summary_2025',8,16,36,2,242,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Ontario / LR + LUR rows, kidney columns',NULL),
(102,'cihi_xlsx_summary_2025',8,16,7,2,1411,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Ontario / Total row, Overall total column',NULL),
(103,'cihi_xlsx_summary_2025',7,16,16,2,331,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Quebec / Total row, kidney single + en bloc columns',NULL),
(104,'cihi_xlsx_summary_2025',7,16,35,2,270,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Quebec / DNC + DCC rows, kidney columns',NULL),
(105,'cihi_xlsx_summary_2025',7,16,36,2,61,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Quebec / LR + LUR rows, kidney columns',NULL),
(106,'cihi_xlsx_summary_2025',7,16,7,2,554,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Quebec / Total row, Overall total column',NULL),
(107,'cihi_xlsx_summary_2025',5,16,16,2,112,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Nova Scotia / Total row, kidney single + en bloc columns',NULL),
(108,'cihi_xlsx_summary_2025',5,16,35,2,90,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Nova Scotia / DNC + DCC rows, kidney columns',NULL),
(109,'cihi_xlsx_summary_2025',5,16,36,2,22,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Nova Scotia / LR + LUR rows, kidney columns',NULL),
(110,'cihi_xlsx_summary_2025',5,16,7,2,150,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Nova Scotia / Total row, Overall total column',NULL),
(111,'cihi_xlsx_summary_2025',1,16,16,2,1869,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Canada / Total row, kidney single + en bloc columns',NULL),
(112,'cihi_xlsx_summary_2025',1,16,35,2,1366,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Canada / DNC + DCC rows, kidney columns',NULL),
(113,'cihi_xlsx_summary_2025',1,16,36,2,503,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Canada / LR + LUR rows, kidney columns',NULL),
(114,'cihi_xlsx_summary_2025',1,16,7,2,3174,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A  / Canada / Total row, Overall total column',NULL),
(115,'cihi_xlsx_summary_2025',12,19,37,2,271,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / British Columbia / Active row, kidney columns',NULL),
(116,'cihi_xlsx_summary_2025',12,19,17,2,479,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / British Columbia / Total row, kidney columns',NULL),
(117,'cihi_xlsx_summary_2025',12,19,8,2,628,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / British Columbia / Total row, Overall total',NULL),
(118,'cihi_xlsx_summary_2025',11,19,37,2,267,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Alberta / Active row, kidney columns',NULL),
(119,'cihi_xlsx_summary_2025',11,19,17,2,399,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Alberta / Total row, kidney columns',NULL),
(120,'cihi_xlsx_summary_2025',11,19,8,2,626,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Alberta / Total row, Overall total',NULL),
(121,'cihi_xlsx_summary_2025',10,19,37,2,77,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Saskatchewan / Active row, kidney columns',NULL),
(122,'cihi_xlsx_summary_2025',10,19,17,2,103,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Saskatchewan / Total row, kidney columns',NULL),
(123,'cihi_xlsx_summary_2025',10,19,8,2,103,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Saskatchewan / Total row, Overall total',NULL),
(124,'cihi_xlsx_summary_2025',9,19,37,2,148,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Manitoba / Active row, kidney columns',NULL),
(125,'cihi_xlsx_summary_2025',9,19,17,2,243,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Manitoba / Total row, kidney columns',NULL),
(126,'cihi_xlsx_summary_2025',9,19,8,2,243,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Manitoba / Total row, Overall total',NULL),
(127,'cihi_xlsx_summary_2025',8,19,37,2,760,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Ontario / Active row, kidney columns',NULL),
(128,'cihi_xlsx_summary_2025',8,19,17,2,1109,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Ontario / Total row, kidney columns',NULL),
(129,'cihi_xlsx_summary_2025',8,19,8,2,1681,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Ontario / Total row, Overall total',NULL),
(130,'cihi_xlsx_summary_2025',7,19,37,2,379,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Quebec / Active row, kidney columns',NULL),
(131,'cihi_xlsx_summary_2025',7,19,17,2,583,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Quebec / Total row, kidney columns',NULL),
(132,'cihi_xlsx_summary_2025',7,19,8,2,899,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Quebec / Total row, Overall total',NULL),
(133,'cihi_xlsx_summary_2025',5,19,37,2,90,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Nova Scotia / Active row, kidney columns',NULL),
(134,'cihi_xlsx_summary_2025',5,19,17,2,121,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Nova Scotia / Total row, kidney columns',NULL),
(135,'cihi_xlsx_summary_2025',5,19,8,2,164,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Nova Scotia / Total row, Overall total',NULL),
(136,'cihi_xlsx_summary_2025',1,19,37,2,1992,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Canada / Active row, kidney columns',NULL),
(137,'cihi_xlsx_summary_2025',1,19,17,2,3037,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Canada / Total row, kidney columns',NULL),
(138,'cihi_xlsx_summary_2025',1,19,8,2,4344,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A / Canada / Total row, Overall total',NULL),
(139,'cihi_xlsx_summary_2025',12,16,39,2,66,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / British Columbia / Withdrawals row, kidney columns',NULL),
(140,'cihi_xlsx_summary_2025',12,16,38,2,7,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / British Columbia / Deaths row, kidney columns',NULL),
(141,'cihi_xlsx_summary_2025',12,16,18,2,21,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / British Columbia / Deaths row, Overall total',NULL),
(142,'cihi_xlsx_summary_2025',12,16,15,2,131,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / British Columbia / Total row, Overall total',NULL),
(143,'cihi_xlsx_summary_2025',11,16,39,2,43,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Alberta / Withdrawals row, kidney columns',NULL),
(144,'cihi_xlsx_summary_2025',11,16,38,2,9,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Alberta / Deaths row, kidney columns',NULL),
(145,'cihi_xlsx_summary_2025',11,16,18,2,37,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Alberta / Deaths row, Overall total',NULL),
(146,'cihi_xlsx_summary_2025',11,16,15,2,147,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Alberta / Total row, Overall total',NULL),
(147,'cihi_xlsx_summary_2025',10,16,39,2,0,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Saskatchewan / Withdrawals row, kidney columns',NULL),
(148,'cihi_xlsx_summary_2025',10,16,38,2,0,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Saskatchewan / Deaths row, kidney columns',NULL),
(149,'cihi_xlsx_summary_2025',10,16,18,2,0,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Saskatchewan / Deaths row, Overall total',NULL),
(150,'cihi_xlsx_summary_2025',10,16,15,2,0,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Saskatchewan / Total row, Overall total',NULL),
(151,'cihi_xlsx_summary_2025',9,16,39,2,18,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Manitoba / Withdrawals row, kidney columns',NULL),
(152,'cihi_xlsx_summary_2025',9,16,38,2,6,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Manitoba / Deaths row, kidney columns',NULL),
(153,'cihi_xlsx_summary_2025',9,16,18,2,6,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Manitoba / Deaths row, Overall total',NULL),
(154,'cihi_xlsx_summary_2025',9,16,15,2,24,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Manitoba / Total row, Overall total',NULL),
(155,'cihi_xlsx_summary_2025',8,16,39,2,57,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Ontario / Withdrawals row, kidney columns',NULL),
(156,'cihi_xlsx_summary_2025',8,16,38,2,35,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Ontario / Deaths row, kidney columns',NULL),
(157,'cihi_xlsx_summary_2025',8,16,18,2,113,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Ontario / Deaths row, Overall total',NULL),
(158,'cihi_xlsx_summary_2025',8,16,15,2,274,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Ontario / Total row, Overall total',NULL),
(159,'cihi_xlsx_summary_2025',7,16,39,2,28,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Quebec / Withdrawals row, kidney columns',NULL),
(160,'cihi_xlsx_summary_2025',7,16,38,2,17,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Quebec / Deaths row, kidney columns',NULL),
(161,'cihi_xlsx_summary_2025',7,16,18,2,33,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Quebec / Deaths row, Overall total',NULL),
(162,'cihi_xlsx_summary_2025',7,16,15,2,93,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Quebec / Total row, Overall total',NULL),
(163,'cihi_xlsx_summary_2025',5,16,39,2,4,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Nova Scotia / Withdrawals row, kidney columns',NULL),
(164,'cihi_xlsx_summary_2025',5,16,38,2,0,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Nova Scotia / Deaths row, kidney columns',NULL),
(165,'cihi_xlsx_summary_2025',5,16,18,2,2,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Nova Scotia / Deaths row, Overall total',NULL),
(166,'cihi_xlsx_summary_2025',5,16,15,2,9,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Nova Scotia / Total row, Overall total',NULL),
(167,'cihi_xlsx_summary_2025',1,16,39,2,216,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Canada / Withdrawals row, kidney columns',NULL),
(168,'cihi_xlsx_summary_2025',1,16,38,2,74,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Canada / Deaths row, kidney columns',NULL),
(169,'cihi_xlsx_summary_2025',1,16,18,2,212,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Canada / Deaths row, Overall total',NULL),
(170,'cihi_xlsx_summary_2025',1,16,15,2,678,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C / Canada / Total row, Overall total',NULL),
(171,'cihi_xlsx_summary_2025',12,12,5,2,150,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2021',NULL),
(172,'cihi_xlsx_summary_2025',12,13,5,2,159,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2022',NULL),
(173,'cihi_xlsx_summary_2025',12,14,5,2,160,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2023',NULL),
(174,'cihi_xlsx_summary_2025',12,15,5,2,118,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2024',NULL),
(175,'cihi_xlsx_summary_2025',12,16,5,2,146,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2025',NULL),
(176,'cihi_xlsx_summary_2025',11,12,5,2,69,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2021',NULL),
(177,'cihi_xlsx_summary_2025',11,13,5,2,97,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2022',NULL),
(178,'cihi_xlsx_summary_2025',11,14,5,2,103,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2023',NULL),
(179,'cihi_xlsx_summary_2025',11,15,5,2,108,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2024',NULL),
(180,'cihi_xlsx_summary_2025',11,16,5,2,89,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2025',NULL),
(181,'cihi_xlsx_summary_2025',10,12,5,2,24,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2021',NULL),
(182,'cihi_xlsx_summary_2025',10,13,5,2,20,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2022',NULL),
(183,'cihi_xlsx_summary_2025',10,14,5,2,35,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2023',NULL),
(184,'cihi_xlsx_summary_2025',10,15,5,2,23,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2024',NULL),
(185,'cihi_xlsx_summary_2025',10,16,5,2,21,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2025',NULL),
(186,'cihi_xlsx_summary_2025',9,12,5,2,7,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2021',NULL),
(187,'cihi_xlsx_summary_2025',9,13,5,2,13,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2022',NULL),
(188,'cihi_xlsx_summary_2025',9,14,5,2,30,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2023',NULL),
(189,'cihi_xlsx_summary_2025',9,15,5,2,24,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2024',NULL),
(190,'cihi_xlsx_summary_2025',9,16,5,2,19,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2025',NULL),
(191,'cihi_xlsx_summary_2025',8,12,5,2,299,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2021',NULL),
(192,'cihi_xlsx_summary_2025',8,13,5,2,328,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2022',NULL),
(193,'cihi_xlsx_summary_2025',8,14,5,2,365,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2023',NULL),
(194,'cihi_xlsx_summary_2025',8,15,5,2,341,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2024',NULL),
(195,'cihi_xlsx_summary_2025',8,16,5,2,362,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2025',NULL),
(196,'cihi_xlsx_summary_2025',7,12,5,2,144,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2021',NULL),
(197,'cihi_xlsx_summary_2025',7,13,5,2,171,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2022',NULL),
(198,'cihi_xlsx_summary_2025',7,14,5,2,206,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2023',NULL),
(199,'cihi_xlsx_summary_2025',7,15,5,2,206,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2024',NULL),
(200,'cihi_xlsx_summary_2025',7,16,5,2,196,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2025',NULL);
INSERT INTO observation (observation_id,dataset_id,geography_id,period_id,indicator_id,category_id,value,value_status,is_reporting_source,evidence,notes) VALUES
(201,'cihi_xlsx_summary_2025',5,12,5,2,21,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Nova Scotia / DNC procured + DCC procured, 2021',NULL),
(202,'cihi_xlsx_summary_2025',5,13,5,2,17,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Nova Scotia / DNC procured + DCC procured, 2022',NULL),
(203,'cihi_xlsx_summary_2025',5,14,5,2,28,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Nova Scotia / DNC procured + DCC procured, 2023',NULL),
(204,'cihi_xlsx_summary_2025',5,15,5,2,37,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Nova Scotia / DNC procured + DCC procured, 2024',NULL),
(205,'cihi_xlsx_summary_2025',5,16,5,2,28,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Nova Scotia / DNC procured + DCC procured, 2025',NULL),
(206,'cihi_xlsx_summary_2025',17,12,5,2,20,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Other Atlantic / DNC procured + DCC procured, 2021',NULL),
(207,'cihi_xlsx_summary_2025',17,13,5,2,18,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Other Atlantic / DNC procured + DCC procured, 2022',NULL),
(208,'cihi_xlsx_summary_2025',17,14,5,2,23,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Other Atlantic / DNC procured + DCC procured, 2023',NULL),
(209,'cihi_xlsx_summary_2025',17,15,5,2,39,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Other Atlantic / DNC procured + DCC procured, 2024',NULL),
(210,'cihi_xlsx_summary_2025',17,16,5,2,27,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Other Atlantic / DNC procured + DCC procured, 2025',NULL),
(211,'cihi_xlsx_summary_2025',1,12,5,2,734,'reported',0,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2021',NULL),
(212,'cihi_xlsx_summary_2025',1,13,5,2,823,'reported',0,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2022',NULL),
(213,'cihi_xlsx_summary_2025',1,14,5,2,950,'reported',0,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2023',NULL),
(214,'cihi_xlsx_summary_2025',1,15,5,2,896,'reported',0,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2024',NULL),
(215,'cihi_xlsx_summary_2025',1,16,5,2,888,'reported',1,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2025',NULL),
(216,'cihi_xlsx_summary_2024',12,15,16,2,304,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / British Columbia / Total row, kidney single + en bloc columns',NULL),
(217,'cihi_xlsx_summary_2024',12,15,35,2,215,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / British Columbia / DNC + DCC rows, kidney columns',NULL),
(218,'cihi_xlsx_summary_2024',12,15,36,2,89,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / British Columbia / LR + LUR rows, kidney columns',NULL),
(219,'cihi_xlsx_summary_2024',12,15,7,2,481,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / British Columbia / Total row, Overall total column',NULL),
(220,'cihi_xlsx_summary_2024',11,15,16,2,226,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Alberta / Total row, kidney single + en bloc columns',NULL),
(221,'cihi_xlsx_summary_2024',11,15,35,2,159,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Alberta / DNC + DCC rows, kidney columns',NULL),
(222,'cihi_xlsx_summary_2024',11,15,36,2,67,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Alberta / LR + LUR rows, kidney columns',NULL),
(223,'cihi_xlsx_summary_2024',11,15,7,2,463,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Alberta / Total row, Overall total column',NULL),
(224,'cihi_xlsx_summary_2024',10,15,16,2,28,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Saskatchewan / Total row, kidney single + en bloc columns',NULL),
(225,'cihi_xlsx_summary_2024',10,15,35,2,23,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Saskatchewan / DNC + DCC rows, kidney columns',NULL),
(226,'cihi_xlsx_summary_2024',10,15,36,2,5,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Saskatchewan / LR + LUR rows, kidney columns',NULL),
(227,'cihi_xlsx_summary_2024',10,15,7,2,28,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Saskatchewan / Total row, Overall total column',NULL),
(228,'cihi_xlsx_summary_2024',9,15,16,2,74,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Manitoba / Total row, kidney single + en bloc columns',NULL),
(229,'cihi_xlsx_summary_2024',9,15,35,2,53,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Manitoba / DNC + DCC rows, kidney columns',NULL),
(230,'cihi_xlsx_summary_2024',9,15,36,2,21,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Manitoba / LR + LUR rows, kidney columns',NULL),
(231,'cihi_xlsx_summary_2024',9,15,7,2,74,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Manitoba / Total row, Overall total column',NULL),
(232,'cihi_xlsx_summary_2024',8,15,16,2,708,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Ontario / Total row, kidney single + en bloc columns',NULL),
(233,'cihi_xlsx_summary_2024',8,15,35,2,496,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Ontario / DNC + DCC rows, kidney columns',NULL),
(234,'cihi_xlsx_summary_2024',8,15,36,2,212,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Ontario / LR + LUR rows, kidney columns',NULL),
(235,'cihi_xlsx_summary_2024',8,15,7,2,1338,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Ontario / Total row, Overall total column',NULL),
(236,'cihi_xlsx_summary_2024',7,15,16,2,380,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Quebec / Total row, kidney single + en bloc columns',NULL),
(237,'cihi_xlsx_summary_2024',7,15,35,2,303,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Quebec / DNC + DCC rows, kidney columns',NULL),
(238,'cihi_xlsx_summary_2024',7,15,36,2,77,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Quebec / LR + LUR rows, kidney columns',NULL),
(239,'cihi_xlsx_summary_2024',7,15,7,2,644,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Quebec / Total row, Overall total column',NULL),
(240,'cihi_xlsx_summary_2024',5,15,16,2,141,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Nova Scotia / Total row, kidney single + en bloc columns',NULL),
(241,'cihi_xlsx_summary_2024',5,15,35,2,121,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Nova Scotia / DNC + DCC rows, kidney columns',NULL),
(242,'cihi_xlsx_summary_2024',5,15,36,2,20,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Nova Scotia / LR + LUR rows, kidney columns',NULL),
(243,'cihi_xlsx_summary_2024',5,15,7,2,184,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Nova Scotia / Total row, Overall total column',NULL),
(244,'cihi_xlsx_summary_2024',1,15,16,2,1861,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Canada / Total row, kidney single + en bloc columns',NULL),
(245,'cihi_xlsx_summary_2024',1,15,35,2,1370,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Canada / DNC + DCC rows, kidney columns',NULL),
(246,'cihi_xlsx_summary_2024',1,15,36,2,491,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Canada / LR + LUR rows, kidney columns',NULL),
(247,'cihi_xlsx_summary_2024',1,15,7,2,3212,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A  / Canada / Total row, Overall total column',NULL),
(248,'cihi_xlsx_summary_2024',12,18,37,2,265,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / British Columbia / Active row, kidney columns',NULL),
(249,'cihi_xlsx_summary_2024',12,18,17,2,507,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / British Columbia / Total row, kidney columns',NULL),
(250,'cihi_xlsx_summary_2024',12,18,8,2,666,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / British Columbia / Total row, Overall total',NULL),
(251,'cihi_xlsx_summary_2024',11,18,37,2,244,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Alberta / Active row, kidney columns',NULL),
(252,'cihi_xlsx_summary_2024',11,18,17,2,346,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Alberta / Total row, kidney columns',NULL),
(253,'cihi_xlsx_summary_2024',11,18,8,2,570,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Alberta / Total row, Overall total',NULL),
(254,'cihi_xlsx_summary_2024',10,18,37,2,61,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Saskatchewan / Active row, kidney columns',NULL),
(255,'cihi_xlsx_summary_2024',10,18,17,2,88,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Saskatchewan / Total row, kidney columns',NULL),
(256,'cihi_xlsx_summary_2024',10,18,8,2,88,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Saskatchewan / Total row, Overall total',NULL),
(257,'cihi_xlsx_summary_2024',9,18,37,2,125,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Manitoba / Active row, kidney columns',NULL),
(258,'cihi_xlsx_summary_2024',9,18,17,2,214,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Manitoba / Total row, kidney columns',NULL),
(259,'cihi_xlsx_summary_2024',9,18,8,2,214,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Manitoba / Total row, Overall total',NULL),
(260,'cihi_xlsx_summary_2024',8,18,37,2,642,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Ontario / Active row, kidney columns',NULL),
(261,'cihi_xlsx_summary_2024',8,18,17,2,969,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Ontario / Total row, kidney columns',NULL),
(262,'cihi_xlsx_summary_2024',8,18,8,2,1488,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Ontario / Total row, Overall total',NULL),
(263,'cihi_xlsx_summary_2024',7,18,37,2,398,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Quebec / Active row, kidney columns',NULL),
(264,'cihi_xlsx_summary_2024',7,18,17,2,597,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Quebec / Total row, kidney columns',NULL),
(265,'cihi_xlsx_summary_2024',7,18,8,2,874,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Quebec / Total row, Overall total',NULL),
(266,'cihi_xlsx_summary_2024',5,18,37,2,76,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Nova Scotia / Active row, kidney columns',NULL),
(267,'cihi_xlsx_summary_2024',5,18,17,2,113,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Nova Scotia / Total row, kidney columns',NULL),
(268,'cihi_xlsx_summary_2024',5,18,8,2,144,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Nova Scotia / Total row, Overall total',NULL),
(269,'cihi_xlsx_summary_2024',1,18,37,2,1811,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Canada / Active row, kidney columns',NULL),
(270,'cihi_xlsx_summary_2024',1,18,17,2,2834,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Canada / Total row, kidney columns',NULL),
(271,'cihi_xlsx_summary_2024',1,18,8,2,4044,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A / Canada / Total row, Overall total',NULL),
(272,'cihi_xlsx_summary_2024',12,15,39,2,82,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / British Columbia / Withdrawals row, kidney columns',NULL),
(273,'cihi_xlsx_summary_2024',12,15,38,2,7,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / British Columbia / Deaths row, kidney columns',NULL),
(274,'cihi_xlsx_summary_2024',12,15,18,2,14,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / British Columbia / Deaths row, Overall total',NULL),
(275,'cihi_xlsx_summary_2024',12,15,15,2,126,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / British Columbia / Total row, Overall total',NULL),
(276,'cihi_xlsx_summary_2024',11,15,39,2,38,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Alberta / Withdrawals row, kidney columns',NULL),
(277,'cihi_xlsx_summary_2024',11,15,38,2,9,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Alberta / Deaths row, kidney columns',NULL),
(278,'cihi_xlsx_summary_2024',11,15,18,2,38,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Alberta / Deaths row, Overall total',NULL),
(279,'cihi_xlsx_summary_2024',11,15,15,2,133,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Alberta / Total row, Overall total',NULL),
(280,'cihi_xlsx_summary_2024',10,15,39,2,0,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Saskatchewan / Withdrawals row, kidney columns',NULL),
(281,'cihi_xlsx_summary_2024',10,15,38,2,1,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Saskatchewan / Deaths row, kidney columns',NULL),
(282,'cihi_xlsx_summary_2024',10,15,18,2,1,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Saskatchewan / Deaths row, Overall total',NULL),
(283,'cihi_xlsx_summary_2024',10,15,15,2,1,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Saskatchewan / Total row, Overall total',NULL),
(284,'cihi_xlsx_summary_2024',9,15,39,2,18,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Manitoba / Withdrawals row, kidney columns',NULL),
(285,'cihi_xlsx_summary_2024',9,15,38,2,17,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Manitoba / Deaths row, kidney columns',NULL),
(286,'cihi_xlsx_summary_2024',9,15,18,2,17,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Manitoba / Deaths row, Overall total',NULL),
(287,'cihi_xlsx_summary_2024',9,15,15,2,35,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Manitoba / Total row, Overall total',NULL),
(288,'cihi_xlsx_summary_2024',8,15,39,2,81,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Ontario / Withdrawals row, kidney columns',NULL),
(289,'cihi_xlsx_summary_2024',8,15,38,2,45,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Ontario / Deaths row, kidney columns',NULL),
(290,'cihi_xlsx_summary_2024',8,15,18,2,136,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Ontario / Deaths row, Overall total',NULL),
(291,'cihi_xlsx_summary_2024',8,15,15,2,321,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Ontario / Total row, Overall total',NULL),
(292,'cihi_xlsx_summary_2024',7,15,39,2,31,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Quebec / Withdrawals row, kidney columns',NULL),
(293,'cihi_xlsx_summary_2024',7,15,38,2,1,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Quebec / Deaths row, kidney columns',NULL),
(294,'cihi_xlsx_summary_2024',7,15,18,2,11,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Quebec / Deaths row, Overall total',NULL),
(295,'cihi_xlsx_summary_2024',7,15,15,2,66,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Quebec / Total row, Overall total',NULL),
(296,'cihi_xlsx_summary_2024',5,15,39,2,5,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Nova Scotia / Withdrawals row, kidney columns',NULL),
(297,'cihi_xlsx_summary_2024',5,15,38,2,0,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Nova Scotia / Deaths row, kidney columns',NULL),
(298,'cihi_xlsx_summary_2024',5,15,18,2,0,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Nova Scotia / Deaths row, Overall total',NULL),
(299,'cihi_xlsx_summary_2024',5,15,15,2,9,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Nova Scotia / Total row, Overall total',NULL),
(300,'cihi_xlsx_summary_2024',1,15,39,2,255,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Canada / Withdrawals row, kidney columns',NULL),
(301,'cihi_xlsx_summary_2024',1,15,38,2,80,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Canada / Deaths row, kidney columns',NULL),
(302,'cihi_xlsx_summary_2024',1,15,18,2,217,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Canada / Deaths row, Overall total',NULL),
(303,'cihi_xlsx_summary_2024',1,15,15,2,691,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C / Canada / Total row, Overall total',NULL),
(304,'cihi_xlsx_summary_2024',12,11,5,2,110,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2020',NULL),
(305,'cihi_xlsx_summary_2024',12,12,5,2,150,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2021',NULL),
(306,'cihi_xlsx_summary_2024',12,13,5,2,159,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2022',NULL),
(307,'cihi_xlsx_summary_2024',12,14,5,2,160,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2023',NULL),
(308,'cihi_xlsx_summary_2024',12,15,5,2,118,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / British Columbia / DNC procured + DCC procured, 2024',NULL),
(309,'cihi_xlsx_summary_2024',11,11,5,2,74,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2020',NULL),
(310,'cihi_xlsx_summary_2024',11,12,5,2,69,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2021',NULL),
(311,'cihi_xlsx_summary_2024',11,13,5,2,97,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2022',NULL),
(312,'cihi_xlsx_summary_2024',11,14,5,2,103,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2023',NULL),
(313,'cihi_xlsx_summary_2024',11,15,5,2,108,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Alberta / DNC procured + DCC procured, 2024',NULL),
(314,'cihi_xlsx_summary_2024',10,11,5,2,19,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2020',NULL),
(315,'cihi_xlsx_summary_2024',10,12,5,2,24,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2021',NULL),
(316,'cihi_xlsx_summary_2024',10,13,5,2,20,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2022',NULL),
(317,'cihi_xlsx_summary_2024',10,14,5,2,35,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2023',NULL),
(318,'cihi_xlsx_summary_2024',10,15,5,2,23,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Saskatchewan / DNC procured + DCC procured, 2024',NULL),
(319,'cihi_xlsx_summary_2024',9,11,5,2,20,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2020',NULL),
(320,'cihi_xlsx_summary_2024',9,12,5,2,7,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2021',NULL),
(321,'cihi_xlsx_summary_2024',9,13,5,2,13,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2022',NULL),
(322,'cihi_xlsx_summary_2024',9,14,5,2,30,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2023',NULL),
(323,'cihi_xlsx_summary_2024',9,15,5,2,24,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Manitoba / DNC procured + DCC procured, 2024',NULL),
(324,'cihi_xlsx_summary_2024',8,11,5,2,314,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2020',NULL),
(325,'cihi_xlsx_summary_2024',8,12,5,2,299,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2021',NULL),
(326,'cihi_xlsx_summary_2024',8,13,5,2,328,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2022',NULL),
(327,'cihi_xlsx_summary_2024',8,14,5,2,365,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2023',NULL),
(328,'cihi_xlsx_summary_2024',8,15,5,2,341,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Ontario / DNC procured + DCC procured, 2024',NULL),
(329,'cihi_xlsx_summary_2024',7,11,5,2,143,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2020',NULL),
(330,'cihi_xlsx_summary_2024',7,12,5,2,144,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2021',NULL),
(331,'cihi_xlsx_summary_2024',7,13,5,2,171,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2022',NULL),
(332,'cihi_xlsx_summary_2024',7,14,5,2,206,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2023',NULL),
(333,'cihi_xlsx_summary_2024',7,15,5,2,206,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Quebec / DNC procured + DCC procured, 2024',NULL),
(334,'cihi_xlsx_summary_2024',16,11,5,2,54,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Atlantic / DNC procured + DCC procured, 2020',NULL),
(335,'cihi_xlsx_summary_2024',16,12,5,2,41,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Atlantic / DNC procured + DCC procured, 2021',NULL),
(336,'cihi_xlsx_summary_2024',16,13,5,2,35,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Atlantic / DNC procured + DCC procured, 2022',NULL),
(337,'cihi_xlsx_summary_2024',16,14,5,2,52,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Atlantic / DNC procured + DCC procured, 2023',NULL),
(338,'cihi_xlsx_summary_2024',16,15,5,2,74,'reported',1,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Atlantic / DNC procured + DCC procured, 2024',NULL),
(339,'cihi_xlsx_summary_2024',1,11,5,2,734,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2020',NULL),
(340,'cihi_xlsx_summary_2024',1,12,5,2,734,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2021',NULL),
(341,'cihi_xlsx_summary_2024',1,13,5,2,823,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2022',NULL),
(342,'cihi_xlsx_summary_2024',1,14,5,2,951,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2023',NULL),
(343,'cihi_xlsx_summary_2024',1,15,5,2,894,'reported',0,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4 / Canada / DNC procured + DCC procured, 2024',NULL),
(344,'cihi_xlsx_historical_1981_2024',1,1,36,2,493,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2010',NULL),
(345,'cihi_xlsx_historical_1981_2024',1,2,36,2,457,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2011',NULL),
(346,'cihi_xlsx_historical_1981_2024',1,3,36,2,462,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2012',NULL),
(347,'cihi_xlsx_historical_1981_2024',1,4,36,2,527,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2013',NULL),
(348,'cihi_xlsx_historical_1981_2024',1,5,36,2,485,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2014',NULL),
(349,'cihi_xlsx_historical_1981_2024',1,6,36,2,489,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2015',NULL),
(350,'cihi_xlsx_historical_1981_2024',1,7,36,2,477,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2016',NULL),
(351,'cihi_xlsx_historical_1981_2024',1,8,36,2,474,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2017',NULL),
(352,'cihi_xlsx_historical_1981_2024',1,9,36,2,492,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2018',NULL),
(353,'cihi_xlsx_historical_1981_2024',1,10,36,2,544,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2019',NULL),
(354,'cihi_xlsx_historical_1981_2024',1,11,36,2,399,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2020',NULL),
(355,'cihi_xlsx_historical_1981_2024',1,12,36,2,509,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2021',NULL),
(356,'cihi_xlsx_historical_1981_2024',1,13,36,2,486,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2022',NULL),
(357,'cihi_xlsx_historical_1981_2024',1,14,36,2,514,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2023',NULL),
(358,'cihi_xlsx_historical_1981_2024',1,15,36,2,494,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Living, 2024',NULL),
(359,'cihi_xlsx_historical_1981_2024',1,1,35,2,746,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2010',NULL),
(360,'cihi_xlsx_historical_1981_2024',1,2,35,2,782,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2011',NULL),
(361,'cihi_xlsx_historical_1981_2024',1,3,35,2,843,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2012',NULL),
(362,'cihi_xlsx_historical_1981_2024',1,4,35,2,827,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2013',NULL),
(363,'cihi_xlsx_historical_1981_2024',1,5,35,2,893,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2014',NULL),
(364,'cihi_xlsx_historical_1981_2024',1,6,35,2,988,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2015',NULL),
(365,'cihi_xlsx_historical_1981_2024',1,7,35,2,1167,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2016',NULL),
(366,'cihi_xlsx_historical_1981_2024',1,8,35,2,1237,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2017',NULL),
(367,'cihi_xlsx_historical_1981_2024',1,9,35,2,1157,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2018',NULL),
(368,'cihi_xlsx_historical_1981_2024',1,10,35,2,1190,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2019',NULL),
(369,'cihi_xlsx_historical_1981_2024',1,11,35,2,1060,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2020',NULL),
(370,'cihi_xlsx_historical_1981_2024',1,12,35,2,1107,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2021',NULL),
(371,'cihi_xlsx_historical_1981_2024',1,13,35,2,1251,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2022',NULL),
(372,'cihi_xlsx_historical_1981_2024',1,14,35,2,1498,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2023',NULL),
(373,'cihi_xlsx_historical_1981_2024',1,15,35,2,1329,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Deceased, 2024',NULL),
(374,'cihi_xlsx_historical_1981_2024',1,1,16,2,1239,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2010',NULL),
(375,'cihi_xlsx_historical_1981_2024',1,2,16,2,1241,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2011',NULL),
(376,'cihi_xlsx_historical_1981_2024',1,3,16,2,1305,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2012',NULL),
(377,'cihi_xlsx_historical_1981_2024',1,4,16,2,1354,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2013',NULL),
(378,'cihi_xlsx_historical_1981_2024',1,5,16,2,1378,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2014',NULL),
(379,'cihi_xlsx_historical_1981_2024',1,6,16,2,1477,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2015',NULL),
(380,'cihi_xlsx_historical_1981_2024',1,7,16,2,1644,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2016',NULL),
(381,'cihi_xlsx_historical_1981_2024',1,8,16,2,1711,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2017',NULL),
(382,'cihi_xlsx_historical_1981_2024',1,9,16,2,1649,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2018',NULL),
(383,'cihi_xlsx_historical_1981_2024',1,10,16,2,1734,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2019',NULL),
(384,'cihi_xlsx_historical_1981_2024',1,11,16,2,1459,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2020',NULL),
(385,'cihi_xlsx_historical_1981_2024',1,12,16,2,1616,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2021',NULL),
(386,'cihi_xlsx_historical_1981_2024',1,13,16,2,1737,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2022',NULL),
(387,'cihi_xlsx_historical_1981_2024',1,14,16,2,2012,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2023',NULL),
(388,'cihi_xlsx_historical_1981_2024',1,15,16,2,1823,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1 / Adult + Pediatric / Kidney / Total, 2024',NULL),
(389,'cihi_xlsx_historical_1981_2024',1,1,6,2,557,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2010',NULL),
(390,'cihi_xlsx_historical_1981_2024',1,2,6,2,521,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2011',NULL),
(391,'cihi_xlsx_historical_1981_2024',1,3,6,2,538,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2012',NULL),
(392,'cihi_xlsx_historical_1981_2024',1,4,6,2,585,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2013',NULL),
(393,'cihi_xlsx_historical_1981_2024',1,5,6,2,553,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2014',NULL),
(394,'cihi_xlsx_historical_1981_2024',1,6,6,2,563,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2015',NULL),
(395,'cihi_xlsx_historical_1981_2024',1,7,6,2,544,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2016',NULL),
(396,'cihi_xlsx_historical_1981_2024',1,8,6,2,535,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2017',NULL),
(397,'cihi_xlsx_historical_1981_2024',1,9,6,2,555,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2018',NULL),
(398,'cihi_xlsx_historical_1981_2024',1,10,6,2,614,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2019',NULL),
(399,'cihi_xlsx_historical_1981_2024',1,11,6,2,490,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2020',NULL),
(400,'cihi_xlsx_historical_1981_2024',1,12,6,2,594,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2021',NULL);
INSERT INTO observation (observation_id,dataset_id,geography_id,period_id,indicator_id,category_id,value,value_status,is_reporting_source,evidence,notes) VALUES
(401,'cihi_xlsx_historical_1981_2024',1,13,6,2,576,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2022',NULL),
(402,'cihi_xlsx_historical_1981_2024',1,14,6,2,594,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2023',NULL),
(403,'cihi_xlsx_historical_1981_2024',1,15,6,2,592,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Living, 2024',NULL),
(404,'cihi_xlsx_historical_1981_2024',1,1,5,2,466,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2010',NULL),
(405,'cihi_xlsx_historical_1981_2024',1,2,5,2,515,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2011',NULL),
(406,'cihi_xlsx_historical_1981_2024',1,3,5,2,541,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2012',NULL),
(407,'cihi_xlsx_historical_1981_2024',1,4,5,2,553,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2013',NULL),
(408,'cihi_xlsx_historical_1981_2024',1,5,5,2,591,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2014',NULL),
(409,'cihi_xlsx_historical_1981_2024',1,6,5,2,649,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2015',NULL),
(410,'cihi_xlsx_historical_1981_2024',1,7,5,2,760,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2016',NULL),
(411,'cihi_xlsx_historical_1981_2024',1,8,5,2,803,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2017',NULL),
(412,'cihi_xlsx_historical_1981_2024',1,9,5,2,762,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2018',NULL),
(413,'cihi_xlsx_historical_1981_2024',1,10,5,2,820,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2019',NULL),
(414,'cihi_xlsx_historical_1981_2024',1,11,5,2,731,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2020',NULL),
(415,'cihi_xlsx_historical_1981_2024',1,12,5,2,736,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2021',NULL),
(416,'cihi_xlsx_historical_1981_2024',1,13,5,2,827,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2022',NULL),
(417,'cihi_xlsx_historical_1981_2024',1,14,5,2,951,'reported',0,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2023',NULL),
(418,'cihi_xlsx_historical_1981_2024',1,15,5,2,895,'reported',1,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2 / Deceased, 2024',NULL),
(419,'cihi_xlsx_dialysis_2015_2024',12,6,4,2,874,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2015',NULL),
(420,'cihi_xlsx_dialysis_2015_2024',12,7,4,2,950,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2016',NULL),
(421,'cihi_xlsx_dialysis_2015_2024',12,8,4,2,1026,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2017',NULL),
(422,'cihi_xlsx_dialysis_2015_2024',12,9,4,2,1020,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2018',NULL),
(423,'cihi_xlsx_dialysis_2015_2024',12,10,4,2,1068,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2019',NULL),
(424,'cihi_xlsx_dialysis_2015_2024',12,11,4,2,1041,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2020',NULL),
(425,'cihi_xlsx_dialysis_2015_2024',12,12,4,2,1020,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2021',NULL),
(426,'cihi_xlsx_dialysis_2015_2024',12,13,4,2,1049,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2022',NULL),
(427,'cihi_xlsx_dialysis_2015_2024',12,14,4,2,1065,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2023',NULL),
(428,'cihi_xlsx_dialysis_2015_2024',12,15,4,2,1030,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / N, 2024',NULL),
(429,'cihi_xlsx_dialysis_2015_2024',12,6,40,2,182,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2015',NULL),
(430,'cihi_xlsx_dialysis_2015_2024',12,7,40,2,193.9,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2016',NULL),
(431,'cihi_xlsx_dialysis_2015_2024',12,8,40,2,206.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2017',NULL),
(432,'cihi_xlsx_dialysis_2015_2024',12,9,40,2,201.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2018',NULL),
(433,'cihi_xlsx_dialysis_2015_2024',12,10,40,2,207.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2019',NULL),
(434,'cihi_xlsx_dialysis_2015_2024',12,11,40,2,199.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2020',NULL),
(435,'cihi_xlsx_dialysis_2015_2024',12,12,40,2,193.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2021',NULL),
(436,'cihi_xlsx_dialysis_2015_2024',12,13,40,2,194.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2022',NULL),
(437,'cihi_xlsx_dialysis_2015_2024',12,14,40,2,191,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2023',NULL),
(438,'cihi_xlsx_dialysis_2015_2024',12,15,40,2,179.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / B.C. / RPMP, 2024',NULL),
(439,'cihi_xlsx_dialysis_2015_2024',11,6,4,2,602,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2015',NULL),
(440,'cihi_xlsx_dialysis_2015_2024',11,7,4,2,648,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2016',NULL),
(441,'cihi_xlsx_dialysis_2015_2024',11,8,4,2,580,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2017',NULL),
(442,'cihi_xlsx_dialysis_2015_2024',11,9,4,2,680,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2018',NULL),
(443,'cihi_xlsx_dialysis_2015_2024',11,10,4,2,674,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2019',NULL),
(444,'cihi_xlsx_dialysis_2015_2024',11,11,4,2,733,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2020',NULL),
(445,'cihi_xlsx_dialysis_2015_2024',11,12,4,2,719,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2021',NULL),
(446,'cihi_xlsx_dialysis_2015_2024',11,13,4,2,719,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2022',NULL),
(447,'cihi_xlsx_dialysis_2015_2024',11,14,4,2,754,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2023',NULL),
(448,'cihi_xlsx_dialysis_2015_2024',11,15,4,2,769,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / N, 2024',NULL),
(449,'cihi_xlsx_dialysis_2015_2024',11,6,40,2,142.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2015',NULL),
(450,'cihi_xlsx_dialysis_2015_2024',11,7,40,2,151.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2016',NULL),
(451,'cihi_xlsx_dialysis_2015_2024',11,8,40,2,134.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2017',NULL),
(452,'cihi_xlsx_dialysis_2015_2024',11,9,40,2,155.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2018',NULL),
(453,'cihi_xlsx_dialysis_2015_2024',11,10,40,2,151.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2019',NULL),
(454,'cihi_xlsx_dialysis_2015_2024',11,11,40,2,163.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2020',NULL),
(455,'cihi_xlsx_dialysis_2015_2024',11,12,40,2,159.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2021',NULL),
(456,'cihi_xlsx_dialysis_2015_2024',11,13,40,2,156.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2022',NULL),
(457,'cihi_xlsx_dialysis_2015_2024',11,14,40,2,158.1,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2023',NULL),
(458,'cihi_xlsx_dialysis_2015_2024',11,15,40,2,154.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Alta. / RPMP, 2024',NULL),
(459,'cihi_xlsx_dialysis_2015_2024',10,6,4,2,186,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2015',NULL),
(460,'cihi_xlsx_dialysis_2015_2024',10,7,4,2,230,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2016',NULL),
(461,'cihi_xlsx_dialysis_2015_2024',10,8,4,2,198,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2017',NULL),
(462,'cihi_xlsx_dialysis_2015_2024',10,9,4,2,196,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2018',NULL),
(463,'cihi_xlsx_dialysis_2015_2024',10,10,4,2,248,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2019',NULL),
(464,'cihi_xlsx_dialysis_2015_2024',10,11,4,2,242,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2020',NULL),
(465,'cihi_xlsx_dialysis_2015_2024',10,12,4,2,216,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2021',NULL),
(466,'cihi_xlsx_dialysis_2015_2024',10,13,4,2,202,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2022',NULL),
(467,'cihi_xlsx_dialysis_2015_2024',10,14,4,2,257,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2023',NULL),
(468,'cihi_xlsx_dialysis_2015_2024',10,15,4,2,235,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / N, 2024',NULL),
(469,'cihi_xlsx_dialysis_2015_2024',10,6,40,2,165.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2015',NULL),
(470,'cihi_xlsx_dialysis_2015_2024',10,7,40,2,202.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2016',NULL),
(471,'cihi_xlsx_dialysis_2015_2024',10,8,40,2,172.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2017',NULL),
(472,'cihi_xlsx_dialysis_2015_2024',10,9,40,2,169.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2018',NULL),
(473,'cihi_xlsx_dialysis_2015_2024',10,10,40,2,213,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2019',NULL),
(474,'cihi_xlsx_dialysis_2015_2024',10,11,40,2,207.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2020',NULL),
(475,'cihi_xlsx_dialysis_2015_2024',10,12,40,2,185,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2021',NULL),
(476,'cihi_xlsx_dialysis_2015_2024',10,13,40,2,171.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2022',NULL),
(477,'cihi_xlsx_dialysis_2015_2024',10,14,40,2,212.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2023',NULL),
(478,'cihi_xlsx_dialysis_2015_2024',10,15,40,2,189.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Sask. / RPMP, 2024',NULL),
(479,'cihi_xlsx_dialysis_2015_2024',9,6,4,2,314,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2015',NULL),
(480,'cihi_xlsx_dialysis_2015_2024',9,7,4,2,316,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2016',NULL),
(481,'cihi_xlsx_dialysis_2015_2024',9,8,4,2,335,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2017',NULL),
(482,'cihi_xlsx_dialysis_2015_2024',9,9,4,2,385,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2018',NULL),
(483,'cihi_xlsx_dialysis_2015_2024',9,10,4,2,407,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2019',NULL),
(484,'cihi_xlsx_dialysis_2015_2024',9,11,4,2,371,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2020',NULL),
(485,'cihi_xlsx_dialysis_2015_2024',9,12,4,2,368,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2021',NULL),
(486,'cihi_xlsx_dialysis_2015_2024',9,13,4,2,382,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2022',NULL),
(487,'cihi_xlsx_dialysis_2015_2024',9,14,4,2,375,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2023',NULL),
(488,'cihi_xlsx_dialysis_2015_2024',9,15,4,2,349,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / N, 2024',NULL),
(489,'cihi_xlsx_dialysis_2015_2024',9,6,40,2,242.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2015',NULL),
(490,'cihi_xlsx_dialysis_2015_2024',9,7,40,2,240.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2016',NULL),
(491,'cihi_xlsx_dialysis_2015_2024',9,8,40,2,251,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2017',NULL),
(492,'cihi_xlsx_dialysis_2015_2024',9,9,40,2,284.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2018',NULL),
(493,'cihi_xlsx_dialysis_2015_2024',9,10,40,2,297.1,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2019',NULL),
(494,'cihi_xlsx_dialysis_2015_2024',9,11,40,2,268.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2020',NULL),
(495,'cihi_xlsx_dialysis_2015_2024',9,12,40,2,264.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2021',NULL),
(496,'cihi_xlsx_dialysis_2015_2024',9,13,40,2,270.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2022',NULL),
(497,'cihi_xlsx_dialysis_2015_2024',9,14,40,2,257.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2023',NULL),
(498,'cihi_xlsx_dialysis_2015_2024',9,15,40,2,233.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Man. / RPMP, 2024',NULL),
(499,'cihi_xlsx_dialysis_2015_2024',8,6,4,2,3038,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2015',NULL),
(500,'cihi_xlsx_dialysis_2015_2024',8,7,4,2,3076,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2016',NULL),
(501,'cihi_xlsx_dialysis_2015_2024',8,8,4,2,3105,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2017',NULL),
(502,'cihi_xlsx_dialysis_2015_2024',8,9,4,2,3290,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2018',NULL),
(503,'cihi_xlsx_dialysis_2015_2024',8,10,4,2,3306,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2019',NULL),
(504,'cihi_xlsx_dialysis_2015_2024',8,11,4,2,3386,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2020',NULL),
(505,'cihi_xlsx_dialysis_2015_2024',8,12,4,2,3332,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2021',NULL),
(506,'cihi_xlsx_dialysis_2015_2024',8,13,4,2,3238,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2022',NULL),
(507,'cihi_xlsx_dialysis_2015_2024',8,14,4,2,3260,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2023',NULL),
(508,'cihi_xlsx_dialysis_2015_2024',8,15,4,2,3128,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / N, 2024',NULL),
(509,'cihi_xlsx_dialysis_2015_2024',8,6,40,2,221.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2015',NULL),
(510,'cihi_xlsx_dialysis_2015_2024',8,7,40,2,221.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2016',NULL),
(511,'cihi_xlsx_dialysis_2015_2024',8,8,40,2,220.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2017',NULL),
(512,'cihi_xlsx_dialysis_2015_2024',8,9,40,2,229.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2018',NULL),
(513,'cihi_xlsx_dialysis_2015_2024',8,10,40,2,226.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2019',NULL),
(514,'cihi_xlsx_dialysis_2015_2024',8,11,40,2,229.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2020',NULL),
(515,'cihi_xlsx_dialysis_2015_2024',8,12,40,2,224.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2021',NULL),
(516,'cihi_xlsx_dialysis_2015_2024',8,13,40,2,213.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2022',NULL),
(517,'cihi_xlsx_dialysis_2015_2024',8,14,40,2,208.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2023',NULL),
(518,'cihi_xlsx_dialysis_2015_2024',8,15,40,2,194,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Ont. / RPMP, 2024',NULL),
(519,'cihi_xlsx_dialysis_2015_2024',7,6,4,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2015',NULL),
(520,'cihi_xlsx_dialysis_2015_2024',7,7,4,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2016',NULL),
(521,'cihi_xlsx_dialysis_2015_2024',7,8,4,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2017',NULL),
(522,'cihi_xlsx_dialysis_2015_2024',7,9,4,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2018',NULL),
(523,'cihi_xlsx_dialysis_2015_2024',7,10,4,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2019',NULL),
(524,'cihi_xlsx_dialysis_2015_2024',7,11,4,2,1159,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2020',NULL),
(525,'cihi_xlsx_dialysis_2015_2024',7,12,4,2,1163,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2021',NULL),
(526,'cihi_xlsx_dialysis_2015_2024',7,13,4,2,1126,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2022',NULL),
(527,'cihi_xlsx_dialysis_2015_2024',7,14,4,2,1113,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2023',NULL),
(528,'cihi_xlsx_dialysis_2015_2024',7,15,4,2,1017,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / N, 2024',NULL),
(529,'cihi_xlsx_dialysis_2015_2024',7,6,40,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2015',NULL),
(530,'cihi_xlsx_dialysis_2015_2024',7,7,40,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2016',NULL),
(531,'cihi_xlsx_dialysis_2015_2024',7,8,40,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2017',NULL),
(532,'cihi_xlsx_dialysis_2015_2024',7,9,40,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2018',NULL),
(533,'cihi_xlsx_dialysis_2015_2024',7,10,40,2,NULL,'missing',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2019',NULL),
(534,'cihi_xlsx_dialysis_2015_2024',7,11,40,2,135.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2020',NULL),
(535,'cihi_xlsx_dialysis_2015_2024',7,12,40,2,135.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2021',NULL),
(536,'cihi_xlsx_dialysis_2015_2024',7,13,40,2,129.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2022',NULL),
(537,'cihi_xlsx_dialysis_2015_2024',7,14,40,2,125.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2023',NULL),
(538,'cihi_xlsx_dialysis_2015_2024',7,15,40,2,112.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Que.* / RPMP, 2024',NULL),
(539,'cihi_xlsx_dialysis_2015_2024',6,6,4,2,156,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2015',NULL),
(540,'cihi_xlsx_dialysis_2015_2024',6,7,4,2,105,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2016',NULL),
(541,'cihi_xlsx_dialysis_2015_2024',6,8,4,2,125,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2017',NULL),
(542,'cihi_xlsx_dialysis_2015_2024',6,9,4,2,118,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2018',NULL),
(543,'cihi_xlsx_dialysis_2015_2024',6,10,4,2,127,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2019',NULL),
(544,'cihi_xlsx_dialysis_2015_2024',6,11,4,2,140,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2020',NULL),
(545,'cihi_xlsx_dialysis_2015_2024',6,12,4,2,146,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2021',NULL),
(546,'cihi_xlsx_dialysis_2015_2024',6,13,4,2,164,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2022',NULL),
(547,'cihi_xlsx_dialysis_2015_2024',6,14,4,2,184,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2023',NULL),
(548,'cihi_xlsx_dialysis_2015_2024',6,15,4,2,196,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / N, 2024',NULL),
(549,'cihi_xlsx_dialysis_2015_2024',6,6,40,2,205.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2015',NULL),
(550,'cihi_xlsx_dialysis_2015_2024',6,7,40,2,137.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2016',NULL),
(551,'cihi_xlsx_dialysis_2015_2024',6,8,40,2,163,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2017',NULL),
(552,'cihi_xlsx_dialysis_2015_2024',6,9,40,2,153.1,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2018',NULL),
(553,'cihi_xlsx_dialysis_2015_2024',6,10,40,2,163.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2019',NULL),
(554,'cihi_xlsx_dialysis_2015_2024',6,11,40,2,178.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2020',NULL),
(555,'cihi_xlsx_dialysis_2015_2024',6,12,40,2,184.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2021',NULL),
(556,'cihi_xlsx_dialysis_2015_2024',6,13,40,2,202.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2022',NULL),
(557,'cihi_xlsx_dialysis_2015_2024',6,14,40,2,221.1,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2023',NULL),
(558,'cihi_xlsx_dialysis_2015_2024',6,15,40,2,229.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.B. / RPMP, 2024',NULL),
(559,'cihi_xlsx_dialysis_2015_2024',5,6,4,2,162,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2015',NULL),
(560,'cihi_xlsx_dialysis_2015_2024',5,7,4,2,172,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2016',NULL),
(561,'cihi_xlsx_dialysis_2015_2024',5,8,4,2,189,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2017',NULL),
(562,'cihi_xlsx_dialysis_2015_2024',5,9,4,2,182,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2018',NULL),
(563,'cihi_xlsx_dialysis_2015_2024',5,10,4,2,193,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2019',NULL),
(564,'cihi_xlsx_dialysis_2015_2024',5,11,4,2,197,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2020',NULL),
(565,'cihi_xlsx_dialysis_2015_2024',5,12,4,2,221,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2021',NULL),
(566,'cihi_xlsx_dialysis_2015_2024',5,13,4,2,210,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2022',NULL),
(567,'cihi_xlsx_dialysis_2015_2024',5,14,4,2,195,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2023',NULL),
(568,'cihi_xlsx_dialysis_2015_2024',5,15,4,2,203,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / N, 2024',NULL),
(569,'cihi_xlsx_dialysis_2015_2024',5,6,40,2,172.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2015',NULL),
(570,'cihi_xlsx_dialysis_2015_2024',5,7,40,2,182.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2016',NULL),
(571,'cihi_xlsx_dialysis_2015_2024',5,8,40,2,198.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2017',NULL),
(572,'cihi_xlsx_dialysis_2015_2024',5,9,40,2,189.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2018',NULL),
(573,'cihi_xlsx_dialysis_2015_2024',5,10,40,2,197.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2019',NULL),
(574,'cihi_xlsx_dialysis_2015_2024',5,11,40,2,199.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2020',NULL),
(575,'cihi_xlsx_dialysis_2015_2024',5,12,40,2,221,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2021',NULL),
(576,'cihi_xlsx_dialysis_2015_2024',5,13,40,2,204.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2022',NULL),
(577,'cihi_xlsx_dialysis_2015_2024',5,14,40,2,184.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2023',NULL),
(578,'cihi_xlsx_dialysis_2015_2024',5,15,40,2,188.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.S. / RPMP, 2024',NULL),
(579,'cihi_xlsx_dialysis_2015_2024',4,6,4,2,19,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2015',NULL),
(580,'cihi_xlsx_dialysis_2015_2024',4,7,4,2,26,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2016',NULL),
(581,'cihi_xlsx_dialysis_2015_2024',4,8,4,2,40,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2017',NULL),
(582,'cihi_xlsx_dialysis_2015_2024',4,9,4,2,25,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2018',NULL),
(583,'cihi_xlsx_dialysis_2015_2024',4,10,4,2,20,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2019',NULL),
(584,'cihi_xlsx_dialysis_2015_2024',4,11,4,2,27,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2020',NULL),
(585,'cihi_xlsx_dialysis_2015_2024',4,12,4,2,32,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2021',NULL),
(586,'cihi_xlsx_dialysis_2015_2024',4,13,4,2,21,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2022',NULL),
(587,'cihi_xlsx_dialysis_2015_2024',4,14,4,2,23,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2023',NULL),
(588,'cihi_xlsx_dialysis_2015_2024',4,15,4,2,28,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / N, 2024',NULL),
(589,'cihi_xlsx_dialysis_2015_2024',4,6,40,2,131.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2015',NULL),
(590,'cihi_xlsx_dialysis_2015_2024',4,7,40,2,177,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2016',NULL),
(591,'cihi_xlsx_dialysis_2015_2024',4,8,40,2,267.1,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2017',NULL),
(592,'cihi_xlsx_dialysis_2015_2024',4,9,40,2,164.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2018',NULL),
(593,'cihi_xlsx_dialysis_2015_2024',4,10,40,2,128.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2019',NULL),
(594,'cihi_xlsx_dialysis_2015_2024',4,11,40,2,169.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2020',NULL),
(595,'cihi_xlsx_dialysis_2015_2024',4,12,40,2,197.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2021',NULL),
(596,'cihi_xlsx_dialysis_2015_2024',4,13,40,2,125.6,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2022',NULL),
(597,'cihi_xlsx_dialysis_2015_2024',4,14,40,2,132.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2023',NULL),
(598,'cihi_xlsx_dialysis_2015_2024',4,15,40,2,156.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / P.E.I. / RPMP, 2024',NULL),
(599,'cihi_xlsx_dialysis_2015_2024',3,6,4,2,160,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2015',NULL),
(600,'cihi_xlsx_dialysis_2015_2024',3,7,4,2,135,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2016',NULL);
INSERT INTO observation (observation_id,dataset_id,geography_id,period_id,indicator_id,category_id,value,value_status,is_reporting_source,evidence,notes) VALUES
(601,'cihi_xlsx_dialysis_2015_2024',3,8,4,2,109,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2017',NULL),
(602,'cihi_xlsx_dialysis_2015_2024',3,9,4,2,142,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2018',NULL),
(603,'cihi_xlsx_dialysis_2015_2024',3,10,4,2,144,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2019',NULL),
(604,'cihi_xlsx_dialysis_2015_2024',3,11,4,2,113,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2020',NULL),
(605,'cihi_xlsx_dialysis_2015_2024',3,12,4,2,124,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2021',NULL),
(606,'cihi_xlsx_dialysis_2015_2024',3,13,4,2,111,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2022',NULL),
(607,'cihi_xlsx_dialysis_2015_2024',3,14,4,2,126,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2023',NULL),
(608,'cihi_xlsx_dialysis_2015_2024',3,15,4,2,131,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / N, 2024',NULL),
(609,'cihi_xlsx_dialysis_2015_2024',3,6,40,2,302.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2015',NULL),
(610,'cihi_xlsx_dialysis_2015_2024',3,7,40,2,254.9,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2016',NULL),
(611,'cihi_xlsx_dialysis_2015_2024',3,8,40,2,205.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2017',NULL),
(612,'cihi_xlsx_dialysis_2015_2024',3,9,40,2,268.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2018',NULL),
(613,'cihi_xlsx_dialysis_2015_2024',3,10,40,2,272.9,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2019',NULL),
(614,'cihi_xlsx_dialysis_2015_2024',3,11,40,2,214.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2020',NULL),
(615,'cihi_xlsx_dialysis_2015_2024',3,12,40,2,235.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2021',NULL),
(616,'cihi_xlsx_dialysis_2015_2024',3,13,40,2,208.9,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2022',NULL),
(617,'cihi_xlsx_dialysis_2015_2024',3,14,40,2,233.8,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2023',NULL),
(618,'cihi_xlsx_dialysis_2015_2024',3,15,40,2,240.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / N.L. / RPMP, 2024',NULL),
(619,'cihi_xlsx_dialysis_2015_2024',1,6,4,2,5511,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2015','Excludes Quebec (CORR coverage).'),
(620,'cihi_xlsx_dialysis_2015_2024',1,7,4,2,5658,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2016','Excludes Quebec (CORR coverage).'),
(621,'cihi_xlsx_dialysis_2015_2024',1,8,4,2,5707,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2017','Excludes Quebec (CORR coverage).'),
(622,'cihi_xlsx_dialysis_2015_2024',1,9,4,2,6038,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2018','Excludes Quebec (CORR coverage).'),
(623,'cihi_xlsx_dialysis_2015_2024',1,10,4,2,6187,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2019','Excludes Quebec (CORR coverage).'),
(624,'cihi_xlsx_dialysis_2015_2024',1,11,4,2,6250,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2020','Excludes Quebec (CORR coverage).'),
(625,'cihi_xlsx_dialysis_2015_2024',1,12,4,2,6178,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2021','Excludes Quebec (CORR coverage).'),
(626,'cihi_xlsx_dialysis_2015_2024',1,13,4,2,6096,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2022','Excludes Quebec (CORR coverage).'),
(627,'cihi_xlsx_dialysis_2015_2024',1,14,4,2,6239,'reported',0,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2023','Excludes Quebec (CORR coverage).'),
(628,'cihi_xlsx_dialysis_2015_2024',1,15,4,2,6069,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / N, 2024','Excludes Quebec (CORR coverage).'),
(629,'cihi_xlsx_dialysis_2015_2024',1,6,40,2,200.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2015','Excludes Quebec (CORR coverage).'),
(630,'cihi_xlsx_dialysis_2015_2024',1,7,40,2,202.9,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2016','Excludes Quebec (CORR coverage).'),
(631,'cihi_xlsx_dialysis_2015_2024',1,8,40,2,202,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2017','Excludes Quebec (CORR coverage).'),
(632,'cihi_xlsx_dialysis_2015_2024',1,9,40,2,210.5,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2018','Excludes Quebec (CORR coverage).'),
(633,'cihi_xlsx_dialysis_2015_2024',1,10,40,2,212.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2019','Excludes Quebec (CORR coverage).'),
(634,'cihi_xlsx_dialysis_2015_2024',1,11,40,2,212,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2020','Excludes Quebec (CORR coverage).'),
(635,'cihi_xlsx_dialysis_2015_2024',1,12,40,2,208.2,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2021','Excludes Quebec (CORR coverage).'),
(636,'cihi_xlsx_dialysis_2015_2024',1,13,40,2,201.4,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2022','Excludes Quebec (CORR coverage).'),
(637,'cihi_xlsx_dialysis_2015_2024',1,14,40,2,199.7,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2023','Excludes Quebec (CORR coverage).'),
(638,'cihi_xlsx_dialysis_2015_2024',1,15,40,2,188.3,'reported',1,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3 / Canada (without Que.) / RPMP, 2024','Excludes Quebec (CORR coverage).'),
(639,'srtr_adr_2024',2,15,22,2,147091,'reported',1,'Kidney waitlist, total including multi-center listings: 147,091 (2024)',NULL),
(640,'srtr_adr_2024',2,4,22,2,139715,'reported',1,'147,091 (2024) vs 139,715 (2013)',NULL),
(641,'srtr_adr_2024',2,15,22,1,143982,'reported',1,'rose slightly to 143,982 in 2024 (from 141,865 in 2023)',NULL),
(642,'srtr_adr_2024',2,14,22,1,141865,'reported',1,'rose slightly to 143,982 in 2024 (from 141,865 in 2023)',NULL),
(643,'srtr_adr_2024',2,10,22,1,144058,'reported',1,'approached the prepandemic peak of 144,058 in 2019',NULL),
(644,'srtr_adr_2024',2,15,23,2,50481,'reported',1,'In 2024, there were 50,481 patients added to the kidney transplant waiting list, compared with 38,622 in 2013.',NULL),
(645,'srtr_adr_2024',2,4,23,2,38622,'reported',1,'In 2024, there were 50,481 patients added to the kidney transplant waiting list, compared with 38,622 in 2013.',NULL),
(646,'srtr_adr_2024',2,15,23,1,49249,'reported',1,'reached a record 49,249 in 2024',NULL),
(647,'srtr_adr_2024',2,11,23,1,37401,'reported',1,'Following a decline to 37,401 adult additions ... in 2020',NULL),
(648,'srtr_adr_2024',2,15,23,3,1232,'reported',1,'New pediatric waitlist additions: 1,232 in 2024',NULL),
(649,'srtr_adr_2024',2,15,24,2,28492,'reported',1,'kidney transplants increasing to 28,492 in 2024 from 17,658',NULL),
(650,'srtr_adr_2024',2,4,24,2,17658,'reported',1,'kidney transplants increasing to 28,492 in 2024 from 17,658',NULL),
(651,'srtr_adr_2024',2,15,24,1,27660,'reported',1,'There were a record 27,660 adult kidney transplants in 2024, albeit with only modest growth from 27,351 in 2023',NULL),
(652,'srtr_adr_2024',2,14,24,1,27351,'reported',1,'There were a record 27,660 adult kidney transplants in 2024, albeit with only modest growth from 27,351 in 2023',NULL),
(653,'srtr_adr_2024',2,15,24,3,832,'reported',1,'Pediatric kidney transplants: 832 in 2024',NULL),
(654,'srtr_adr_2024',2,10,26,2,6867,'reported',1,'Following a peak of 6,867 LDKTs in 2019, the number declined to 5,234 in 2020 ... then trended upward to 6,419 in 2024.',NULL),
(655,'srtr_adr_2024',2,11,26,2,5234,'reported',1,'Following a peak of 6,867 LDKTs in 2019, the number declined to 5,234 in 2020 ... then trended upward to 6,419 in 2024.',NULL),
(656,'srtr_adr_2024',2,15,26,2,6419,'reported',1,'Following a peak of 6,867 LDKTs in 2019, the number declined to 5,234 in 2020 ... then trended upward to 6,419 in 2024.',NULL),
(657,'srtr_adr_2024',2,15,27,2,15937,'reported',1,'reaching a record 15,937 (deceased donors with at least one kidney recovered)',NULL),
(658,'srtr_adr_2024',2,15,28,2,16989,'reported',1,'Of the 16,989 deceased donors, 9,705 were from donation after brain death (DBD) and 7,284 were from donation after circulatory death (DCD).',NULL),
(659,'srtr_adr_2024',2,11,28,2,12590,'reported',1,'12,590 deceased donors in 2020',NULL),
(660,'srtr_adr_2024',2,15,29,2,7024,'reported',1,'There were 7,024 living donors in 2024.',NULL),
(661,'srtr_adr_2024',2,15,30,1,3743,'reported',1,'there were 3,743 candidates removed from the waiting list due to death',NULL),
(662,'srtr_adr_2024',2,13,30,1,4734,'reported',1,'4,734 removed due to death in 2022',NULL),
(663,'srtr_adr_2024',2,15,31,1,4.7,'reported',1,'pretransplant mortality rates declined in 2024 to 4.7 deaths per 100 patient-years, down from 6.2 in 2021',NULL),
(664,'srtr_adr_2024',2,12,31,1,6.2,'reported',1,'pretransplant mortality rates declined in 2024 to 4.7 deaths per 100 patient-years, down from 6.2 in 2021',NULL),
(665,'srtr_adr_2024',2,15,32,2,29.3,'reported',1,'In 2024, 29.3% of recovered kidneys were not transplanted, up from 18.2% nonuse in 2013',NULL),
(666,'srtr_adr_2024',2,4,32,2,18.2,'reported',1,'In 2024, 29.3% of recovered kidneys were not transplanted, up from 18.2% nonuse in 2013',NULL),
(667,'cihi_annual_2014_2023',1,14,20,2,23.72,'derived',1,'ca_deceased_donors 2023 = 951 (cihi_annual_2014_2023) / population 40,097,761 on 2023-07-01 (statcan_demog_2023) x 1,000,000',NULL),
(668,'cihi_xlsx_historical_1981_2024',1,15,20,2,21.68,'derived',1,'ca_deceased_donors 2024 = 895 (cihi_xlsx_historical_1981_2024) / population 41,288,599 on 2024-07-01 (statcan_demog_2024) x 1,000,000',NULL),
(669,'cihi_annual_2014_2023',1,14,21,2,14.81,'derived',1,'ca_living_donors 2023 = 594 (cihi_annual_2014_2023) / population 40,097,761 on 2023-07-01 (statcan_demog_2023) x 1,000,000',NULL),
(670,'cihi_xlsx_historical_1981_2024',1,15,21,2,14.34,'derived',1,'ca_living_donors 2024 = 592 (cihi_xlsx_historical_1981_2024) / population 41,288,599 on 2024-07-01 (statcan_demog_2024) x 1,000,000',NULL),
(671,'srtr_adr_2024',2,15,33,2,49.95,'derived',1,'us_deceased_donors_all_organs 2024 = 16,989 (srtr_adr_2024) / population 340.1 million on 2024-07-01 (census_v2024) x 1,000,000','U.S. population published rounded to 0.1 million.'),
(672,'srtr_adr_2024',2,15,34,2,20.65,'derived',1,'us_living_donors_all_organs 2024 = 7,024 (srtr_adr_2024) / population 340.1 million on 2024-07-01 (census_v2024) x 1,000,000','U.S. population published rounded to 0.1 million.'),
(673,'cihi_xlsx_historical_1981_2024',1,14,41,2,50.18,'derived',1,'ca_kidney_transplants 2023 = 2,012 (cihi_xlsx_historical_1981_2024) / population 40,097,761 on 2023-07-01 (statcan_demog_2023) x 1,000,000',NULL),
(674,'cihi_xlsx_historical_1981_2024',1,15,41,2,44.15,'derived',1,'ca_kidney_transplants 2024 = 1,823 (cihi_xlsx_historical_1981_2024) / population 41,288,599 on 2024-07-01 (statcan_demog_2024) x 1,000,000',NULL),
(675,'srtr_adr_2024',2,15,42,2,83.78,'derived',1,'us_kidney_transplants 2024 = 28,492 (srtr_adr_2024) / population 340.1 million on 2024-07-01 (census_v2024) x 1,000,000','U.S. population published rounded to 0.1 million.');

-- policy_context: 6 rows
INSERT INTO policy_context (context_id,dataset_id,geography_id,topic,summary,effective_date,review_date,source_title,source_url,evidence) VALUES
(1,'provincial_policy_pages',5,'Consent model','Deemed (presumed) consent for organ and tissue donation after death; residents can opt out.','2021-01-18','2026-11-28','Changes to organ and tissue donation - Government of Nova Scotia','https://novascotia.ca/organ-and-tissue-donation-changes/','you will be seen as having consented to organ and tissue donation after death.'),
(2,'provincial_policy_pages',5,'Registration channel','Donation decisions are recorded in the provincial health card registry; residents 16+ indicate their decision through Health Card renewal.','2021-01-18','2026-11-28','Organ and Tissue Donation Law Now in Effect (news release)','https://news.novascotia.ca/en/2021/01/18/organ-and-tissue-donation-law-now-effect','Donation decisions are recorded in the province''s health card registry.'),
(3,'provincial_policy_pages',8,'Consent model','Opt-in: residents must register consent to donate.',NULL,'2026-11-28','Organ and tissue donor registration - Government of Ontario','https://ontario.ca/page/organ-and-tissue-donor-registration','You need to register your consent to donate your organs and tissue.'),
(4,'provincial_policy_pages',8,'Registration channel','Register online, in person at ServiceOntario, or by mailing a Gift of Life consent form; minimum age 16.',NULL,'2026-11-28','Organ and tissue donor registration - Government of Ontario','https://ontario.ca/page/organ-and-tissue-donor-registration','Register, check or update your consent online'),
(5,'provincial_policy_pages',12,'Consent model','Opt-in registry: a registration by a person 19+ is a legally valid decision record.',NULL,'2026-11-28','Register your Decision - BC Transplant','https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/register-your-decision','If you are 19 and over, your registration constitutes a legally valid decision record.'),
(6,'provincial_policy_pages',12,'Registration channel','Register online (BC Personal Health Number required) or by paper form at Service BC, ICBC or BC Transplant offices.',NULL,'2026-11-28','About the Organ Donor Registry - BC Transplant','https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/about-the-organ-donor-registry','Everyone is encouraged to register their decision for organ donation in the Organ Donor Registry.');

-- comparison_rule: 6 rows
INSERT INTO comparison_rule (comparison_rule_id,rule_code,label,ca_indicator_id,us_indicator_id,decision,check_definition,check_unit,check_period,rationale,review_date) VALUES
(1,'CMP-01','Deceased donors per million population',20,33,'compatible','pass - both count deceased donors from whom at least one organ was recovered, national, all organs','pass - per million July 1 population (Statistics Canada exact; U.S. Census rounded to 0.1M)','pass - both 2024 calendar year (CIHI historical tables 1989-2024 and SRTR 2024 ADR)','Same concept, unit and year. Minor caveat: the U.S. denominator is published rounded to 0.1 million (effect < 0.05 pmp).','2026-11-28'),
(2,'CMP-02','Living donors per million population',21,34,'compatible','pass - living organ donors of any organ, national','pass - per million population','pass - both 2024','Same concept, unit and year (CIHI historical tables vs SRTR 2024 ADR).','2026-11-28'),
(3,'CMP-03','Size of the kidney wait-list',17,22,'incompatible','fail - CIHI counts kidney patients waiting on Dec 31 (snapshot); SRTR counts everyone listed at any time in the year incl. multi-center listings','fail - no common denominator','fail - snapshot vs period count','A point-in-time snapshot cannot be compared with a full-year cumulative count. Not compared directly.','2026-11-28'),
(4,'CMP-04','Mortality while waiting',38,31,'incompatible','fail - CIHI: kidney patients (all ages) who died while active or on hold; SRTR: adult candidates removed from the list due to death (rate per 100 patient-years for mortality)','fail - percent of removals vs rate per exposure time','fail - 2025 vs 2024','Different populations (all ages vs adult) and exposure basis. Counts are shown separately on each country''s pages, not side by side.','2026-11-28'),
(5,'CMP-05','Kidney transplants per million population',41,42,'qualified','caveat - both kidney-only transplants, all ages, national; CIHI excludes combination transplants and transplants with unknown donor type and supplements Quebec from hospital data; SRTR counts kidney transplants in the Kidney chapter','pass - per million July 1 population','pass - both 2024','Same year and unit; shown with a caveat because counting rules for combination and unknown-donor transplants are not identical.','2026-11-28'),
(6,'CMP-06','Time to transplant',NULL,NULL,'incompatible','fail - CIHI median days from dialysis start to transplant (recipients only, excl. Quebec) vs SRTR % of listed candidates transplanted within 1 year','fail - median days vs percentage','n/a','Dialysis-to-transplant time is not interchangeable with time on the wait-list (D.4.2 section 1.1).','2026-11-28');

-- etl_run: 1 rows
INSERT INTO etl_run (run_id,started_at,finished_at,status,rows_staged,rows_approved,rows_quarantined) VALUES
('20261129T130739Z','2026-11-29 13:07:54','2026-11-29 13:07:54','committed',666,675,1);

-- dq_issue: 99 rows
INSERT INTO dq_issue (issue_id,run_id,dataset_id,check_name,severity,record_key,field_name,detail,quarantined) VALUES
(1,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 1A: workbook matches stored extract cell for cell',0),
(2,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx ca_kidney_transplants: provinces sum = Canada (1869)',0),
(3,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2A: workbook matches stored extract cell for cell',0),
(4,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx ca_kidney_waitlist_dec31: provinces sum = Canada (3037)',0),
(5,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 2C: workbook matches stored extract cell for cell',0),
(6,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx / Table 4: workbook matches stored extract cell for cell',0),
(7,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 1A: workbook matches stored extract cell for cell',0),
(8,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx ca_kidney_transplants: provinces sum = Canada (1861)',0),
(9,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2A: workbook matches stored extract cell for cell',0),
(10,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx ca_kidney_waitlist_dec31: provinces sum = Canada (2834)',0),
(11,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 2C: workbook matches stored extract cell for cell',0),
(12,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx / Table 4: workbook matches stored extract cell for cell',0),
(13,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 1: workbook matches stored extract cell for cell',0),
(14,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'historical-odt-volumes-1981-2024-data-tables-en.xlsx / Table 2: workbook matches stored extract cell for cell',0),
(15,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx / Table 3: workbook matches stored extract cell for cell',0),
(16,'20261129T130739Z',NULL,'scope','info',NULL,NULL,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx: row ''Canada (with Que.)*'' not loaded (national incl. partial Quebec dialysis-only data; project series excludes Quebec)',0),
(17,'20261129T130739Z',NULL,'scope','info',NULL,NULL,'dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx: row ''Canada (with Que.)*'' not loaded (national incl. partial Quebec dialysis-only data; project series excludes Quebec)',0),
(18,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_total|CA-QC|CY2015|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(19,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_total|CA-QC|CY2016|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(20,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_total|CA-QC|CY2017|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(21,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_total|CA-QC|CY2018|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(22,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_total|CA-QC|CY2019|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(23,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_rate_pmp|CA-QC|CY2015|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(24,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_rate_pmp|CA-QC|CY2016|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(25,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_rate_pmp|CA-QC|CY2017|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(26,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_rate_pmp|CA-QC|CY2018|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(27,'20261129T130739Z','cihi_xlsx_dialysis_2015_2024','missing_value','warning','ca_incident_eskd_rate_pmp|CA-QC|CY2019|all ages|cihi_xlsx_dialysis_2015_2024','value','value is missing (raw ''—''); stored as NULL',0),
(28,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2014 (cihi_annual_2014_2023) = sum of components (5242)',0),
(29,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2015 (cihi_annual_2014_2023) = sum of components (5510)',0),
(30,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2016 (cihi_annual_2014_2023) = sum of components (5656)',0),
(31,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2017 (cihi_annual_2014_2023) = sum of components (5704)',0),
(32,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2018 (cihi_annual_2014_2023) = sum of components (6035)',0),
(33,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2019 (cihi_annual_2014_2023) = sum of components (6187)',0),
(34,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2020 (cihi_annual_2014_2023) = sum of components (6246)',0),
(35,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2021 (cihi_annual_2014_2023) = sum of components (6170)',0),
(36,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2022 (cihi_annual_2014_2023) = sum of components (6089)',0),
(37,'20261129T130739Z',NULL,'reconciliation','info',NULL,NULL,'ESKD total 2023 (cihi_annual_2014_2023) = sum of components (6243)',0),
(38,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2015|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2015: values differ by release {''cihi_annual_2014_2023'': 5510.0, ''cihi_xlsx_dialysis_2015_2024'': 5511.0}; reporting source = cihi_annual_2014_2023',0),
(39,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2016|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2016: values differ by release {''cihi_annual_2014_2023'': 5656.0, ''cihi_xlsx_dialysis_2015_2024'': 5658.0}; reporting source = cihi_annual_2014_2023',0),
(40,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2017|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2017: values differ by release {''cihi_annual_2014_2023'': 5704.0, ''cihi_xlsx_dialysis_2015_2024'': 5707.0}; reporting source = cihi_annual_2014_2023',0),
(41,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2018|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2018: values differ by release {''cihi_annual_2014_2023'': 6035.0, ''cihi_xlsx_dialysis_2015_2024'': 6038.0}; reporting source = cihi_annual_2014_2023',0),
(42,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_incident_eskd_total|CA|CY2019|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_incident_eskd_total'', ''CA'', ''CY2019'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(43,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2020|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2020: values differ by release {''cihi_annual_2014_2023'': 6246.0, ''cihi_xlsx_dialysis_2015_2024'': 6250.0}; reporting source = cihi_annual_2014_2023',0),
(44,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2021|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2021: values differ by release {''cihi_annual_2014_2023'': 6170.0, ''cihi_xlsx_dialysis_2015_2024'': 6178.0}; reporting source = cihi_annual_2014_2023',0),
(45,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2022|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2022: values differ by release {''cihi_annual_2014_2023'': 6089.0, ''cihi_xlsx_dialysis_2015_2024'': 6096.0}; reporting source = cihi_annual_2014_2023',0),
(46,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_incident_eskd_total|CA|CY2023|all ages|cihi_annual_2014_2023','value','ca_incident_eskd_total CA CY2023: values differ by release {''cihi_annual_2014_2023'': 6243.0, ''cihi_xlsx_dialysis_2015_2024'': 6239.0}; reporting source = cihi_annual_2014_2023',0),
(47,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2014|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2014'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(48,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2015|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2015'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(49,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2016|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2016'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(50,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2017|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2017'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(51,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2018|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2018'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(52,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_deceased_donors|CA|CY2019|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2019'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(53,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_deceased_donors|CA|CY2020|all ages|cihi_annual_2014_2023','value','ca_deceased_donors CA CY2020: values differ by release {''cihi_annual_2014_2023'': 731.0, ''cihi_xlsx_historical_1981_2024'': 731.0, ''cihi_xlsx_summary_2024'': 734.0}; reporting source = cihi_annual_2014_2023',0),
(54,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_deceased_donors|CA|CY2021|all ages|cihi_annual_2014_2023','value','ca_deceased_donors CA CY2021: values differ by release {''cihi_annual_2014_2023'': 736.0, ''cihi_xlsx_historical_1981_2024'': 736.0, ''cihi_xlsx_summary_2025'': 734.0, ''cihi_xlsx_summary_2024'': 734.0}; reporting source = cihi_annual_2014_2023',0),
(55,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_deceased_donors|CA|CY2022|all ages|cihi_annual_2014_2023','value','ca_deceased_donors CA CY2022: values differ by release {''cihi_annual_2014_2023'': 827.0, ''cihi_xlsx_historical_1981_2024'': 827.0, ''cihi_xlsx_summary_2025'': 823.0, ''cihi_xlsx_summary_2024'': 823.0}; reporting source = cihi_annual_2014_2023',0),
(56,'20261129T130739Z','cihi_annual_2014_2023','cross_release_revision','warning','ca_deceased_donors|CA|CY2023|all ages|cihi_annual_2014_2023','value','ca_deceased_donors CA CY2023: values differ by release {''cihi_annual_2014_2023'': 951.0, ''cihi_xlsx_historical_1981_2024'': 951.0, ''cihi_xlsx_summary_2025'': 950.0, ''cihi_xlsx_summary_2024'': 951.0}; reporting source = cihi_annual_2014_2023',0),
(57,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2014|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2014'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(58,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2015|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2015'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(59,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2016|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2016'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(60,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2017|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2017'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(61,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2018|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2018'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(62,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2019|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2019'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(63,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2020|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2020'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(64,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2021|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2021'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(65,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2022|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2022'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(66,'20261129T130739Z','cihi_annual_2014_2023','source_selection','info','ca_living_donors|CA|CY2023|all ages|cihi_annual_2014_2023',NULL,'2 sources agree for (''ca_living_donors'', ''CA'', ''CY2023'', ''all ages''); reporting source = cihi_annual_2014_2023',0),
(67,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_solid_organ_transplants|CA|CY2025|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_solid_organ_transplants'', ''CA'', ''CY2025'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(68,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA|CY2025|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA'', ''CY2025'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(69,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_waitlist_all_organs_dec31|CA|DEC31-2025|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_waitlist_all_organs_dec31'', ''CA'', ''DEC31-2025'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(70,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_waitlist_removals|CA|CY2025|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_waitlist_removals'', ''CA'', ''CY2025'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(71,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-BC|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-BC'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(72,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-BC|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-BC'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(73,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-BC|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-BC'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(74,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-BC|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-BC'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(75,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-AB|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-AB'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(76,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-AB|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-AB'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(77,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-AB|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-AB'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(78,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-AB|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-AB'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(79,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-SK|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-SK'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(80,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-SK|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-SK'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(81,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-SK|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-SK'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(82,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-SK|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-SK'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(83,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-MB|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-MB'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(84,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-MB|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-MB'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(85,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-MB|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-MB'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(86,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-MB|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-MB'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(87,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-ON|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-ON'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(88,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-ON|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-ON'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(89,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-ON|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-ON'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(90,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-ON|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-ON'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(91,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-QC|CY2021|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-QC'', ''CY2021'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(92,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-QC|CY2022|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-QC'', ''CY2022'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(93,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-QC|CY2023|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-QC'', ''CY2023'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(94,'20261129T130739Z','cihi_xlsx_summary_2025','source_selection','info','ca_deceased_donors|CA-QC|CY2024|all ages|cihi_xlsx_summary_2025',NULL,'2 sources agree for (''ca_deceased_donors'', ''CA-QC'', ''CY2024'', ''all ages''); reporting source = cihi_xlsx_summary_2025',0),
(95,'20261129T130739Z','cihi_xlsx_historical_1981_2024','cross_release_revision','warning','ca_deceased_donors|CA|CY2024|all ages|cihi_xlsx_historical_1981_2024','value','ca_deceased_donors CA CY2024: values differ by release {''cihi_xlsx_historical_1981_2024'': 895.0, ''cihi_xlsx_summary_2025'': 896.0, ''cihi_xlsx_summary_2024'': 894.0}; reporting source = cihi_xlsx_historical_1981_2024',0),
(96,'20261129T130739Z','cihi_xlsx_historical_1981_2024','cross_release_revision','warning','ca_kidney_transplants|CA|CY2024|all ages|cihi_xlsx_historical_1981_2024','value','ca_kidney_transplants CA CY2024: values differ by release {''cihi_xlsx_historical_1981_2024'': 1823.0, ''cihi_xlsx_summary_2024'': 1861.0}; reporting source = cihi_xlsx_historical_1981_2024',0),
(97,'20261129T130739Z','cihi_xlsx_historical_1981_2024','cross_release_revision','warning','ca_kidney_transplants_deceased|CA|CY2024|all ages|cihi_xlsx_historical_1981_2024','value','ca_kidney_transplants_deceased CA CY2024: values differ by release {''cihi_xlsx_historical_1981_2024'': 1329.0, ''cihi_xlsx_summary_2024'': 1370.0}; reporting source = cihi_xlsx_historical_1981_2024',0),
(98,'20261129T130739Z','cihi_xlsx_historical_1981_2024','cross_release_revision','warning','ca_kidney_transplants_living|CA|CY2024|all ages|cihi_xlsx_historical_1981_2024','value','ca_kidney_transplants_living CA CY2024: values differ by release {''cihi_xlsx_historical_1981_2024'': 494.0, ''cihi_xlsx_summary_2024'': 491.0}; reporting source = cihi_xlsx_historical_1981_2024',0),
(99,'20261129T130739Z','statcan_demog_2024','duplicate','critical','population|CA|2023-07-01|all ages|statcan_demog_2024','population','population conflict for (''CA'', 2023): 40,083,484 (derived, 2024 release (2024-09-25)) superseded by 40,097,761 (exact)',1);

SET FOREIGN_KEY_CHECKS = 1;

-- Quick check: expect source_dataset=13, geography=17, reporting_period=19, indicator=42, category=3, observation=675, policy_context=6, comparison_rule=6, etl_run=1, dq_issue=99
SELECT 'observation' AS tbl, COUNT(*) AS n FROM observation UNION ALL SELECT 'source_dataset', COUNT(*) FROM source_dataset UNION ALL SELECT 'vw_observation_report', COUNT(*) FROM vw_observation_report;
