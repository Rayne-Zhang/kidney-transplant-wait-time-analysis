# Data dictionary (FR-04, NFR-07)

Generated from `sql/schema_sqlite.sql` (same columns as `sql/schema.sql`) and `config/indicators.json`.

## Conventions

* **Geography codes**: ISO 3166-2 style – `CA`, `CA-NL`, `CA-PE`, `CA-NS`, `CA-NB`, `CA-QC`, `CA-ON`, `CA-MB`, `CA-SK`, `CA-AB`, `CA-BC`, `CA-YT`, `CA-NT`, `CA-NU`, `US`; CIHI donor regions `CA-ATL` (Atlantic: NL, PE, NS, NB – 2024 release) and `CA-OATL` (Other Atlantic: NL, PE, NB – 2025 release).
* **Periods**: `CY<year>` = calendar year (Jan 1–Dec 31); `DEC31-<year>` = point-in-time snapshot on Dec 31; `JUL1-<year>` = July 1 population reference.
* **Dates**: ISO 8601 `YYYY-MM-DD`.
* **value_status**: `reported` (published value or a documented sum of published cells), `derived` (calculated by the pipeline, formula in `evidence`), `missing`, `suppressed`, `not_applicable`. Missing/suppressed values are NULL – never 0.
* **Population groups** (`category`, dimension `age_group`): `all ages`, `adult`, `pediatric` – only where the source reports them.
* **Kidney columns** in CIHI Tables 1A/2A/2C: Kidney single pediatric + Kidney single adult + En bloc kidney pediatric + En bloc kidney adult (combination transplants excluded; `n/a` cells not applicable).
* **Units**: counts are whole numbers; percentages are 0–100 as published (rounded by the source); rates state their denominator.

## Table `source_dataset`

| Column | Type | Null | Key |
|---|---|---|---|
| `dataset_id` | VARCHAR(64) | no | PK |
| `organization` | VARCHAR(200) | no |  |
| `title` | VARCHAR(400) | no |  |
| `url` | VARCHAR(500) | no |  |
| `source_type` | VARCHAR(40) | no |  |
| `access_method` | VARCHAR(300) | yes |  |
| `reporting_period` | VARCHAR(120) | yes |  |
| `retrieval_date` | DATE | yes |  |
| `coverage_note` | TEXT | yes |  |
| `terms` | VARCHAR(300) | yes |  |
| `file_sha256` | CHAR(64) | yes |  |
| `loaded_at` | DATETIME | no |  |

## Table `geography`

| Column | Type | Null | Key |
|---|---|---|---|
| `geography_id` | INTEGER | no | PK |
| `geography_code` | VARCHAR(10) | no |  |
| `geography_name` | VARCHAR(100) | no |  |
| `geography_level` | VARCHAR(20) | no |  |
| `country_code` | CHAR(2) | no |  |
| `parent_geography_id` | INT | yes | FK → geography.geography_id |

## Table `reporting_period`

| Column | Type | Null | Key |
|---|---|---|---|
| `period_id` | INTEGER | no | PK |
| `period_label` | VARCHAR(40) | no |  |
| `period_type` | VARCHAR(30) | no |  |
| `reporting_year` | SMALLINT | no |  |
| `start_date` | DATE | no |  |
| `end_date` | DATE | no |  |

## Table `indicator`

| Column | Type | Null | Key |
|---|---|---|---|
| `indicator_id` | INTEGER | no | PK |
| `indicator_code` | VARCHAR(80) | no |  |
| `country_code` | CHAR(2) | no |  |
| `name` | VARCHAR(200) | no |  |
| `definition` | TEXT | no |  |
| `population` | VARCHAR(200) | no |  |
| `unit` | VARCHAR(60) | no |  |
| `aggregation_rule` | VARCHAR(200) | no |  |
| `domain` | VARCHAR(20) | no |  |
| `is_derived` | INTEGER | no |  |

## Table `category`

| Column | Type | Null | Key |
|---|---|---|---|
| `category_id` | INTEGER | no | PK |
| `category_dimension` | VARCHAR(40) | no |  |
| `category_label` | VARCHAR(80) | no |  |

## Table `observation`

