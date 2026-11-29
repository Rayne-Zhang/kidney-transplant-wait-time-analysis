# CIHI Excel data tables (drop folder)

Place the official CIHI `.xlsx` files here. `src/kidney_pipeline/acquire_cihi.py` will try to download
them automatically (FR-01); if your network blocks cihi.ca, download them manually from the URLs in
`config/sources.json` and save them here with their original file names. The pipeline records each
file's SHA-256 hash and retrieval date in `data/processed/source_manifest.csv` (FR-02).
