#!/usr/bin/env node
// Build a self-contained HTML run report from an A-B rig run dir + verdicts.json.
// Usage: node scripts/ab-rig/build-report.mjs <runDir>
// Writes <runDir>/report.html. Images are referenced by relative path (the report
// lives inside the run dir next to the PNGs). No external deps; inline CSS/JS.
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const runDir = process.argv[2];
function die(m) { console.error('build-report: ' + m); process.exit(1); }
if (!runDir) die('usage: build-report.mjs <runDir>');

let v;
try { v = JSON.parse(readFileSync(join(runDir, 'verdicts.json'), 'utf8')); }
catch (e) { die(`could not read ${join(runDir, 'verdicts.json')}: ${e.message}`); }

const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const chip = verdict => `<span class="chip ${esc(verdict.toLowerCase())}">${esc(verdict)}</span>`;

function shot(label, file) {
  if (!file) return `<div class="shot empty">${esc(label)}: no screenshot</div>`;
  return `<figure class="shot"><figcaption>Sim ${esc(label)}</figcaption>` +
         `<img loading="lazy" src="${esc(file)}" alt="Sim ${esc(label)} checkpoint" ` +
         `onclick="lightbox(this.src)"></figure>`;
}

function tile(cp) {
  // cp.verdict may be missing/null/non-string on a partially-written verdicts.json
  // (e.g. a crashed run) — fall back to UNKNOWN rather than throwing and taking
  // down the whole report.
  const verdict = String(cp.verdict || 'UNKNOWN');
  const notes = (cp.notes || []).map(n => `<li>${esc(n)}</li>`).join('');
  return `<article class="tile ${esc(verdict.toLowerCase())}">
    <header><span class="n">#${esc(cp.n)}</span>
      <span class="actor">Sim ${esc(cp.actor)}</span>
      <span class="action">${esc(cp.action)}</span>${chip(verdict)}</header>
    <p class="expect">${esc(cp.expect)}</p>
    ${cp.detail ? `<p class="detail">${esc(cp.detail)}</p>` : ''}
    <div class="shots">${shot('A', cp.shotA)}${shot('B', cp.shotB)}</div>
    ${notes ? `<ul class="notes">${notes}</ul>` : ''}
  </article>`;
}

const summaryRaw = v.summary || {};
const s = {
  pass: summaryRaw.pass ?? 0,
  fail: summaryRaw.fail ?? 0,
  eye: summaryRaw.eye ?? 0,
  total: summaryRaw.total ?? (v.checkpoints || []).length,
};
const thresholdLine = (v.threshold !== undefined && v.threshold !== null)
  ? `<span class="meta">threshold (Matcher.defaultThreshold): ${esc(v.threshold)}</span>` : '';

const html = `<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>A-B rig run — ${esc(v.flow)}</title>
<style>
*,*::before,*::after{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:#111;color:#e0e0e0;padding:24px}
header.top{border-bottom:1px solid #333;padding-bottom:16px;margin-bottom:24px}
header.top h1{font-size:1.2rem;color:#fff;margin-bottom:4px}
header.top p{font-size:.85rem;color:#888}
.summary{display:flex;gap:12px;align-items:center;margin-top:12px;flex-wrap:wrap}
.meta{font-size:.75rem;color:#666;font-family:monospace}
.chip{font-size:.7rem;font-weight:700;padding:3px 9px;border-radius:12px;text-transform:uppercase;letter-spacing:.05em}
.chip.pass{background:#2ecc71;color:#000}.chip.fail{background:#e74c3c;color:#fff}.chip.eye{background:#f39c12;color:#000}
.grid{display:flex;flex-direction:column;gap:20px;max-width:820px}
.tile{background:#1a1a1a;border:1px solid #2a2a2a;border-left:4px solid #444;border-radius:8px;overflow:hidden}
.tile.pass{border-left-color:#2ecc71}.tile.fail{border-left-color:#e74c3c}.tile.eye{border-left-color:#f39c12}
.tile header{display:flex;align-items:center;gap:12px;padding:10px 16px;background:#222;border-bottom:1px solid #2a2a2a}
.tile .n{font-family:monospace;color:#4a9eff;font-weight:700}
.tile .actor{font-size:.78rem;color:#aaa}
.tile .action{font-size:.85rem;color:#ddd;font-weight:600;flex:1}
.tile .expect{padding:10px 16px 2px;font-size:.85rem;color:#ccc}
.tile .detail{padding:0 16px 8px;font-size:.75rem;color:#888;font-family:monospace}
.shots{display:grid;grid-template-columns:1fr;gap:1px;background:#2a2a2a}
.shot{background:#0d0d0d;padding:10px}
.shot figcaption{font-size:.7rem;text-transform:uppercase;letter-spacing:.08em;color:#666;margin-bottom:6px}
.shot img{display:block;max-width:100%;border-radius:4px;cursor:zoom-in}
.shot.empty{color:#555;font-size:.78rem;padding:16px}
.notes{padding:8px 16px 12px 34px;font-size:.8rem;color:#f1c40f}
#lb{position:fixed;inset:0;background:rgba(0,0,0,.9);display:none;align-items:center;justify-content:center;cursor:zoom-out;z-index:99}
#lb img{max-width:94vw;max-height:94vh}
</style></head><body>
<header class="top">
  <h1>A-B rig run — ${esc(v.flow)}</h1>
  <p>${esc(v.description || '')}</p>
  <div class="summary">
    ${chip('PASS')} ${esc(s.pass)} &nbsp; ${chip('FAIL')} ${esc(s.fail)} &nbsp; ${chip('EYE')} ${esc(s.eye)}
    <span class="meta">${esc(s.pass)}/${esc(s.total)} asserted PASS</span>
    <span class="meta">mode: ${esc(v.mode || '?')}</span>
    <span class="meta">${esc(v.startedAt || '')}</span>
    ${thresholdLine}
  </div>
</header>
<div class="grid">
${(v.checkpoints || []).map(tile).join('\n')}
</div>
<div id="lb" onclick="this.style.display='none'"><img id="lbimg" alt="full screenshot"></div>
<script>
function lightbox(src){var lb=document.getElementById('lb');document.getElementById('lbimg').src=src;lb.style.display='flex';}
</script>
</body></html>`;

const out = join(runDir, 'report.html');
writeFileSync(out, html);
console.log('build-report: wrote ' + out);
