// Builds docs/data-model-diagrams.html from docs/data-model-diagrams.md.
// Each ```mermaid block -> inline SVG in an interactive viewport (drag-pan,
// wheel-zoom, Fit, Full screen). A navigable table of contents links to each
// section, with a floating "Contents" button to jump back. Single
// self-contained, offline HTML: inline SVG + inline JS, no CDN.
//
// The page is the myClick house standard for Library diagrams: dark shell, a
// semantic entity-class legend, and a hover/focus tooltip layer. Mermaid emits
// the light source palette from the markdown's classDef lines; recolourToHouse()
// below remaps those inline colours to the house tones so the SVGs match the
// legend. Keep the tones here and the legend CSS in step - they are one palette.
//   Usage: node scripts/build-diagrams.mjs
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, existsSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const SRC = 'docs/data-model-diagrams.md';
const OUT = 'docs/data-model-diagrams.html';

// The renderer is pinned. Mermaid reflows node geometry between minor releases,
// so a floating version rewrites all twelve SVGs on every regeneration and buries
// the real content change in churn. mermaid-cli depends on mermaid by caret range,
// so the layout engine needs pinning through an npm override, not just the CLI.
// Bump both deliberately, and commit the reflow as its own commit.
const MERMAID_CLI_VERSION = '11.15.0';
const MERMAID_VERSION = '11.15.0';

// mermaid-cli renders in headless Chrome and takes the browser path from a puppeteer
// config file, so that file has to exist on disk before the first render.
const CHROME = process.env.PUPPETEER_EXECUTABLE_PATH
  || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
if (!existsSync(CHROME)) {
  console.error(`Cannot find a browser to render with: "${CHROME}" does not exist.`);
  console.error('Install Google Chrome, or point PUPPETEER_EXECUTABLE_PATH at a Chrome/Chromium binary.');
  process.exit(1);
}

const dir = mkdtempSync(join(tmpdir(), 'mmd-'));
const PUP = join(dir, 'puppeteer.json');
writeFileSync(PUP, JSON.stringify({ executablePath: CHROME, args: ['--no-sandbox'] }));

// Mermaid sketches class-diagram node outlines through rough.js, which seeds itself
// randomly unless told otherwise - without a fixed seed the same source renders
// different bezier control points on every run. Pin the seed so a regeneration with
// no content change is a no-op diff.
const CFG = join(dir, 'mermaid.json');
writeFileSync(CFG, JSON.stringify({ handDrawnSeed: 1 }));

// Pinned renderer, provisioned once into a versioned temp dir and reused after that.
const RENDERER = join(tmpdir(), `myclick-mermaid-${MERMAID_CLI_VERSION}-${MERMAID_VERSION}`);
const MMDC = join(RENDERER, 'node_modules', '.bin', 'mmdc');
if (!existsSync(MMDC)) {
  console.log(`Installing pinned renderer (mermaid-cli ${MERMAID_CLI_VERSION} / mermaid ${MERMAID_VERSION}) into ${RENDERER}`);
  mkdirSync(RENDERER, { recursive: true });
  writeFileSync(join(RENDERER, 'package.json'), `${JSON.stringify({
    name: 'myclick-diagram-renderer',
    version: '1.0.0',
    private: true,
    dependencies: { '@mermaid-js/mermaid-cli': MERMAID_CLI_VERSION },
    overrides: { mermaid: MERMAID_VERSION },
  }, null, 2)}\n`);
  try {
    execFileSync('npm', ['install', '--no-audit', '--no-fund', '--loglevel', 'error'], {
      cwd: RENDERER,
      stdio: 'inherit',
      env: { ...process.env, PUPPETEER_SKIP_DOWNLOAD: 'true' },
    });
  } catch (err) {
    console.error(`\nCannot install the pinned mermaid renderer into ${RENDERER}: ${err.message}`);
    console.error('This step needs network access to the npm registry.');
    process.exit(1);
  }
}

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
if (!blocks.length) {
  console.error(`No \`\`\`mermaid blocks found in "${SRC}" - refusing to overwrite "${OUT}" with an empty page.`);
  process.exit(1);
}

