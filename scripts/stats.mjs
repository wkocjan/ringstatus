#!/usr/bin/env node
// Reads the app's daily pings from D1 and opens build/stats.html: installs, active installs per day and macOS versions.
// Run from the repo root: node scripts/stats.mjs (needs wrangler logged in to the Cloudflare account).
import { execFileSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";

const raw = execFileSync(
  "npx",
  ["wrangler", "d1", "execute", "ringstatus-usage", "--remote", "--json", "--command", "SELECT id, day, os FROM pings ORDER BY day"],
  { encoding: "utf8", stdio: ["ignore", "pipe", "inherit"] },
);
const pings = JSON.parse(raw)[0].results;

const dayMs = 86_400_000;
const isoDay = (ms) => new Date(ms).toISOString().slice(0, 10);
const today = isoDay(Date.now());
const daysBack = (n) => isoDay(Date.parse(today) - n * dayMs);

const firstDay = new Map();
const lastOS = new Map();
const activeByDay = new Map();
for (const { id, day, os } of pings) {
  if (!firstDay.has(id)) firstDay.set(id, day);
  lastOS.set(id, os);
  if (!activeByDay.has(day)) activeByDay.set(day, new Set());
  activeByDay.get(day).add(id);
}

const start = pings.length ? Math.min(Date.parse(pings[0].day), Date.parse(daysBack(13))) : Date.parse(daysBack(13));
const days = [];
for (let ms = start; ms <= Date.parse(today); ms += dayMs) {
  const day = isoDay(ms);
  const fresh = [...firstDay.values()].filter((d) => d === day).length;
  days.push({ day, active: activeByDay.get(day)?.size ?? 0, fresh });
}

const activeSince = (from) => new Set(pings.filter((p) => p.day >= from).map((p) => p.id));
const active30 = activeSince(daysBack(29));
const tiles = [
  ["Installs", firstDay.size],
  ["Active today", activeSince(today).size],
  ["Active, 7 days", activeSince(daysBack(6)).size],
  ["Active, 30 days", active30.size],
];
const versions = new Map();
for (const id of active30) {
  const major = `macOS ${lastOS.get(id).split(".")[0]}`;
  versions.set(major, (versions.get(major) ?? 0) + 1);
}
const versionRows = [...versions].sort((a, b) => b[1] - a[1]);

mkdirSync("build", { recursive: true });
writeFileSync("build/stats.html", page({ days, tiles, versionRows, updated: new Date().toISOString().slice(0, 16).replace("T", " ") }));
execFileSync("open", ["build/stats.html"]);
console.log(`${process.cwd()}/build/stats.html`);

function page({ days, tiles, versionRows, updated }) {
  const width = 720, height = 260, left = 32, right = 84, top = 16, bottom = 28;
  const max = Math.max(4, ...days.map((d) => Math.max(d.active, d.fresh)));
  const step = Math.ceil(max / 4);
  const yMax = step * 4;
  const x = (i) => left + (days.length === 1 ? 0 : (i / (days.length - 1)) * (width - left - right));
  const y = (v) => top + (1 - v / yMax) * (height - top - bottom);
  const line = (key) => days.map((d, i) => `${i ? "L" : "M"}${x(i).toFixed(1)},${y(d[key]).toFixed(1)}`).join("");
  const grid = [0, 1, 2, 3, 4].map((k) => {
    const v = k * step;
    return `<line x1="${left}" x2="${width - right}" y1="${y(v)}" y2="${y(v)}" class="grid"/><text x="${left - 6}" y="${y(v) + 4}" class="axis" text-anchor="end">${v}</text>`;
  }).join("");
  const labelEvery = Math.max(1, Math.ceil(days.length / 6));
  const xLabels = days.map((d, i) => (i % labelEvery === 0 || i === days.length - 1)
    ? `<text x="${x(i)}" y="${height - 8}" class="axis" text-anchor="middle">${d.day.slice(5)}</text>` : "").join("");
  const last = days[days.length - 1];
  const endLabels = [["active", "Active"], ["fresh", "New"]]
    .map(([key, name]) => ({ key, name, y: y(last[key]) }))
    .sort((a, b) => a.y - b.y);
  if (endLabels[1].y - endLabels[0].y < 14) endLabels[1].y = endLabels[0].y + 14;
  const hasData = days.some((d) => d.active > 0);
  const maxVersion = Math.max(1, ...versionRows.map(([, n]) => n));

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Ring Status · installs</title>
<style>
  :root { color-scheme: light; --surface: #ffffff; --text: #191919; --muted: #666666; --grid: #e6e6e6; --s1: #257de0; --s2: #f47230; }
  @media (prefers-color-scheme: dark) { :root { color-scheme: dark; --surface: #191919; --text: #efefef; --muted: #9c9c9c; --grid: #2e2e2e; --s1: #338ced; --s2: #e76624; } }
  body { margin: 0; background: var(--surface); color: var(--text); font: 14px/1.4 -apple-system, system-ui, sans-serif; }
  main { max-width: 760px; margin: 32px auto; padding: 0 20px; }
  h1 { font-size: 20px; margin: 0 0 4px; }
  .updated { color: var(--muted); margin: 0 0 24px; }
  .tiles { display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px; margin-bottom: 28px; }
  .tile { border: 1px solid var(--grid); border-radius: 10px; padding: 12px 14px; }
  .tile b { display: block; font-size: 28px; font-variant-numeric: tabular-nums; }
  .tile span { color: var(--muted); }
  h2 { font-size: 15px; margin: 0 0 8px; }
  .legend { display: flex; gap: 16px; color: var(--muted); margin-bottom: 4px; }
  .legend i { display: inline-block; width: 12px; height: 2px; vertical-align: middle; margin-right: 6px; }
  .chart { position: relative; }
  svg { width: 100%; height: auto; display: block; }
  .grid { stroke: var(--grid); stroke-width: 1; }
  .axis { fill: var(--muted); font-size: 11px; font-variant-numeric: tabular-nums; }
  .end { fill: var(--text); font-size: 12px; }
  .series { fill: none; stroke-width: 2; stroke-linejoin: round; stroke-linecap: round; }
  .cross { stroke: var(--muted); stroke-width: 1; visibility: hidden; }
  .dot { stroke: var(--surface); stroke-width: 2; visibility: hidden; }
  .tip { position: absolute; pointer-events: none; background: var(--surface); border: 1px solid var(--grid); border-radius: 8px; padding: 6px 10px; font-size: 12px; visibility: hidden; white-space: nowrap; box-shadow: 0 2px 8px rgb(0 0 0 / .12); }
  .tip i { display: inline-block; width: 8px; height: 8px; border-radius: 4px; margin-right: 6px; }
  .empty { border: 1px dashed var(--grid); border-radius: 10px; padding: 28px; text-align: center; }
  .empty p { margin: 4px 0; } .empty code { color: var(--muted); }
  .versions { margin: 28px 0; }
  .bar { display: grid; grid-template-columns: 90px 1fr 32px; align-items: center; gap: 10px; margin: 6px 0; }
  .bar div { height: 8px; border-radius: 4px; background: var(--s1); }
  .bar b { font-weight: 500; text-align: right; font-variant-numeric: tabular-nums; }
  details { color: var(--muted); } table { border-collapse: collapse; margin-top: 8px; color: var(--text); font-variant-numeric: tabular-nums; }
  td, th { padding: 3px 14px 3px 0; text-align: right; } th:first-child, td:first-child { text-align: left; }
  @media (max-width: 560px) { .tiles { grid-template-columns: repeat(2, 1fr); } }
</style>
</head>
<body>
<main>
<h1>Ring Status installs</h1>
<p class="updated">Updated ${updated} UTC · days in UTC</p>
<div class="tiles">${tiles.map(([name, n]) => `<div class="tile"><b>${n}</b><span>${name}</span></div>`).join("")}</div>
${hasData ? `
<h2>Installs per day</h2>
<div class="legend"><span><i style="background:var(--s1)"></i>Active</span><span><i style="background:var(--s2)"></i>New</span></div>
<div class="chart">
<svg viewBox="0 0 ${width} ${height}" role="img" aria-label="Active and new installs per day">
${grid}${xLabels}
<path d="${line("active")}" class="series" stroke="var(--s1)"/>
<path d="${line("fresh")}" class="series" stroke="var(--s2)"/>
${endLabels.map((l) => `<text x="${width - right + 8}" y="${l.y + 4}" class="end">${l.name} ${last[l.key]}</text>`).join("")}
<line class="cross" y1="${top}" y2="${height - bottom}"/>
<circle class="dot" r="4" fill="var(--s1)" data-key="active"/>
<circle class="dot" r="4" fill="var(--s2)" data-key="fresh"/>
<rect x="${left}" y="0" width="${width - left - right}" height="${height}" fill="transparent" class="hit"/>
</svg>
<div class="tip"></div>
</div>` : `
<div class="empty">
<p><b>Active installs will show up here</b></p>
<p>Each copy of 0.1.1 or later pings once a day after it loads data from Oura.</p>
<p><code>node scripts/stats.mjs</code> to check again</p>
</div>`}
${versionRows.length ? `<div class="versions"><h2>macOS, active in the last 30 days</h2>
${versionRows.map(([name, n]) => `<div class="bar"><span>${name}</span><div style="width:${(n / maxVersion) * 100}%"></div><b>${n}</b></div>`).join("")}</div>` : ""}
${hasData ? `<details><summary>Table</summary><table><tr><th>Day</th><th>Active</th><th>New</th></tr>
${[...days].reverse().map((d) => `<tr><td>${d.day}</td><td>${d.active}</td><td>${d.fresh}</td></tr>`).join("")}</table></details>` : ""}
</main>
${hasData ? `<script>
const days = ${JSON.stringify(days)};
const xs = ${JSON.stringify(days.map((_, i) => +x(i).toFixed(1)))};
const yMax = ${yMax}, plotTop = ${top}, plotHeight = ${height - top - bottom}, width = ${width};
const svg = document.querySelector("svg"), tip = document.querySelector(".tip"), cross = document.querySelector(".cross");
const dots = [...document.querySelectorAll(".dot")];
const show = (on) => [tip, cross, ...dots].forEach((el) => (el.style.visibility = on ? "visible" : "hidden"));
svg.querySelector(".hit").addEventListener("pointermove", (event) => {
  const box = svg.getBoundingClientRect();
  const vx = ((event.clientX - box.left) / box.width) * width;
  let i = 0;
  xs.forEach((value, k) => { if (Math.abs(value - vx) < Math.abs(xs[i] - vx)) i = k; });
  const d = days[i];
  cross.setAttribute("x1", xs[i]); cross.setAttribute("x2", xs[i]);
  dots.forEach((dot) => { dot.setAttribute("cx", xs[i]); dot.setAttribute("cy", plotTop + (1 - d[dot.dataset.key] / yMax) * plotHeight); });
  tip.innerHTML = "<b>" + d.day + "</b><br><i style='background:var(--s1)'></i>Active " + d.active + "<br><i style='background:var(--s2)'></i>New " + d.fresh;
  const px = (xs[i] / width) * box.width;
  tip.style.left = Math.min(px + 12, box.width - tip.offsetWidth) + "px";
  tip.style.top = "8px";
  show(true);
});
svg.querySelector(".hit").addEventListener("pointerleave", () => show(false));
</script>` : ""}
</body>
</html>
`;
}