| Column | Type | Null | Key |
|---|---|---|---|
| `observation_id` | INTEGER | no | PK |
| `dataset_id` | VARCHAR(64) | no | FK → source_dataset.dataset_id |
| `geography_id` | INT | no | FK → geography.geography_id |
| `period_id` | INT | no | FK → reporting_period.period_id |
| `indicator_id` | INT | no | FK → indicator.indicator_id |
| `category_id` | INT | no | FK → category.category_id |
| `value` | NUMERIC | yes |  |
| `value_status` | VARCHAR(20) | no |  |
| `is_reporting_source` | INTEGER | no |  |
| `evidence` | TEXT | yes |  |
| `notes` | TEXT | yes |  |

## Table `policy_context`

| Column | Type | Null | Key |
|---|---|---|---|
| `context_id` | INTEGER | no | PK |
| `dataset_id` | VARCHAR(64) | no | FK → source_dataset.dataset_id |
| `geography_id` | INT | no | FK → geography.geography_id |
| `topic` | VARCHAR(80) | no |  |
| `summary` | TEXT | no |  |
| `effective_date` | DATE | yes |  |
| `review_date` | DATE | no |  |
| `source_title` | VARCHAR(300) | no |  |
| `source_url` | VARCHAR(500) | no |  |
| `evidence` | TEXT | yes |  |

## Table `comparison_rule`

| Column | Type | Null | Key |
|---|---|---|---|
| `comparison_rule_id` | INTEGER | no | PK |
| `rule_code` | VARCHAR(10) | no |  |
| `label` | VARCHAR(150) | no |  |
| `ca_indicator_id` | INT | yes | FK → indicator.indicator_id |
| `us_indicator_id` | INT | yes | FK → indicator.indicator_id |
| `decision` | VARCHAR(15) | no |  |
| `check_definition` | TEXT | no |  |
| `check_unit` | TEXT | no |  |
| `check_period` | TEXT | no |  |
| `rationale` | TEXT | no |  |
| `review_date` | DATE | no |  |

## Table `etl_run`

| Column | Type | Null | Key |
|---|---|---|---|
| `run_id` | VARCHAR(40) | no | PK |
| `started_at` | DATETIME | no |  |
| `finished_at` | DATETIME | yes |  |
| `status` | VARCHAR(20) | no |  |
| `rows_staged` | INT | no |  |
| `rows_approved` | INT | no |  |
| `rows_quarantined` | INT | no |  |

## Table `dq_issue`

| Column | Type | Null | Key |
|---|---|---|---|
| `issue_id` | INTEGER | no | PK |
| `run_id` | VARCHAR(40) | no | FK → etl_run.run_id |
| `dataset_id` | VARCHAR(64) | yes |  |
| `check_name` | VARCHAR(60) | no |  |
| `severity` | VARCHAR(10) | no |  |
| `record_key` | VARCHAR(300) | yes |  |
| `field_name` | VARCHAR(60) | yes |  |
| `detail` | TEXT | no |  |
| `quarantined` | INTEGER | no |  |

## Indicators