// ---------------------------------------------------------------------------
// House palette. Node tones are keyed by the mermaid class name from the source
// classDef lines, not by the source colour: pub, port and key all render #eef in
// the markdown but carry different meanings, so only the class tells them apart.
// Every value here has a matching legend swatch in the page CSS below.
// ---------------------------------------------------------------------------
const NODE_TONES = {
  pub: ['#1b212b', '#3a4452'],
  port: ['#1b212b', '#3a4452'],
  priv: ['#16241a', '#5fbf8f'],
  key: ['#241f12', '#e6b34d'],
  reused: ['#152233', '#5aa9e6'],
  newc: ['#241a14', '#d98a5b'],
  plain: ['#1a1d23', '#4a525e'],
};
const NOTE_TONE = ['#1f1d15', '#b8a24d']; // mermaid's default note fill/stroke
const INK = '#e7ebf0';

// Repaint one mermaid SVG into the house tones. Only the rendered markup is
// touched - the SVG's own <style> block keeps mermaid's defaults, because the
// page's dark override layer already outranks it. Inline styles and presentation
// attributes do not lose to a stylesheet, so those are the ones rewritten here.
function recolourToHouse(svg) {
  const cut = svg.indexOf('</style>');
  const head = cut < 0 ? '' : svg.slice(0, cut);
  let body = cut < 0 ? svg : svg.slice(cut);
  body = body
    .replace(/#fff5ad/g, NOTE_TONE[0])
    .replace(/#aaaa33/g, NOTE_TONE[1])
    .replace(/color:(\s*)(?:#000|rgb\(0, 0, 0\))/g, (m, sp) => `color:${sp}${INK}`);
  body = body.replace(/<g class="node ([^"]*)"([\s\S]*?)(?=<g class="node |<\/svg>)/g, (m, cls, chunk) => {
    const tone = cls.split(/\s+/).map((c) => NODE_TONES[c]).find(Boolean);
    if (!tone) return m; // unclassed nodes and notes: handled above or by the CSS layer
    return `<g class="node ${cls}"${chunk
      .replace(/fill:#[0-9a-fA-F]{3,8}(?= !important)/g, `fill:${tone[0]}`)
      .replace(/stroke:#[0-9a-fA-F]{3,8}(?= !important)/g, `stroke:${tone[1]}`)}`;
  });
  return head + body;
}

function render(code, idx, title) {
  const inF = join(dir, `d${idx}.mmd`);
  const outF = join(dir, `d${idx}.svg`);
  writeFileSync(inF, code);
  console.log(`Rendering diagram ${idx}: ${title}`);
  try {
    execFileSync(
      MMDC,
      ['-i', inF, '-o', outF, '-p', PUP, '-c', CFG, '-b', 'transparent'],
      { stdio: 'inherit', env: { ...process.env, PUPPETEER_SKIP_DOWNLOAD: 'true' } },
    );
  } catch (err) {
    console.error(`\nFailed to render diagram ${idx} "${title}": ${err.message}`);
    process.exit(1);
  }
  const svg = readFileSync(outF, 'utf8').replace(/<\?xml[\s\S]*?\?>/, '').replace(/<!DOCTYPE[\s\S]*?>/i, '');
  return recolourToHouse(svg);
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
    + '<button data-act="reset" title="Fit to view" aria-label="Fit diagram to view">Fit</button>'
    + '<button data-act="out" title="Zoom out" aria-label="Zoom out">&minus;</button>'
    + '<button data-act="in" title="Zoom in" aria-label="Zoom in">+</button>'
    + '<button data-act="full" title="Toggle full screen" aria-label="Toggle full screen">Full screen</button>'
    + '</div>'
    + '<div class="viewport"><div class="pan">' + svg + '</div></div>'
    + '</figure></section>\n';
});

const tocHtml = '<nav id="toc" class="toc"><div class="toc-h">Contents</div><ol>' + tocItems + '</ol></nav>';

