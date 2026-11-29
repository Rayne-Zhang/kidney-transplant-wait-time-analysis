// doc_screenshots.js - captures the three User Guide figures (D.4.5) from the built dashboard.
//   node tests/doc_screenshots.js            (needs: npm install playwright; npx playwright install chromium)
// Writes docs/test_evidence/ug_overview_filtered.png, ug_sources_search.png and ug_dq_log.png.
const path = require("path");
const { chromium } = require("playwright");

(async () => {
  const root = path.resolve(__dirname, "..");
  const page_url = "file://" + path.join(root, "dashboard", "index.html");
  const out = path.join(root, "docs", "test_evidence");
  const browser = await chromium.launch();
  const p = await browser.newPage({ viewport: { width: 1200, height: 820 }, deviceScaleFactor: 1.5, colorScheme: "light" });

  // Figure 1: Overview with the province filter set to Ontario
  await p.goto(page_url + "#overview");
  await p.waitForSelector("#f-geo");
  await p.selectOption("#f-geo", "CA-ON");
  await p.waitForTimeout(400);
  await p.screenshot({ path: path.join(out, "ug_overview_filtered.png") });

  // Figures 2 and 3 use a shorter viewport and scroll the panel just below the sticky filter bar
  await p.setViewportSize({ width: 1200, height: 760 });
  const scrollToPanel = (title) => p.evaluate((t) => {
    const h = [...document.querySelectorAll("h3")].find((x) => x.textContent.startsWith(t));
    window.scrollTo(0, h.getBoundingClientRect().top + window.scrollY - 130);
  }, title);

  await p.click("#btn-reset");
  await p.goto(page_url + "#sources");
  await p.waitForSelector("#q-ind");
  await p.fill("#q-ind", "wait-list");
  await scrollToPanel("Indicator definitions");
  await p.waitForTimeout(200);
  await p.screenshot({ path: path.join(out, "ug_sources_search.png") });

  await p.fill("#q-ind", "");
  await scrollToPanel("Data-quality log");
  await p.waitForTimeout(200);
  await p.screenshot({ path: path.join(out, "ug_dq_log.png") });

  await browser.close();
  console.log("User Guide screenshots written to", out);
})();
