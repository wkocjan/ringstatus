#!/usr/bin/env node
// Reads the app's daily pings from D1 and opens build/stats.html: installs, active installs per day and macOS versions.
// Run from the repo root: node scripts/stats.mjs (needs wrangler logged in to the Cloudflare account).
// STATS_SAMPLE=1 draws made-up pings instead, to check the page's layout.
import { execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";

const dayMs = 86_400_000;
const isoDay = (ms) => new Date(ms).toISOString().slice(0, 10);
const today = isoDay(Date.now());
const daysBack = (n) => isoDay(Date.parse(today) - n * dayMs);

const isSample = process.env.STATS_SAMPLE === "1";
const pings = isSample ? samplePings() : queryPings();

const firstDay = new Map();
const lastOS = new Map();
const activeByDay = new Map();
for (const { id, day, os } of pings) {
  if (!firstDay.has(id)) firstDay.set(id, day);
  lastOS.set(id, os);
  if (!activeByDay.has(day)) activeByDay.set(day, new Set());
  activeByDay.get(day).add(id);
}

const start = Math.min(pings.length ? Date.parse(pings[0].day) : Infinity, Date.parse(daysBack(13)));
const days = [];
for (let ms = start; ms <= Date.parse(today); ms += dayMs) {
  const day = isoDay(ms);
  const fresh = [...firstDay.values()].filter((d) => d === day).length;
  days.push({ day, active: activeByDay.get(day)?.size ?? 0, fresh });
}

const activeSince = (from) => new Set(pings.filter((p) => p.day >= from).map((p) => p.id));
const active30 = activeSince(daysBack(29));
const totals = {
  week: activeSince(daysBack(6)).size,
  today: activeSince(today).size,
  month: active30.size,
  installs: firstDay.size,
};
const versions = new Map();
for (const id of active30) {
  const major = `macOS ${lastOS.get(id).split(".")[0]}`;
  versions.set(major, (versions.get(major) ?? 0) + 1);
}
const versionRows = [...versions].sort((a, b) => b[1] - a[1]);

mkdirSync("build", { recursive: true });
const updated = new Date().toISOString().slice(11, 16);
writeFileSync("build/stats.html", page({ days, totals, versionRows, updated, isSample }));
if (!process.env.STATS_NO_OPEN) execFileSync("open", ["build/stats.html"]);
console.log(`${process.cwd()}/build/stats.html`);

function queryPings() {
  const raw = execFileSync(
    "npx",
    ["wrangler", "d1", "execute", "ringstatus-usage", "--remote", "--json", "--command", "SELECT id, day, os FROM pings ORDER BY day"],
    { encoding: "utf8", stdio: ["ignore", "pipe", "inherit"], maxBuffer: 512 * 1024 * 1024 },
  );
  return JSON.parse(raw)[0].results;
}

function samplePings() {
  const sample = [];
  for (let back = 24; back >= 0; back--) {
    const day = daysBack(back);
    const installs = Math.round(3 + (24 - back) * 1.4);
    for (let k = 0; k < installs; k++) {
      if ((k * 7 + back) % 5 !== 0) sample.push({ id: `sample-${k}`, day, os: k % 4 ? "26.1.0" : k % 3 ? "15.7.2" : "14.6.1" });
    }
  }
  return sample;
}

function page({ days, totals, versionRows, updated, isSample }) {
  const width = 960, height = 300, left = 36, right = 12, top = 12, bottom = 30;
  const plotWidth = width - left - right, plotHeight = height - top - bottom;
  const max = Math.max(4, ...days.map((d) => Math.max(d.active, d.fresh)));
  const step = Math.ceil(max / 4);
  const yMax = step * 4;
  const slot = plotWidth / days.length;
  const x = (i) => left + slot * (i + 0.5);
  const y = (v) => top + (1 - v / yMax) * plotHeight;
  const points = days.map((d, i) => [x(i).toFixed(1), y(d.active).toFixed(1)]);
  const line = points.map(([px, py], i) => `${i ? "L" : "M"}${px},${py}`).join("");
  const area = `${line}L${points.at(-1)[0]},${y(0)}L${points[0][0]},${y(0)}Z`;
  const barWidth = Math.max(2, Math.min(14, slot * 0.4));
  const bars = days.map((d, i) => d.fresh
    ? `<rect x="${(x(i) - barWidth / 2).toFixed(1)}" y="${y(d.fresh).toFixed(1)}" width="${barWidth.toFixed(1)}" height="${(y(0) - y(d.fresh)).toFixed(1)}" rx="${Math.min(3, barWidth / 2)}" class="bar"/>`
    : "").join("");
  const grid = [0, 1, 2, 3, 4].map((k) => {
    const v = k * step;
    return `<line x1="${left}" x2="${width - right}" y1="${y(v)}" y2="${y(v)}" class="${k ? "grid" : "base"}"/><text x="${left - 10}" y="${y(v) + 4}" class="axis" text-anchor="end">${v}</text>`;
  }).join("");
  const labelEvery = Math.max(1, Math.ceil(days.length / 7));
  const shortDay = (day) => new Date(day).toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });
  const xLabels = days.map((d, i) => ((days.length - 1 - i) % labelEvery === 0)
    ? `<text x="${x(i)}" y="${height - 8}" class="axis" text-anchor="middle">${shortDay(d.day)}</text>` : "").join("");
  const hasData = days.some((d) => d.active > 0);
  const maxVersion = Math.max(1, ...versionRows.map(([, n]) => n));
  const icon = new URL("../site/icon.png", import.meta.url).href;

  const chart = `
<div class="legend" aria-hidden="true"><span><i class="key-line"></i>Active</span><span><i class="key-bar"></i>New</span></div>
<div class="chart">
<svg viewBox="0 0 ${width} ${height}" role="img" aria-label="Active and new installs per day">
<defs><linearGradient id="fade" x1="0" y1="0" x2="0" y2="1">
<stop offset="0" stop-color="var(--accent)" stop-opacity=".28"/><stop offset=".25" stop-color="var(--accent)" stop-opacity=".19"/>
<stop offset=".5" stop-color="var(--accent)" stop-opacity=".1"/><stop offset=".75" stop-color="var(--accent)" stop-opacity=".035"/>
<stop offset="1" stop-color="var(--accent)" stop-opacity="0"/></linearGradient></defs>
${grid}${xLabels}${bars}
<path d="${area}" fill="url(#fade)"/>
<path d="${line}" class="line"/>
<line class="cross" y1="${top}" y2="${y(0)}"/>
<circle class="dot" r="5"/>
<rect x="${left}" y="0" width="${plotWidth}" height="${height}" fill="transparent" class="hit"/>
</svg>
<div class="tip" role="status"></div>
</div>`;

  const empty = `
<div class="empty">
<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 3v18h18"/><path d="m7 15 4-4 3 3 5-6"/></svg>
<h2>Active installs will show up here</h2>
<p>Each copy of 0.1.1 or later checks in once a day, after it loads data from Oura.</p>
<a class="button" href="https://ringstatus.app/download">Download Ring Status</a>
<p class="hint">Then run <code>node scripts/stats.mjs</code> again.</p>
</div>`;

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Ring Status installs</title>
<link rel="icon" href="${icon}">
<style>
  :root {
    color-scheme: dark;
    --bg: #0b0b0d; --text: #f5f5f7; --text-secondary: #a1a1a8; --text-tertiary: #86868d;
    --hairline: rgba(255, 255, 255, 0.1); --grid: rgba(255, 255, 255, 0.06); --accent: #ff9646;
    --new: rgba(245, 245, 247, 0.4);
  }
  * { box-sizing: border-box; }
  html { -webkit-text-size-adjust: 100%; }
  body { margin: 0; background: var(--bg); color: var(--text); font: 15px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif; -webkit-font-smoothing: antialiased; }
  ::selection { background: rgba(255, 150, 70, 0.32); color: #fff; }
  :focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; border-radius: 6px; }
  main { max-width: 1040px; margin: 0 auto; padding: 40px 24px 64px; }
  header { display: flex; align-items: center; gap: 14px; margin-bottom: 28px; }
  header img { width: 40px; height: 40px; }
  header h1 { margin: 0; font: 600 20px/1.2 -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif; letter-spacing: -0.01em; }
  header p { margin: 2px 0 0; color: var(--text-tertiary); font-size: 13px; }
  .sample { margin-left: auto; white-space: nowrap; padding: 4px 10px; border-radius: 999px; border: 1px solid rgba(255, 150, 70, 0.4); color: var(--accent); font-size: 12px; }
  .card { border: 1px solid var(--hairline); border-radius: 16px; background: rgba(255, 255, 255, 0.03); padding: 28px 28px 20px; }
  .main-card { background: radial-gradient(70% 90% at 0% 0%, rgba(255, 150, 70, 0.1), transparent 70%), rgba(255, 255, 255, 0.03); }
  .figures { display: flex; align-items: flex-end; flex-wrap: wrap; gap: 20px 48px; margin-bottom: 28px; }
  .lead b { display: block; font: 700 56px/1 -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif; letter-spacing: -0.03em; font-variant-numeric: tabular-nums; }
  .lead span { display: block; margin-top: 8px; color: var(--text-secondary); }
  .others { display: flex; gap: 32px; margin: 0; padding-bottom: 2px; }
  .others div { display: flex; flex-direction: column-reverse; }
  .others dt { color: var(--text-tertiary); font-size: 13px; }
  .others dd { margin: 0; font-size: 22px; font-weight: 600; font-variant-numeric: tabular-nums; }
  .legend { display: flex; gap: 20px; color: var(--text-secondary); font-size: 13px; margin-bottom: 8px; }
  .legend i { display: inline-block; vertical-align: middle; margin-right: 8px; }
  .key-line { width: 14px; height: 2px; border-radius: 1px; background: var(--accent); }
  .key-bar { width: 6px; height: 10px; border-radius: 2px; background: var(--new); }
  .chart { position: relative; }
  .chart svg { display: block; width: 100%; height: auto; overflow: visible; }
  .grid { stroke: var(--grid); }
  .base { stroke: var(--hairline); }
  .axis { fill: var(--text-tertiary); font-size: 12px; font-variant-numeric: tabular-nums; }
  .line { fill: none; stroke: var(--accent); stroke-width: 2; stroke-linejoin: round; stroke-linecap: round; }
  .bar { fill: var(--new); }
  .cross { stroke: rgba(255, 255, 255, 0.25); visibility: hidden; }
  .dot { fill: var(--accent); stroke: var(--bg); stroke-width: 2; visibility: hidden; }
  .tip { position: absolute; top: 0; pointer-events: none; padding: 8px 12px; border-radius: 10px; background: #1c1c20; border: 1px solid var(--hairline); box-shadow: 0 8px 24px rgba(0, 0, 0, 0.45); font-size: 13px; white-space: nowrap; visibility: hidden; }
  .tip b { display: block; margin-bottom: 4px; font-weight: 600; }
  .tip span { display: flex; align-items: center; gap: 8px; color: var(--text-secondary); font-variant-numeric: tabular-nums; }
  .tip span strong { color: var(--text); font-weight: 600; margin-left: auto; padding-left: 16px; }
  .empty { display: flex; flex-direction: column; align-items: center; text-align: center; padding: 56px 24px 52px; border-top: 1px solid var(--hairline); }
  .empty svg { width: 28px; height: 28px; fill: none; stroke: var(--accent); stroke-width: 1.75; stroke-linecap: round; stroke-linejoin: round; margin-bottom: 16px; }
  .empty h2 { margin: 0; font: 600 19px/1.3 -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif; }
  .empty p { margin: 6px 0 0; max-width: 46ch; color: var(--text-secondary); }
  .button { margin-top: 22px; padding: 10px 18px; border-radius: 999px; background: var(--accent); color: #1a0d03; font-weight: 600; text-decoration: none; transition: filter 150ms ease; }
  .button:hover { filter: brightness(1.08); }
  .empty .hint { margin-top: 16px; font-size: 13px; color: var(--text-tertiary); }
  code { font: 12.5px ui-monospace, "SF Mono", Menlo, monospace; color: var(--text-secondary); background: rgba(255, 255, 255, 0.06); padding: 2px 6px; border-radius: 5px; }
  .below { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-top: 16px; }
  .below h2 { margin: 0 0 16px; font-size: 15px; font-weight: 600; }
  .version { display: grid; grid-template-columns: 76px 1fr 28px; align-items: center; gap: 12px; margin: 10px 0; color: var(--text-secondary); }
  .version div { height: 6px; border-radius: 3px; background: rgba(255, 255, 255, 0.06); }
  .version div i { display: block; height: 100%; border-radius: 3px; background: var(--text-secondary); }
  .version b { text-align: right; color: var(--text); font-weight: 600; font-variant-numeric: tabular-nums; }
  .days { max-height: 240px; overflow: auto; scrollbar-color: rgba(255, 255, 255, 0.15) transparent; }
  table { width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; }
  th { position: sticky; top: 0; background: #131316; color: var(--text-tertiary); font-weight: 500; font-size: 13px; }
  th, td { padding: 6px 0; text-align: right; border-bottom: 1px solid var(--grid); }
  th:first-child, td:first-child { text-align: left; color: var(--text-secondary); }
  @media (max-width: 720px) {
    main { padding-top: 24px; }
    .card { padding: 20px 16px 14px; }
    .lead b { font-size: 44px; }
    .below { grid-template-columns: 1fr; }
  }
</style>
</head>
<body>
<main>
<header>
<img src="${icon}" alt="">
<div><h1>Ring Status installs</h1><p>Updated ${updated} UTC · days in UTC</p></div>
${isSample ? `<span class="sample">Sample data</span>` : ""}
</header>
<section class="card main-card">
<div class="figures">
<div class="lead"><b>${totals.week}</b><span>Active in the last 7 days</span></div>
<dl class="others">
<div><dt>Today</dt><dd>${totals.today}</dd></div>
<div><dt>30 days</dt><dd>${totals.month}</dd></div>
<div><dt>All installs</dt><dd>${totals.installs}</dd></div>
</dl>
</div>
${hasData ? chart : empty}
</section>
${hasData ? `
<div class="below">
<section class="card"><h2>macOS, last 30 days</h2>
${versionRows.map(([name, n]) => `<div class="version"><span>${name}</span><div><i style="width:${(n / maxVersion) * 100}%"></i></div><b>${n}</b></div>`).join("")}
</section>
<section class="card"><h2>By day</h2><div class="days"><table><tr><th>Day</th><th>Active</th><th>New</th></tr>
${[...days].reverse().map((d) => `<tr><td>${shortDay(d.day)}</td><td>${d.active}</td><td>${d.fresh}</td></tr>`).join("")}</table></div>
</section>
</div>` : ""}
</main>
${hasData ? `<script>
const days = ${JSON.stringify(days.map((d) => ({ ...d, label: shortDay(d.day) })))};
const xs = ${JSON.stringify(days.map((_, i) => +x(i).toFixed(1)))};
const yMax = ${yMax}, plotTop = ${top}, plotHeight = ${plotHeight}, width = ${width};
const svg = document.querySelector(".chart svg"), tip = document.querySelector(".tip");
const cross = svg.querySelector(".cross"), dot = svg.querySelector(".dot"), hit = svg.querySelector(".hit");
const show = (on) => [tip, cross, dot].forEach((el) => (el.style.visibility = on ? "visible" : "hidden"));
hit.addEventListener("pointermove", (event) => {
  const box = svg.getBoundingClientRect();
  const vx = ((event.clientX - box.left) / box.width) * width;
  let i = 0;
  xs.forEach((value, k) => { if (Math.abs(value - vx) < Math.abs(xs[i] - vx)) i = k; });
  const d = days[i];
  cross.setAttribute("x1", xs[i]); cross.setAttribute("x2", xs[i]);
  dot.setAttribute("cx", xs[i]); dot.setAttribute("cy", plotTop + (1 - d.active / yMax) * plotHeight);
  tip.innerHTML = "<b>" + d.label + "</b><span><i class='key-line'></i>Active<strong>" + d.active + "</strong></span><span><i class='key-bar'></i>New<strong>" + d.fresh + "</strong></span>";
  const px = (xs[i] / width) * box.width;
  tip.style.left = (px + 16 + tip.offsetWidth > box.width ? px - 16 - tip.offsetWidth : px + 16) + "px";
  show(true);
});
hit.addEventListener("pointerleave", () => show(false));
</script>` : ""}
</body>
</html>
`;
}