// Screen-reader summary of the whole page. The count tracks the diagram set; the
// subject list is hand-maintained - revise it when the set of diagrams changes.
const COUNT_WORDS = ['No', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten', 'Eleven', 'Twelve'];
const countWord = COUNT_WORDS[blocks.length] || String(blocks.length);
const SUMMARY = countWord + ' locked architecture reference diagrams for myClick: the entity / data model, '
  + 'UML object instances, the cryptographic key-wrapping model, commercial entities, the SECURITY DEFINER '
  + 'RPC surface, RPC-layer access control, and the recognition-spike architecture. Node colour encodes each '
  + 'entity’s class; relationship lines and labels are unchanged from the source data model. '
  + 'Each diagram pans and zooms.';

const LEGEND_HTML = `<div class="legend" role="group" aria-label="Entity-class colour legend">
<div class="legend-h">Colour = entity class (same across all 12 diagrams)</div>
<div class="legend-grid">
<div class="lg-item" data-tip="lg-base" tabindex="0" aria-label="Baseline: public, port, or uncategorised entity"><span class="lg-sw sw-base" aria-hidden="true"></span><span><span class="lg-name">Baseline</span> <span class="lg-meaning">public / port / core entity</span></span></div>
<div class="lg-item" data-tip="lg-key" tabindex="0" aria-label="Crypto: key-wrapping artifact"><span class="lg-sw sw-key" aria-hidden="true"></span><span><span class="lg-name">Crypto key</span> <span class="lg-meaning">key-wrapping artifact</span></span></div>
<div class="lg-item" data-tip="lg-priv" tabindex="0" aria-label="Private: sensitive or biometric entity"><span class="lg-sw sw-priv" aria-hidden="true"></span><span><span class="lg-name">Private</span> <span class="lg-meaning">sensitive / biometric</span></span></div>
<div class="lg-item" data-tip="lg-reused" tabindex="0" aria-label="Reused from homefit"><span class="lg-sw sw-reused" aria-hidden="true"></span><span><span class="lg-name">Reused</span> <span class="lg-meaning">from homefit pipeline</span></span></div>
<div class="lg-item" data-tip="lg-newc" tabindex="0" aria-label="New: proposed myClick code"><span class="lg-sw sw-newc" aria-hidden="true"></span><span><span class="lg-name">New code</span> <span class="lg-meaning">new myClick / proposed</span></span></div>
<div class="lg-item" data-tip="lg-plain" tabindex="0" aria-label="Plain entity"><span class="lg-sw sw-plain" aria-hidden="true"></span><span><span class="lg-name">Plain</span> <span class="lg-meaning">unstyled entity</span></span></div>
<div class="lg-item" data-tip="lg-note" tabindex="0" aria-label="Annotation note"><span class="lg-sw sw-note" aria-hidden="true"></span><span><span class="lg-name">Note</span> <span class="lg-meaning">in-diagram annotation</span></span></div>
<div class="lg-item" data-tip="lg-edge" tabindex="0" aria-label="Relationship line between entities"><span class="lg-edge" aria-hidden="true"></span><span><span class="lg-name">Relationship</span> <span class="lg-meaning">edge between entities</span></span></div>
</div></div>`;

const CSS = `
:root{
  --bg:#0f1115; --panel:#161a21; --ink:#e7ebf0; --dim:#9aa4b2; --line:#2a313c;
  --accent:#e6b34d;
  /* semantic entity-class palette (mirrors the legend) */
  --c-base:#3a4452;  --c-key:#e6b34d;  --c-priv:#5fbf8f; --c-reused:#5aa9e6;
  --c-newc:#d98a5b;  --c-plain:#4a525e; --c-note:#b8a24d;
}
html{scroll-behavior:smooth}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;max-width:980px;margin:0 auto;padding:32px 24px;color:var(--ink);background:var(--bg);line-height:1.55}
h1{font-size:26px;margin:0 0 4px;color:var(--ink)}
h2{font-size:20px;margin:0 0 8px;scroll-margin-top:18px;color:var(--ink)}
section{margin:0 0 40px;padding-bottom:8px;border-bottom:1px solid var(--line)}
section:last-child{border-bottom:none}
p{margin:0 0 14px;color:var(--dim)}
code{background:#1d2430;padding:2px 6px;border-radius:5px;font-size:90%;font-family:"SF Mono",Menlo,monospace;color:#d6dde7}
.top{color:#6f7886;font-size:13px;margin:0 0 22px}
.toc{margin:0 0 28px;padding:14px 18px;background:var(--panel);border:1px solid var(--line);border-radius:12px}
.toc-h{font-weight:600;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--dim);margin:0 0 8px}
.toc ol{margin:0;padding-left:20px;columns:2;column-gap:28px}
.toc li{margin:3px 0;break-inside:avoid}
.toc a{color:var(--accent);text-decoration:none}
.toc a:hover{text-decoration:underline}
.toctop{position:fixed;right:16px;bottom:16px;background:var(--accent);color:#1a1407;font-weight:600;font-size:12px;padding:7px 13px;border-radius:18px;text-decoration:none;opacity:.9;box-shadow:0 2px 10px rgba(0,0,0,.45);z-index:50}
.toctop:hover{opacity:1}
/* shared legend */
.legend{margin:0 0 30px;padding:14px 18px;background:var(--panel);border:1px solid var(--line);border-radius:12px}
.legend-h{font-weight:600;font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--dim);margin:0 0 10px}
.legend-grid{display:flex;flex-wrap:wrap;gap:8px 18px;margin:0}
.lg-item{display:flex;align-items:center;gap:8px;font-size:13px;color:var(--ink);cursor:default}
.lg-sw{width:26px;height:16px;border-radius:4px;flex:none;border-width:2px;border-style:solid}
.lg-name{font-weight:600}
.lg-meaning{color:var(--dim)}
.sw-base{background:#1b212b;border-color:var(--c-base)}
.sw-key{background:#241f12;border-color:var(--c-key)}
.sw-priv{background:#16241a;border-color:var(--c-priv)}
.sw-reused{background:#152233;border-color:var(--c-reused)}
.sw-newc{background:#241a14;border-color:var(--c-newc)}
.sw-plain{background:#1a1d23;border-color:var(--c-plain)}
.sw-note{background:#1f1d15;border-color:var(--c-note)}
.lg-edge{display:inline-block;width:26px;height:0;border:none;border-top-width:2.4px;border-top-style:solid;border-top-color:#7d8794}
/* diagram frame + toolbar */
.diagram{margin:0}
.toolbar{display:flex;gap:6px;justify-content:flex-end;margin:0 0 6px}
.toolbar button{font-family:inherit;font-size:13px;padding:5px 11px;border:1px solid var(--line);background:var(--panel);border-radius:8px;cursor:pointer;color:var(--ink)}
.toolbar button:hover{background:#1f2630;border-color:#3a4452}
.toolbar button:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
.viewport{height:480px;overflow:hidden;background:#12161d;border:1px solid var(--line);border-radius:12px;cursor:grab;position:relative;touch-action:none;user-select:none}
.pan{transform-origin:0 0;position:absolute;top:0;left:0;will-change:transform}
.pan svg{display:block;background:transparent!important}
.diagram:fullscreen{background:var(--bg);padding:16px;box-sizing:border-box;display:flex;flex-direction:column}
.diagram:fullscreen .toolbar{margin-bottom:10px}
.diagram:fullscreen .viewport{height:100%;flex:1;background:#12161d}
/* accessibility */
.sr-only{position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap;border:0}
/* fixed tooltip */
#tip{position:fixed;z-index:80;max-width:320px;background:#11151c;color:var(--ink);border:1px solid #303a47;border-radius:10px;padding:9px 12px;font-size:12.5px;line-height:1.5;box-shadow:0 8px 26px rgba(0,0,0,.55);pointer-events:none;opacity:0;transition:opacity .08s ease;display:none}
#tip.show{opacity:1;display:block}
#tip .tip-t{font-weight:700;color:var(--accent);margin:0 0 3px;font-size:13px}
#tip .tip-b{color:#c8d0db;margin:0}
/* ====== DARK OVERRIDE LAYER for the mermaid-emitted SVGs ====== */
svg#my-svg{background:transparent!important}
/* default (uncategorised) node fills/strokes */
svg#my-svg .node rect,svg#my-svg .node circle,svg#my-svg .node ellipse,svg#my-svg .node polygon,svg#my-svg .node path{fill:#1b212b!important;stroke:#3a4452!important}
/* labels -> light ink */
svg#my-svg .nodeLabel,svg#my-svg .nodeLabel p,svg#my-svg .label,svg#my-svg .label text,svg#my-svg span,svg#my-svg tspan,svg#my-svg foreignObject div{color:#e7ebf0!important;fill:#e7ebf0!important}
/* edges (relationship lines) -> mid grey */
svg#my-svg .flowchart-link,svg#my-svg .edgePath .path,svg#my-svg path.flowchart-link{stroke:#74808f!important}
svg#my-svg .flowchart-link{stroke:#74808f!important}
svg#my-svg .edgePath .path{stroke:#74808f!important}
svg#my-svg .marker,svg#my-svg .marker.cross,svg#my-svg .arrowheadPath,svg#my-svg #my-svg_flowchart-pointEnd,svg#my-svg marker path{fill:#8a93a1!important;stroke:#8a93a1!important}
/* edge labels -> dark chip, light text */
svg#my-svg .edgeLabel,svg#my-svg .edgeLabel p,svg#my-svg .labelBkg{background-color:#161a21!important;color:#cbd3de!important;fill:#cbd3de!important}
svg#my-svg .edgeLabel rect{fill:#161a21!important;opacity:.92!important}
svg#my-svg .edgeLabel foreignObject div{color:#cbd3de!important}
/* clusters / subgraphs -> dark panel */
svg#my-svg .cluster rect{fill:#13171e!important;stroke:#3a4452!important}
svg#my-svg .cluster text,svg#my-svg .cluster span{fill:#aab2bf!important;color:#aab2bf!important}
/* class-tone strokes reinforced (fills handled inline) */
svg#my-svg .priv>*{stroke:#5fbf8f!important}
svg#my-svg .reused>*{stroke:#5aa9e6!important}
svg#my-svg .newc>*{stroke:#d98a5b!important}
svg#my-svg .key>*{stroke:#e6b34d!important}
svg#my-svg .plain>*{stroke:#4a525e!important}
/* hover highlight via accent */
svg#my-svg g.node:hover rect,svg#my-svg g.node:hover polygon,svg#my-svg g.node:hover path.basic{stroke:var(--accent)!important}
`;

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
'  function apply(){pan.style.transform="translate("+tx+"px,"+ty+"px) scale("+scale+")";}' +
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

const TIP_HTML = '<div id="tip" role="status" aria-live="polite" aria-hidden="true"><span class="tip-t"></span><span class="tip-b"></span></div>';

// Tooltip layer: legend swatches plus every node in every SVG. String.raw keeps the
// regex backslashes intact on the way into the page.
const TIP_JS = String.raw`(function(){
var TIPS={
 "lg-base":{t:"Baseline entity",b:"Public, port, or uncategorised core entity. The neutral dark fill is the data model's default — most tables and protocol objects. “Port” here means a Storage Port: the abstract seam the protocol depends on, with the real Postgres implementation injected underneath."},
 "lg-key":{t:"Crypto key artifact",b:"A key-wrapping artifact in the E2EE (end-to-end-encrypted) chain — content keys, vault keys, group-key wraps. Gold marks anything the server stores only as opaque ciphertext and can never decrypt."},
 "lg-priv":{t:"Private / sensitive",b:"A sensitive or biometric entity (e.g. a face embedding template). These are the artifacts the privacy posture protects most strictly; only ciphertext is ever persisted."},
 "lg-reused":{t:"Reused from homefit",b:"Code reused from homefit's recognition pipeline behind the RecognitionPipeline interface (the shared-library seam). Blue = the proven part we are not rebuilding."},
 "lg-newc":{t:"New myClick code",b:"New or proposed myClick code that is not yet locked — the keepable-spike additions written for this product. Warm tone marks what is still being built."},
 "lg-plain":{t:"Plain entity",b:"An unstyled entity with no special class — shown muted so the semantically-coloured entities stand out."},
 "lg-note":{t:"Annotation note",b:"An in-diagram note or callout (parchment tone) — explanatory text drawn inside the graph, not an entity of the data model."},
 "lg-edge":{t:"Relationship line",b:"An edge between two entities: a relationship, association, or dependency. Edge labels (the small chips) read as the cardinality or role. Edges and labels are unchanged from the source data model."}
};
var tip=document.getElementById("tip");
var tT=tip.querySelector(".tip-t"), tB=tip.querySelector(".tip-b");
function show(d){if(!d)return;tT.textContent=d.t||"";tB.textContent=d.b||"";tip.classList.add("show");tip.setAttribute("aria-hidden","false");}
function hide(){tip.classList.remove("show");tip.setAttribute("aria-hidden","true");}
function pos(x,y){var w=tip.offsetWidth||280,h=tip.offsetHeight||80,m=14;var l=x+m,t=y+m;
 if(l+w>window.innerWidth-8)l=x-w-m; if(l<8)l=8;
 if(t+h>window.innerHeight-8)t=y-h-m; if(t<8)t=8;
 tip.style.left=l+"px";tip.style.top=t+"px";}
function wire(el,key){var d=TIPS[key];if(!d)return;
 el.addEventListener("mouseenter",function(e){show(d);pos(e.clientX,e.clientY);});
 el.addEventListener("mousemove",function(e){pos(e.clientX,e.clientY);});
 el.addEventListener("mouseleave",hide);
 el.addEventListener("focus",function(){var r=el.getBoundingClientRect();show(d);pos(r.left+r.width/2,r.top);});
 el.addEventListener("blur",hide);
}
// legend swatches
document.querySelectorAll("[data-tip]").forEach(function(el){wire(el,el.getAttribute("data-tip"));});
// key entity nodes: build a generic tip from the node's own label + its class tone,
// expanding the acronyms a reader is likely to meet. Self-contained per node.
var CLASS_NOTE={
 key:"Crypto key-wrapping artifact — stored only as opaque ciphertext; the server cannot decrypt it.",
 priv:"Private / sensitive entity (e.g. a biometric face embedding). Persisted as ciphertext only.",
 reused:"Reused from homefit's recognition pipeline (the shared-library seam).",
 newc:"New / proposed myClick code, not yet locked.",
 plain:"Plain entity — no special class.",
 base:"Baseline entity — public, port, or core table."
};
function expandAcr(s){
 // expand common acronyms inline on first appearance within this tooltip
 var seen={};
 var map=[["RPC","RPC (Remote Procedure Call — a server-side function the client calls)"],
  ["RLS","RLS (Row-Level Security — Postgres per-row access rules)"],
  ["E2EE","E2EE (end-to-end-encrypted)"],
  ["ACL","ACL (Access Control List)"],
  ["UML","UML (Unified Modeling Language)"],
  ["IAP","IAP (In-App Purchase)"],
  ["GeoJSON","GeoJSON (a JSON format for geographic shapes)"]];
 map.forEach(function(p){if(!seen[p[0]]){var re=new RegExp("\\b"+p[0]+"\\b");if(re.test(s)){s=s.replace(re,p[1]);seen[p[0]]=1;}}});
 return s;
}
document.querySelectorAll("svg#my-svg g.node").forEach(function(g){
 var lab=g.querySelector(".nodeLabel");
 if(!lab)return;
 var title=(lab.textContent||"").trim().split("\n")[0].slice(0,80);
 if(!title)return;
 var cls="base";
 ["key","priv","reused","newc","plain"].forEach(function(c){if(g.classList.contains(c))cls=c;});
 var d={t:title,b:expandAcr(CLASS_NOTE[cls])};
 g.setAttribute("tabindex","0");
 g.setAttribute("role","img");
 g.setAttribute("aria-label",title+". "+d.b);
 g.style.cursor="default";
 g.addEventListener("mouseenter",function(e){show(d);pos(e.clientX,e.clientY);});
 g.addEventListener("mousemove",function(e){pos(e.clientX,e.clientY);});
 g.addEventListener("mouseleave",hide);
 g.addEventListener("focus",function(){var r=g.getBoundingClientRect();show(d);pos(r.left+r.width/2,r.top);});
 g.addEventListener("blur",hide);
});
})();`;

const html = '<!doctype html><html lang="en"><head><meta charset="utf-8">'
+ '<meta name="viewport" content="width=device-width,initial-scale=1">'
+ '<title>myClick — Data Model Diagrams</title>'
+ '<style>' + CSS + '</style></head><body>'
+ '<h2 class="sr-only">' + SUMMARY + '</h2>'
+ '<h1>myClick — Data Model Diagrams</h1>'
+ '<p class="top">Living artifact · regenerate with <code>node scripts/build-diagrams.mjs</code> · drag to pan · scroll to zoom · Full screen any diagram · hover a node or legend swatch for detail</p>'
+ tocHtml
+ LEGEND_HTML
+ bodyHtml
+ '<a href="#toc" class="toctop">Contents</a>'
+ '<script>' + CLIENT_JS + '</script>'
+ TIP_HTML
+ '<script>' + TIP_JS + '</script>'
+ '</body></html>';

try {
  writeFileSync(OUT, html);
} catch (err) {
  console.error(`Cannot write output file "${OUT}": ${err.message}`);
  process.exit(1);
}
console.log(`Wrote ${OUT} with ${blocks.length} interactive diagram(s) + navigable TOC`);
