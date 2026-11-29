# Data sources (FR-01, FR-02, NFR-07, NFR-10)

All sources are public and aggregate. No patient-level data are collected (NFR-05). The machine-readable
registry is [`config/sources.json`](../config/sources.json); every pipeline run also writes
`data/processed/source_manifest.csv` with each file's path, SHA-256 hash, size and status.

Retrieval date for all values currently in `data/raw/`: **2026-11-28**. All 13 registered sources are loaded except the optional OPTN CSV exports.

## 1. Canada – Canadian Institute for Health Information (CIHI)

| dataset_id | Title | URL | Period | Raw file(s) | How acquired |
|---|---|---|---|---|---|
| `cihi_annual_2014_2023` | Annual statistics on organ replacement in Canada, 2014 to 2023 | https://www.cihi.ca/en/annual-statistics-on-organ-replacement-in-canada-2014-to-2023 | 2014–2023 | `data/raw/cihi_html_extracts/cihi_annual_stats_2014_2023_*.csv`, `cihi_key_figures_text.csv` | The two HTML tables on the page are kept in their published (wide) layout; the pipeline melts them. Page key figures (2023 wait-list, dialysis, functioning grafts) are kept with the sentence they came from. |
| `cihi_summary_2025` | Summary statistics on organ transplants, wait-lists and donors (2025) | https://www.cihi.ca/en/summary-statistics-on-organ-transplants-wait-lists-and-donors | 2025; wait-list at Dec 31, 2025 | `cihi_key_figures_text.csv` | Key figures transcribed from page text with the quoted sentence. |
| `cihi_xlsx_summary_2025` | Summary Statistics on Organ Transplants, Wait-Lists, and Donors, 2025 – Data Tables | https://www.cihi.ca/sites/default/files/document/summary-stats-organ-transplants-wait-lists-donors-data-tables-2025-en.xlsx | 2025 (Table 4: 2021–2025) | `data/raw/cihi/` + `sheet_extracts/` | **Loaded** – Tables 1A, 2A, 2C, 4 |
| `cihi_xlsx_summary_2024` | Summary statistics … 2024 – Data Tables | https://www.cihi.ca/sites/default/files/document/corr-transplant-wait-list-donor-stats-2024-data-tables-en.xlsx | 2024 (Table 4: 2020–2024) | as above | **Loaded** – Tables 1A, 2A, 2C, 4 |
| `cihi_xlsx_historical_1981_2024` | CanODT Historical ODT Volumes, 1981 to 2024 – Data Tables | https://www.cihi.ca/sites/default/files/document/historical-odt-volumes-1981-2024-data-tables-en.xlsx | 1981–2024 (loaded from 2010) | as above | **Loaded** – Tables 1, 2 |
| `cihi_xlsx_dialysis_2015_2024` | Treatment of End-Stage Organ Failure in Canada, CORR 2015 to 2024: Dialysis and Pre-emptive Kidney Transplant – Data Tables | https://www.cihi.ca/sites/default/files/document/dialysis-and-preemptive-kidney-transplant-2015-2024-data-tables-en.xlsx | 2015–2024 | as above | **Loaded** – Table 3 |
| `cihi_xlsx_summary_volumes_2024` | Deceased Donation, Living Donation and Transplantation in Canada: Summary Volumes – Data Tables | https://www.cihi.ca/sites/default/files/document/deceased-and-living-donation-transplantation-canada-2024-data-tables-en.xlsx | 2024 | hash in `xlsx_manifest.csv` | Downloaded and verified; **not parsed** (duplicates the 2024 summary tables) |

**How the CIHI workbooks were acquired (FR-01, FR-02).** On 2026-11-28 all five workbooks were retrieved over
HTTPS from cihi.ca (HTTP 200, `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`). Their size
and SHA-256 are recorded in `data/raw/cihi/xlsx_manifest.csv`. The 11 sheets the project uses were copied cell
for cell into `data/raw/cihi/sheet_extracts/*.tsv`; each extract's SHA-256 was computed at extraction and
re-verified after storage (`extract_manifest.csv`). `acquire_cihi.py` downloads the workbooks with Requests
whenever cihi.ca is reachable (for example in the GitHub Actions run) and then reads the sheets directly
from the `.xlsx`; it also compares every workbook cell with the stored extract and logs any difference
as a critical reconciliation issue. Where the workbook cannot be downloaded, the verified extracts are
used, and the manifest records status `sheet_extracts` with the original workbook's hash.

**Table-level checks performed while parsing.** Kidney DNC + DCC + LR + LUR = published Total for every
province; provinces add up to the Canada row for kidney transplants and the kidney wait-list (2024 and 2025);
“n/a” and “—” cells are treated as not applicable/missing, never 0.

Other CIHI pages consulted for definitions:
* Median time from dialysis start to kidney transplantation – https://www.cihi.ca/en/indicators/median-time-from-dialysis-start-to-kidney-transplantation
  (definition used for comparison rule CMP-06; values are published only in an interactive chart and the CanODT secure reporting tool, so none are loaded).
