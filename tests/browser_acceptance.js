// tests/browser_acceptance.js - browser acceptance tests for the web dashboard (AC-06, AC-10, AC-11, AC-12).
// Requires Node.js + Playwright (npm i playwright; npx playwright install chromium).
// Usage: node tests/browser_acceptance.js $PWD/dashboard/index.html
const { chromium } = require('playwright');
(async () => {
  const b = await chromium.launch(); const url = 'file://' + process.argv[2];
  const ctx = await b.newContext({ acceptDownloads: true }); const p = await ctx.newPage();
  // AC-12: render time per page (DOMContentLoaded -> page rendered), fonts blocked offline
  for (const pg of ['overview','provinces','donors','compare','sources']) {
    const t0 = Date.now(); await p.goto(url + '#' + pg, {waitUntil:'load'}); await p.waitForSelector('#page-'+pg+':not([hidden]) .panel, #page-'+pg+':not([hidden]) .kpis');
    console.log('AC-12', pg, (Date.now()-t0)+' ms');
  }
  // AC-06: filter year range 2018-2020 -> donors chart points & KPI update
  await p.goto(url + '#overview'); await p.selectOption('#f-from','2018'); await p.selectOption('#f-to','2020');
  console.log('AC-06 first tile, kidney transplants (2018-2020):', (await p.textContent('.kpi .k-value')).trim(), '| meta:', (await p.textContent('.kpi .k-meta')).trim());
  // AC-11 export
  const [dl] = await Promise.all([p.waitForEvent('download'), p.click('#btn-export')]);
  const path = require('os').tmpdir() + '/' + dl.suggestedFilename(); await dl.saveAs(path);
  console.log('AC-11 file:', dl.suggestedFilename(), path);
  // AC-10 reset
  await p.click('#btn-reset');
  console.log('AC-10 after reset:', await p.inputValue('#f-from'), await p.inputValue('#f-to'), await p.inputValue('#f-geo'), '|', (await p.textContent('.kpi .k-value')).trim());
  // province selection
  await p.selectOption('#f-geo','CA-NS'); console.log('AC-06 Nova Scotia first tile:', (await p.textContent('.kpi .k-value')).trim());
  await b.close();
})();
