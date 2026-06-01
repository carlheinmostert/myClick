// Builds docs/data-model-diagrams.html from docs/data-model-diagrams.md.
// Each ```mermaid block -> inline SVG in an interactive viewport (drag-pan,
// wheel-zoom, Fit, Full screen). A navigable table of contents links to each
// section, with a floating "Contents" button to jump back. Single
// self-contained, offline HTML: inline SVG + inline JS, no CDN.
//   Usage: node scripts/build-diagrams.mjs
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const SRC = 'docs/data-model-diagrams.md';
const OUT = 'docs/data-model-diagrams.html';

const dir = mkdtempSync(join(tmpdir(), 'mmd-'));
const PUP = join(dir, 'puppeteer.json');

let lines;
try {
  lines = readFileSync(SRC, 'utf8').split('\n');
} catch (err) {
  console.error(`Cannot read source file "${SRC}": ${err.message}`);
  console.error('Run this script from the repo root: node scripts/build-diagrams.mjs');
  process.exit(1);
}
const blocks = [];
let lastHeading = 'Diagram';
let lastPara = '';
let i = 0;
while (i < lines.length) {
  const ln = lines[i];
  const hm = ln.match(/^#{1,6}\s+(.*)$/);
  if (hm) { lastHeading = hm[1].trim(); i++; continue; }
  if (ln.trim().startsWith('```mermaid')) {
    i++;
    const buf = [];
    while (i < lines.length && !lines[i].trim().startsWith('```')) { buf.push(lines[i]); i++; }
    i++; // closing fence
    blocks.push({ title: lastHeading, caption: lastPara, code: buf.join('\n') });
    lastPara = '';
    continue;
  }
  const t = ln.trim();
  if (t && t !== '---' && !t.startsWith('```')) lastPara = t;
  i++;
}

function render(code, idx, title) {
  const inF = join(dir, `d${idx}.mmd`);
  const outF = join(dir, `d${idx}.svg`);
  writeFileSync(inF, code);
  console.log(`Rendering diagram ${idx}: ${title}`);
  try {
    execFileSync(
      'npx',
      ['-y', '@mermaid-js/mermaid-cli@11', '-i', inF, '-o', outF, '-p', PUP, '-b', 'transparent'],
      { stdio: 'inherit', env: { ...process.env, PUPPETEER_SKIP_DOWNLOAD: 'true', npm_config_prefer_offline: 'true' } },
    );
  } catch (err) {
    console.error(`\nFailed to render diagram ${idx} "${title}": ${err.message}`);
    process.exit(1);
  }
  return readFileSync(outF, 'utf8').replace(/<\?xml[\s\S]*?\?>/, '').replace(/<!DOCTYPE[\s\S]*?>/i, '');
}

const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const inlineMd = (t) => esc(t).replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>').replace(/`(.+?)`/g, '<code>$1</code>');

const usedIds = new Set();
function slug(t) {
  let s = t.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
  if (!s) s = 'section';
  let candidate = s, n = 2;
  while (usedIds.has(candidate)) { candidate = s + '-' + n; n++; }
  usedIds.add(candidate);
  return candidate;
}

let bodyHtml = '';
let tocItems = '';
blocks.forEach((b, idx) => {
  const svg = render(b.code, idx + 1, b.title);
  const id = slug(b.title);
  tocItems += '<li><a href="#' + id + '">' + inlineMd(b.title) + '</a></li>';
  bodyHtml += '<section><h2 id="' + id + '">' + inlineMd(b.title) + '</h2>';
  if (b.caption) bodyHtml += '<p>' + inlineMd(b.caption) + '</p>';
  bodyHtml += '<figure class="diagram">'
    + '<div class="toolbar">'
    + '<button data-act="reset" title="Fit to view">Fit</button>'
    + '<button data-act="out" title="Zoom out">&minus;</button>'
    + '<button data-act="in" title="Zoom in">+</button>'
    + '<button data-act="full" title="Toggle full screen">Full screen</button>'
    + '</div>'
    + '<div class="viewport"><div class="pan">' + svg + '</div></div>'
    + '</figure></section>\n';
});

const tocHtml = '<nav id="toc" class="toc"><div class="toc-h">Contents</div><ol>' + tocItems + '</ol></nav>';

// Inline interaction script (no template literals/backticks inside, to stay embeddable).
const CLIENT_JS =
'(function(){' +
'function natSize(svg){' +
'  if(svg.viewBox&&svg.viewBox.baseVal&&svg.viewBox.baseVal.width)' +
'    return {w:svg.viewBox.baseVal.width,h:svg.viewBox.baseVal.height};' +
'  var r=svg.getBoundingClientRect();return {w:r.width,h:r.height};' +
'}' +
'document.querySelectorAll(".diagram").forEach(function(fig){' +
'  var vp=fig.querySelector(".viewport"),pan=fig.querySelector(".pan"),svg=pan.querySelector("svg");' +
'  var scale=1,tx=0,ty=0,dragging=false,sx=0,sy=0;' +
'  function apply(){pan.style.transform="translate("+tx+"px,"+ty+"px) scale("+scale+")";} ' +
'  function fit(){if(!svg)return;var n=natSize(svg);' +
'    svg.style.width=n.w+"px";svg.style.height=n.h+"px";svg.style.maxWidth="none";' +
'    var vw=vp.clientWidth,vh=vp.clientHeight,pad=24;' +
'    scale=Math.min((vw-pad)/n.w,(vh-pad)/n.h,2);if(!isFinite(scale)||scale<=0)scale=1;' +
'    tx=(vw-n.w*scale)/2;ty=(vh-n.h*scale)/2;apply();}' +
'  function zoomAt(f,cx,cy){var r=vp.getBoundingClientRect();' +
'    var px=(cx-r.left-tx)/scale,py=(cy-r.top-ty)/scale;' +
'    scale=Math.min(8,Math.max(0.15,scale*f));' +
'    tx=cx-r.left-px*scale;ty=cy-r.top-py*scale;apply();}' +
'  function zc(f){var r=vp.getBoundingClientRect();zoomAt(f,r.left+r.width/2,r.top+r.height/2);}' +
'  fig.querySelector("[data-act=in]").addEventListener("click",function(){zc(1.25);});' +
'  fig.querySelector("[data-act=out]").addEventListener("click",function(){zc(0.8);});' +
'  fig.querySelector("[data-act=reset]").addEventListener("click",fit);' +
'  fig.querySelector("[data-act=full]").addEventListener("click",function(){' +
'    if(document.fullscreenElement)document.exitFullscreen();' +
'    else if(fig.requestFullscreen)fig.requestFullscreen();});' +
'  vp.addEventListener("wheel",function(e){e.preventDefault();zoomAt(e.deltaY<0?1.12:0.89,e.clientX,e.clientY);},{passive:false});' +
'  vp.addEventListener("pointerdown",function(e){dragging=true;sx=e.clientX-tx;sy=e.clientY-ty;vp.setPointerCapture(e.pointerId);vp.style.cursor="grabbing";});' +
'  vp.addEventListener("pointermove",function(e){if(!dragging)return;tx=e.clientX-sx;ty=e.clientY-sy;apply();});' +
'  vp.addEventListener("pointerup",function(){dragging=false;vp.style.cursor="grab";});' +
'  document.addEventListener("fullscreenchange",function(){setTimeout(fit,60);});' +
'  fit();' +
'});' +
'})();';

const html = '<!doctype html><html lang="en"><head><meta charset="utf-8">'
+ '<meta name="viewport" content="width=device-width,initial-scale=1">'
+ '<title>myClick — Data Model Diagrams</title>'
+ '<style>'
+ 'html{scroll-behavior:smooth}'
+ 'body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;max-width:960px;margin:0 auto;padding:32px 24px;color:#1c1c1e;background:#fff;line-height:1.55}'
+ 'h1{font-size:26px;margin:0 0 4px}'
+ 'h2{font-size:20px;margin:0 0 8px;scroll-margin-top:18px}'
+ 'section{margin:0 0 40px;padding-bottom:8px;border-bottom:1px solid #ededf2}'
+ 'section:last-child{border-bottom:none}'
+ 'p{margin:0 0 14px;color:#3a3a3c}'
+ 'code{background:#f2f2f7;padding:2px 6px;border-radius:5px;font-size:90%;font-family:"SF Mono",Menlo,monospace}'
+ '.top{color:#8e8e93;font-size:13px;margin:0 0 24px}'
+ '.toc{margin:0 0 36px;padding:14px 18px;background:#f7f7fa;border:1px solid #e6e6ee;border-radius:12px}'
+ '.toc-h{font-weight:600;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:#6b6b70;margin:0 0 8px}'
+ '.toc ol{margin:0;padding-left:20px;columns:2;column-gap:28px}'
+ '.toc li{margin:3px 0;break-inside:avoid}'
+ '.toc a{color:#2a5db0;text-decoration:none}'
+ '.toc a:hover{text-decoration:underline}'
+ '.toctop{position:fixed;right:16px;bottom:16px;background:#1c1c1e;color:#fff;font-size:12px;padding:7px 13px;border-radius:18px;text-decoration:none;opacity:.85;box-shadow:0 2px 8px rgba(0,0,0,.2);z-index:50}'
+ '.toctop:hover{opacity:1}'
+ '.diagram{margin:0}'
+ '.toolbar{display:flex;gap:6px;justify-content:flex-end;margin:0 0 6px}'
+ '.toolbar button{font-family:inherit;font-size:13px;padding:5px 11px;border:1px solid #d4d4dc;background:#f6f6f9;border-radius:8px;cursor:pointer;color:#1c1c1e}'
+ '.toolbar button:hover{background:#ebebf1}'
+ '.viewport{height:480px;overflow:hidden;background:#fbfbfd;border:1px solid #e8e8ee;border-radius:12px;cursor:grab;position:relative;touch-action:none;user-select:none}'
+ '.pan{transform-origin:0 0;position:absolute;top:0;left:0;will-change:transform}'
+ '.pan svg{display:block}'
+ '.diagram:fullscreen{background:#fff;padding:16px;box-sizing:border-box;display:flex;flex-direction:column}'
+ '.diagram:fullscreen .toolbar{margin-bottom:10px}'
+ '.diagram:fullscreen .viewport{height:100%;flex:1}'
+ '</style></head><body>'
+ '<h1>myClick — Data Model Diagrams</h1>'
+ '<p class="top">Living artifact · regenerate with <code>node scripts/build-diagrams.mjs</code> · drag to pan, scroll to zoom, or Full screen any diagram</p>'
+ tocHtml
+ bodyHtml
+ '<a href="#toc" class="toctop">Contents</a>'
+ '<script>' + CLIENT_JS + '</script>'
+ '</body></html>';

try {
  writeFileSync(OUT, html);
} catch (err) {
  console.error(`Cannot write output file "${OUT}": ${err.message}`);
  process.exit(1);
}
console.log(`Wrote ${OUT} with ${blocks.length} interactive diagram(s) + navigable TOC`);