* Patients on the organ transplant wait-list per million population – https://www.cihi.ca/en/indicators/patients-on-the-organ-transplant-wait-list-per-million-population
* CIHI data-tables index – https://www.cihi.ca/en/topics/organ-donation-transplantation-and-dialysis/data-tables

**Coverage notes.** Kidney transplants and wait-lists are by province of treatment (BC, AB, SK, MB, ON, QC, NS – the provinces with transplant programmes). Deceased donors in Table 4 are by province/region of procurement; the 2024 release reports one “Atlantic” region, the 2025 release Nova Scotia plus “Other Atlantic”. CIHI revises earlier years in each release; the pipeline logs every difference (`cross_release_revision`) and uses one reporting source per year (priority in `quality.SOURCE_PRIORITY`). Incident ESKD, dialysis and functioning-graft counts exclude Quebec (CORR coverage).
The donor/transplant table is supplemented with Transplant Québec data. The 2025 summary covers 10 organ
donation organizations. **Terms:** CIHI open data, attribution required.

## 2. United States – OPTN / SRTR (HRSA)

| dataset_id | Title | URL | Period | Raw file | How acquired |
|---|---|---|---|---|---|
| `srtr_adr_2024` | OPTN/SRTR 2024 Annual Data Report: Kidney and Overview chapters | https://srtr.hrsa.gov/adr/2024/Kidney/ and https://srtr.hrsa.gov/adr/2024/Overview/ | selected years 2013–2024 | `data/raw/optn_srtr/srtr_adr_2024_kidney_overview_extract.json` | Values stated in the report text, staged as JSON records (indicator, population group, year, value, unit, chapter, evidence sentence). |
| `optn_national_data_csv` | OPTN National Data – Kidney | https://www.hrsa.gov/optn/data | annual | `data/raw/optn_srtr/optn_*.csv` | Manual CSV export from the portal (no stable direct URL). **Optional, not yet loaded.** |

**FR-01 access-method decision (Design D.4.2 §7.1).** FR-01 names “JSON/APIs” for OPTN/SRTR. During
implementation the team confirmed that OPTN/SRTR do not offer an open, unauthenticated JSON API for
national aggregate counts. Decision: stage the published report values in a JSON file (semi-structured,
one record per value with its evidence string) and parse optional OPTN CSV exports. This is recorded as
change request CR-01 in the acceptance test log.

## 3. Population denominators

| dataset_id | Source | URL | Value used |
|---|---|---|---|
| `statcan_demog_2023` | Statistics Canada, Annual Demographic Estimates 2023 (91-215-X) | https://www150.statcan.gc.ca/n1/pub/91-215-x/91-215-x2023002-eng.htm | Canada, July 1 2023: 40,097,761 |
| `statcan_demog_2024` | Statistics Canada, Annual Demographic Estimates 2024 (91-215-X) | https://www150.statcan.gc.ca/n1/pub/91-215-x/91-215-x2024001-eng.htm | Canada, July 1 2024: 41,288,599 |
| `census_v2024` | U.S. Census Bureau, Vintage 2024 estimates | https://www.census.gov/library/stories/2024/12/population-estimates.html | U.S., July 1 2024: 340.1 million (published rounded); July 1 2023: 336.8 million |

A second Canadian value for July 1, 2023 (40,083,484, derived from the 2024 release’s growth figure)
conflicts with the published 2023-release value. The quality gate quarantines it
(`data/quarantine/quarantine_latest.csv`) and the published value is used.

## 4. Provincial policy pages (unstructured – FR-01, FR-14)

| Province | Page | URL |
|---|---|---|
| Nova Scotia | Changes to organ and tissue donation | https://novascotia.ca/organ-and-tissue-donation-changes/ |
| Nova Scotia | Organ and Tissue Donation Law Now in Effect (news release, 2021-01-18) | https://news.novascotia.ca/en/2021/01/18/organ-and-tissue-donation-law-now-effect |
| Ontario | Organ and tissue donor registration | https://ontario.ca/page/organ-and-tissue-donor-registration |
| British Columbia | Register your Decision – BC Transplant | https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/register-your-decision |
| British Columbia | About the Organ Donor Registry – BC Transplant | https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/about-the-organ-donor-registry |

`scrape_policy.py` fetches these pages with Requests (descriptive User-Agent, robots.txt check, 2-second
delay), parses them with BeautifulSoup and saves candidate excerpts to
`data/raw/policy/scraped_candidates_<date>.json`. A team member reviews them into
`provincial_policy_reviewed_snapshot.json` (review date 2026-11-28); only reviewed items are loaded.
Quotes are kept short and always linked.

## 5. What was **not** used, and why

* CIHI interactive indicator charts (dialysis-to-transplant median, wait-list per million) – values are not
  in a downloadable public file.
* CanODT Secure Reporting Tool – restricted access.
* Patient-level registry files (SRTR SAF, CORR microdata) – identifiable / restricted; out of scope (NFR-05).