| Code | Country | Name | Definition | Population | Unit | Aggregation rule |
|---|---|---|---|---|---|---|
| `ca_incident_eskd_hemodialysis` | CA | Incident ESKD patients starting on hemodialysis | Number of new end-stage kidney disease patients whose initial renal replacement therapy was hemodialysis. | Canada excluding Quebec (CORR) | patients | count |
| `ca_incident_eskd_peritoneal` | CA | Incident ESKD patients starting on peritoneal dialysis | Number of new ESKD patients whose initial renal replacement therapy was peritoneal dialysis. | Canada excluding Quebec (CORR) | patients | count |
| `ca_incident_eskd_preemptive_tx` | CA | Incident ESKD patients receiving a pre-emptive kidney transplant | Number of new ESKD patients whose first renal replacement therapy was a kidney transplant without prior dialysis. | Canada excluding Quebec (CORR) | patients | count |
| `ca_incident_eskd_total` | CA | Incident ESKD patients, total renal replacement | Total new ESKD patients starting any renal replacement therapy (hemodialysis + peritoneal dialysis + pre-emptive transplant). | Canada excluding Quebec (CORR) / province of treatment (Quebec 2020+ dialysis only) | patients | count; must equal sum of the three components (reconciliation check) |
| `ca_deceased_donors` | CA | Deceased organ donors (all organs) | Number of deceased persons from whom at least one organ was recovered for transplant. | Canada (national series incl. Transplant Quebec data) / province or region of procurement | donors | count |
| `ca_living_donors` | CA | Living organ donors (all organs) | Number of living persons who donated an organ. | Canada (incl. Transplant Quebec data) | donors | count |
| `ca_solid_organ_transplants` | CA | Solid organ transplants (all organs) | Number of solid organ transplant procedures performed (all organ types). | Canada / province of treatment | transplants | count |
| `ca_waitlist_all_organs_dec31` | CA | Patients on the solid organ wait-list (Dec 31 snapshot) | Number of patients active or on hold on a solid organ transplant wait-list on December 31. | Canada / province of treatment | patients | point_in_time; never sum across years |
| `ca_waitlist_kidney_share_pct` | CA | Kidney share of the solid organ wait-list | Percentage of wait-listed patients (Dec 31) who are waiting for a kidney only. | Canada | percent | ratio; not additive |
| `ca_dialysis_prevalent` | CA | Patients on dialysis (prevalent) | Number of patients being treated with dialysis in the reporting year. | Canada excluding Quebec (CORR) | patients | point_in_time |
| `ca_functioning_kidney_graft` | CA | Patients living with a functioning kidney transplant | Number of patients with a functioning kidney graft in the reporting year. | Canada excluding Quebec (CORR) | patients | point_in_time |
| `ca_transplants_deceased_share_pct` | CA | Deceased-donor share of transplants | Percentage of all organ transplants that used a deceased-donor organ. | Canada (10 organ donation organizations) | percent | ratio; not additive |
| `ca_transplants_kidney_share_pct` | CA | Kidney share of transplants | Percentage of all organ transplants that were kidney-only transplants. | Canada (10 organ donation organizations) | percent | ratio; not additive |
| `ca_waitlist_active_share_pct` | CA | Active share of the wait-list | Percentage of wait-listed patients (Dec 31) with active (not on-hold) status. | Canada (10 organ donation organizations) | percent | ratio; not additive |
| `ca_waitlist_removals` | CA | Patients removed from wait-lists (without transplant) | Number of patients removed from organ wait-lists without a transplant during the year (withdrawals + deaths while waiting). | Canada / province of treatment | patients | count |
| `ca_kidney_transplants` | CA | Kidney transplants | Number of kidney-only transplants (single + en bloc, pediatric + adult; combination transplants excluded), deceased + living donor. | Canada / province of the organ donation organization | transplants | count; provincial values never added to a published national total |
| `ca_kidney_waitlist_dec31` | CA | Patients on the kidney wait-list (Dec 31 snapshot) | Number of patients waiting for a kidney-only transplant (single + en bloc) on December 31, active or on hold. | Canada / province of the organ donation organization | patients | point_in_time; never sum across years |
| `ca_waitlist_deaths` | CA | Deaths on the wait-list | Number of wait-listed patients (any organ) who died while waiting during the year. | Canada / province of the organ donation organization | patients | count |
| `ca_waitlist_removals_died_pct` | CA | Share of wait-list removals who died while waiting | Percentage of wait-list removals in the year where the patient died while waiting. | Canada (10 organ donation organizations), all organs | percent | ratio; not additive |
| `ca_deceased_donors_pmp` | CA | Deceased donors per million population *(derived)* | ca_deceased_donors / Canada July 1 population x 1,000,000 (calculated by the pipeline). | Canada | donors per million population | rate; recalculate, never average |
| `ca_living_donors_pmp` | CA | Living donors per million population *(derived)* | ca_living_donors / Canada July 1 population x 1,000,000 (calculated by the pipeline). | Canada | donors per million population | rate; recalculate, never average |
| `us_kidney_waitlist_candidates_during_year` | US | Kidney candidates on the waiting list during the year | Number of kidney transplant candidates listed at any time during the year, including multi-center listings (SRTR). | United States | candidates | period count; not a Dec 31 snapshot |
| `us_kidney_waitlist_additions` | US | New kidney waiting list additions | Number of candidates newly added to the kidney waiting list during the year. | United States | candidates | count |
| `us_kidney_transplants` | US | Kidney transplants | Number of kidney transplants performed (deceased + living donor). | United States | transplants | count; all ages = adult + pediatric |
| `us_deceased_donor_kidney_transplants` | US | Deceased-donor kidney transplants | Number of kidney transplants from deceased donors (OPTN National Data). | United States | transplants | count |
| `us_living_donor_kidney_transplants` | US | Living-donor kidney transplants | Number of kidney transplants from living donors. | United States | transplants | count |
| `us_deceased_kidney_donors` | US | Deceased donors with at least one kidney recovered | Number of deceased donors from whom at least one kidney was recovered. | United States | donors | count |
| `us_deceased_donors_all_organs` | US | Deceased organ donors (all organs) | Number of deceased donors (DBD + DCD), all organs. | United States | donors | count |
| `us_living_donors_all_organs` | US | Living organ donors (all organs) | Number of living donors, all organs. | United States | donors | count |
| `us_kidney_waitlist_removals_death` | US | Kidney candidates removed from the waiting list due to death | Number of adult kidney candidates removed from the list because they died. | United States, adult | candidates | count |
| `us_kidney_pretransplant_mortality_rate` | US | Kidney pretransplant mortality rate | Deaths per 100 patient-years on the kidney waiting list (adult candidates). | United States, adult | deaths per 100 patient-years | rate; never average |
| `us_kidney_nonuse_pct` | US | Recovered kidneys not transplanted (nonuse) | Percentage of recovered deceased-donor kidneys that were not transplanted. | United States | percent | ratio; not additive |
| `us_deceased_donors_pmp` | US | Deceased donors per million population *(derived)* | us_deceased_donors_all_organs / U.S. July 1 population x 1,000,000 (calculated by the pipeline; population published rounded to 0.1 million). | United States | donors per million population | rate; recalculate, never average |
| `us_living_donors_pmp` | US | Living donors per million population *(derived)* | us_living_donors_all_organs / U.S. July 1 population x 1,000,000 (calculated by the pipeline). | United States | donors per million population | rate; recalculate, never average |
| `ca_kidney_transplants_deceased` | CA | Kidney transplants from deceased donors | Kidney-only transplants from donors after neurologic (DNC) or circulatory (DCC) death determination. | Canada / province of treatment | transplants | count |
| `ca_kidney_transplants_living` | CA | Kidney transplants from living donors | Kidney-only transplants from living related (LR) or unrelated (LUR, incl. paired exchange) donors. | Canada / province of treatment | transplants | count |
| `ca_kidney_waitlist_active_dec31` | CA | Patients on the kidney wait-list with active status (Dec 31) | Kidney-only wait-list patients able to receive a transplant at any time, on December 31. | Canada / province of treatment | patients | point_in_time; never sum across years |
| `ca_kidney_waitlist_deaths` | CA | Deaths while waiting for a kidney | Patients waiting for a kidney-only transplant who died while active or on hold during the year. | Canada / province of treatment | patients | count |
| `ca_kidney_waitlist_withdrawals` | CA | Withdrawals from the kidney wait-list | Patients removed from the kidney-only wait-list for clinical improvement, patient choice or being too ill. | Canada / province of treatment | patients | count |
| `ca_incident_eskd_rate_pmp` | CA | Incident ESKD patients per million population | New ESKD patients starting dialysis or receiving a pre-emptive kidney transplant per million population, as published by CIHI. | Canada excluding Quebec / province of treatment | patients per million population | rate; as published, never averaged |
| `ca_kidney_transplants_pmp` | CA | Kidney transplants per million population *(derived)* | ca_kidney_transplants / Canada July 1 population x 1,000,000 (calculated by the pipeline). | Canada | transplants per million population | rate; recalculate, never average |
| `us_kidney_transplants_pmp` | US | Kidney transplants per million population *(derived)* | us_kidney_transplants (all ages) / U.S. July 1 population x 1,000,000 (calculated by the pipeline; population published rounded to 0.1 million). | United States | transplants per million population | rate; recalculate, never average |
