# Dashboard

* `template.html` – the dashboard source (HTML, CSS and vanilla JavaScript; charts are inline SVG, no build step).
* `index.html` – **generated** by `python run_pipeline.py`: template + data from the database reporting views. Served by GitHub Pages at https://rayne-zhang.github.io/kidney-transplant-wait-time-analysis/dashboard/ and can be opened locally by double-clicking.
* `dashboard_artifact.html` – generated copy without the HTML document skeleton (for embedding).
* `data/dashboard_data.json` – the exported data contract (also read by `src/kidney_pipeline/validate.py`).

Edit `template.html`, never the generated files. Pages: Overview · Provincial patterns · Donors & wait-lists · Canada–U.S. · Sources & methods. Controls: year range + province/region filters (FR-08), Reset filters (FR-12), Export CSV (FR-13).
