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
