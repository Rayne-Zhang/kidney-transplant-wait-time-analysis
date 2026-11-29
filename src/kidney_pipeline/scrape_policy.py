"""
scrape_policy.py - web scraping of provincial organ-donation policy pages
(Requests + BeautifulSoup).

Requirements addressed
    FR-01  "... and unstructured provincial policy text via web scraping."
    FR-14  (Could) Include additional policy context from provincial organ donation
           websites where reliable information is available.
    FR-02 / D.4.1 s.6  Web-sourced policy information is linked to its source URL and
           review date.
    NFR-10 Compliance: robots.txt is respected, a descriptive User-Agent is sent, requests
           are rate-limited, and only short attributed excerpts are kept.
    D.4.2 s.4  "Policy documents are reviewed and coded separately from numerical
           observations" - the scraper produces *candidate* excerpts; a team member reviews
           them into data/raw/policy/provincial_policy_reviewed_snapshot.json, and only the
           reviewed file is loaded into the policy_context table.

Run on its own:
    python -m kidney_pipeline.scrape_policy           (from the src/ folder)
"""

from __future__ import annotations

import json
import logging
import re
import time
from datetime import date
from urllib import robotparser
from urllib.parse import urlparse

import requests
from bs4 import BeautifulSoup

from . import config, provenance

log = logging.getLogger(__name__)

REVIEWED_SNAPSHOT = config.RAW_POLICY_DIR / "provincial_policy_reviewed_snapshot.json"

# Pages to scrape: province code -> list of official URLs (from config/sources.json).
TARGETS = {
    "NS": ["https://novascotia.ca/organ-and-tissue-donation-changes/",
           "https://news.novascotia.ca/en/2021/01/18/organ-and-tissue-donation-law-now-effect"],
    "ON": ["https://ontario.ca/page/organ-and-tissue-donor-registration"],
    "BC": ["https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/register-your-decision",
           "https://www.transplant.bc.ca/organ-donation/register-as-an-organ-donor/about-the-organ-donor-registry"],
}

# Keyword coder: suggests a topic for each excerpt so reviewers can work faster.
TOPIC_PATTERNS = {
    "Consent model": r"deemed|presum|opt[- ]?out|consent",
    "Registration channel": r"regist|health card|online|serviceontario|service bc|form",
    "Age requirement": r"\b(16|18|19)\b.*(years|older|over)|age",
}

MAX_EXCERPT_WORDS = 40   # keep excerpts short and attributed (NFR-10)
REQUEST_DELAY_S = 2.0    # politeness delay between requests


def allowed_by_robots(url: str) -> bool:
    """Check robots.txt for the URL's host; if robots.txt cannot be read, be conservative."""
    parts = urlparse(url)
    rp = robotparser.RobotFileParser()
    rp.set_url(f"{parts.scheme}://{parts.netloc}/robots.txt")
    try:
        rp.read()
    except Exception:
        return False
    return rp.can_fetch(config.HTTP_HEADERS["User-Agent"], url)


def extract_excerpts(html: str) -> tuple[str, list[dict]]:
    """
    Parse a page with BeautifulSoup: drop navigation/script noise, keep paragraphs and
    list items, and return (page title, candidate excerpts with suggested topics).
    """
    soup = BeautifulSoup(html, "html.parser")
    for tag in soup(["script", "style", "nav", "header", "footer", "noscript"]):
        tag.decompose()
    title = soup.title.get_text(strip=True) if soup.title else ""
    excerpts = []
    for node in soup.find_all(["p", "li", "h2", "h3"]):
        text = re.sub(r"\s+", " ", node.get_text(" ", strip=True))
        if len(text) < 30:
            continue
        for topic, pattern in TOPIC_PATTERNS.items():
            if re.search(pattern, text, re.IGNORECASE):
                words = text.split()
                excerpts.append({
                    "suggested_topic": topic,
                    "excerpt": " ".join(words[:MAX_EXCERPT_WORDS]) + (" ..." if len(words) > MAX_EXCERPT_WORDS else ""),
                })
                break
    return title, excerpts


def scrape(offline: bool = False) -> dict:
    """
    Scrape every target page. Returns the candidate document and writes it to
    data/raw/policy/scraped_candidates_<date>.json for review. Failures are logged per
    page so one blocked site never stops the batch.
    """
    today = date.today().isoformat()
    result = {"scrape_date": today, "pages": []}
    if offline:
        log.info("Policy scraping skipped (--offline); reviewed snapshot will be used.")
        return result
    session = requests.Session()
    session.headers.update(config.HTTP_HEADERS)
    for prov, urls in TARGETS.items():
        for url in urls:
            page = {"province_code": prov, "url": url, "status": None}
            try:
                if not allowed_by_robots(url):
                    page["status"] = "skipped: robots.txt disallows or unreachable"
                else:
                    resp = session.get(url, timeout=config.HTTP_TIMEOUT)
                    page["http_status"] = resp.status_code
                    resp.raise_for_status()
                    page["title"], page["excerpts"] = extract_excerpts(resp.text)
                    page["status"] = "ok"
            except Exception as exc:
                page["status"] = f"error: {exc.__class__.__name__}"
            log.info("Scrape %s %s -> %s", prov, url, page["status"])
            result["pages"].append(page)
            time.sleep(REQUEST_DELAY_S)
    out = config.RAW_POLICY_DIR / f"scraped_candidates_{today}.json"
    out.write_text(json.dumps(result, indent=2, ensure_ascii=False), encoding="utf-8")
    return result


def load_reviewed() -> list[dict]:
    """
    Return the reviewed policy items that are approved for loading (FR-14).
    Each item already carries source_url, source_title and review_date.
    """
    payload = json.loads(REVIEWED_SNAPSHOT.read_text(encoding="utf-8"))
    provenance.register_file("provincial_policy_pages", REVIEWED_SNAPSHOT, "cached",
                             retrieval_date=payload["review_date"])
    items = []
    for it in payload["items"]:
        it = dict(it)
        it["review_date"] = payload["review_date"]
        items.append(it)
    return items


def acquire(offline: bool = False) -> list[dict]:
    """Entry point used by run_pipeline.py: scrape candidates, then load reviewed items."""
    scraped = scrape(offline=offline)
    ok = sum(1 for p in scraped["pages"] if p.get("status") == "ok")
    if scraped["pages"]:
        log.info("Policy pages scraped successfully: %d/%d (candidates saved for review)",
                 ok, len(scraped["pages"]))
    return load_reviewed()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    res = scrape()
    print(json.dumps(res, indent=2)[:3000])
