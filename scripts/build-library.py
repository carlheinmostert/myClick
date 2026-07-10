#!/usr/bin/env python3
"""Build the self-contained myClick Library page.

Reads docs/library/library.json (the manifest) and every document it lists,
then stitches a single, double-clickable docs/library/index.html with all
content baked in. Markdown and code render offline (marked + highlight.js are
vendored and inlined); mermaid diagrams render from the same CDN the rest of
the repo already uses (online), and fail loud with a visible notice offline.

Usage:
    python3 scripts/build-library.py

Add a new document by adding one line to docs/library/library.json, then
re-running this script. Nothing else to touch.
"""

from __future__ import annotations

import base64
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "docs" / "library" / "library.json"
OUT = ROOT / "docs" / "library" / "index.html"
VENDOR = ROOT / "scripts" / "vendor"

MIME = {
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".json": "application/json",
}


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def data_uri(path: Path) -> str | None:
    if not path.exists():
        print(f"  ! asset missing, left as-is: {path}", file=sys.stderr)
        return None
    mime = MIME.get(path.suffix.lower(), "application/octet-stream")
    b64 = base64.b64encode(path.read_bytes()).decode("ascii")
    return f"data:{mime};base64,{b64}"


def inline_local_assets(md_text: str, base_dir: Path) -> str:
    """Inline local <img src> and ![](...) references as data URIs so the
    rendered markdown is fully self-contained (no broken relative paths)."""

    def is_remote(src: str) -> bool:
        return src.startswith(("http://", "https://", "data:", "//", "#"))

    def repl_attr(m: re.Match) -> str:
        src = m.group(1)
        if is_remote(src):
            return m.group(0)
        uri = data_uri((base_dir / src).resolve())
        return m.group(0).replace(f'src="{src}"', f'src="{uri}"') if uri else m.group(0)

    md_text = re.sub(r'src="([^"]+)"', repl_attr, md_text)

    def repl_md(m: re.Match) -> str:
        alt, src = m.group(1), m.group(2).strip()
        if is_remote(src):
            return m.group(0)
        uri = data_uri((base_dir / src).resolve())
        return f"![{alt}]({uri})" if uri else m.group(0)

    md_text = re.sub(r"!\[([^\]]*)\]\(([^)\s]+)\)", repl_md, md_text)
    return md_text


def bundle_html_document(html_text: str, base_dir: Path) -> str:
    """Inline static HTML assets and inject a lookup for runtime-built URLs.

    Library HTML documents run from Blob URLs, so ordinary relative fetches and
    dynamically-created image URLs cannot resolve. Source HTML keeps normal
    relative paths for local-doc-server use; this build-only bundle supplies the
    same files as data URIs/text when the document is framed by the Library.
    """
    assets: dict[str, str] = {}
    texts: dict[str, str] = {}

    def register(rel: str) -> str | None:
        if rel.startswith(("http://", "https://", "data:", "//", "#", "/")):
            return None
        path = (base_dir / rel).resolve()
        try:
            path.relative_to(ROOT)
        except ValueError:
            return None
        if not path.is_file():
            return None
        suffix = path.suffix.lower()
        if suffix == ".json":
            texts[rel] = read_text(path)
        if suffix in MIME:
            uri = data_uri(path)
            if uri:
                assets[rel] = uri
                return uri
        return None

    # Register explicitly quoted local images/JSON, including JavaScript strings.
    quoted = re.findall(
        r"""["']([^"'<>]+\.(?:svg|png|jpe?g|gif|webp|json))["']""",
        html_text,
        flags=re.IGNORECASE,
    )
    for rel in quoted:
        register(rel)

    # Runtime icon helpers construct paths from a directory + filename. Bundle
    # the directory when its relative name appears anywhere in the document.
    for dirname in (
        "floating-toolbar-icons",
        "floating-toolbar-style-previews",
    ):
        directory = base_dir / dirname
        if dirname not in html_text or not directory.is_dir():
            continue
        for path in sorted(directory.iterdir()):
            if path.is_file() and path.suffix.lower() in MIME:
                register(path.relative_to(base_dir).as_posix())

    # Static markup can use data URIs directly. Runtime-created URLs use the
    # injected window.__DOC_BUNDLE__.assets lookup instead.
    def repl_attr(m: re.Match) -> str:
        attr, rel = m.group(1), m.group(2)
        uri = assets.get(rel) or register(rel)
        return f'{attr}="{uri}"' if uri else m.group(0)

    html_text = re.sub(
        r'(src|href)="([^"]+\.(?:svg|png|jpe?g|gif|webp|json))"',
        repl_attr,
        html_text,
        flags=re.IGNORECASE,
    )

    if not assets and not texts:
        return html_text

    payload = json.dumps(
        {"assets": assets, "texts": texts}, ensure_ascii=False
    ).replace("</", "<\\/")
    bootstrap = f'<script>window.__DOC_BUNDLE__={payload};</script>'
    if "<head>" in html_text:
        return html_text.replace("<head>", f"<head>\n{bootstrap}", 1)
    return bootstrap + html_text


def slugify(file_rel: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9]+", "-", file_rel.lower()).strip("-")
    return s


def build():
    if not MANIFEST.exists():
        sys.exit(f"manifest not found: {MANIFEST}")
    manifest = json.loads(read_text(MANIFEST))

    groups_meta = []
    docs = {}
    seen = set()
    total = 0
    missing = 0

    for group in manifest["groups"]:
        items_meta = []
        for item in group["items"]:
            file_rel = item["file"]
            src = ROOT / file_rel
            slug = slugify(file_rel)
            if slug in seen:
                slug = f"{slug}-{len(seen)}"
            seen.add(slug)

            if not src.exists():
                print(f"  ! MISSING source, skipped: {file_rel}", file=sys.stderr)
                missing += 1
                continue

            suffix = src.suffix.lower()
            if suffix == ".md":
                kind = "markdown"
                content = inline_local_assets(read_text(src), src.parent)
            elif suffix in (".html", ".htm"):
                kind = "html"
                content = bundle_html_document(read_text(src), src.parent)
            else:
                print(f"  ! unsupported type, skipped: {file_rel}", file=sys.stderr)
                continue

            doc = {"kind": kind, "content": content}

            pdf_rel = item.get("pdf")
            has_pdf = False
            if pdf_rel:
                pdf_path = ROOT / pdf_rel
                if pdf_path.exists():
                    doc["pdf"] = base64.b64encode(pdf_path.read_bytes()).decode("ascii")
                    doc["pdfName"] = Path(pdf_rel).name
                    has_pdf = True
                else:
                    print(f"  ! pdf missing: {pdf_rel}", file=sys.stderr)

            docs[slug] = doc
            items_meta.append(
                {
                    "slug": slug,
                    "title": item["title"],
                    "desc": item.get("desc", ""),
                    "badge": item.get("badge", ""),
                    "kind": kind,
                    "file": file_rel,
                    "hasPdf": has_pdf,
                }
            )
            total += 1

        if items_meta:
            groups_meta.append(
                {"title": group["title"], "blurb": group.get("blurb", ""), "items": items_meta}
            )

    data = {
        "meta": {
            "title": manifest.get("title", "Library"),
            "subtitle": manifest.get("subtitle", ""),
            "footer": manifest.get("footer", ""),
        },
        "groups": groups_meta,
        "docs": docs,
    }

    data_json = json.dumps(data, ensure_ascii=False).replace("</", "<\\/")
    marked_js = read_text(VENDOR / "marked.min.js")
    hljs_js = read_text(VENDOR / "highlight.min.js")
    hljs_css = read_text(VENDOR / "highlight-github.min.css")

    html = (
        TEMPLATE.replace("/*__HLJS_CSS__*/", hljs_css)
        .replace("/*__MARKED_JS__*/", marked_js)
        .replace("/*__HLJS_JS__*/", hljs_js)
        .replace("/*__DATA_JSON__*/", data_json)
        .replace("__TITLE__", html_escape(data["meta"]["title"]))
    )

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(html, encoding="utf-8")
    size_kb = OUT.stat().st_size / 1024
    print(f"Built {OUT.relative_to(ROOT)}  ({total} documents, {size_kb:.0f} KB)")
    if missing:
        print(f"  ({missing} manifest entries had missing sources — see warnings above)")


def html_escape(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


TEMPLATE = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>__TITLE__</title>
<style>
/*__HLJS_CSS__*/
</style>
<style>
  :root {
    --bg: #f4f4f6;
    --panel: #ffffff;
    --ink: #1c1c1e;
    --muted: #6b6b70;
    --line: #e4e4ea;
    --accent: #b8860b;
    --accent-soft: #fdf6e3;
    --accent-ink: #8a6d0b;
    --sidebar-w: 320px;
  }
  * { box-sizing: border-box; }
  html, body { height: 100%; margin: 0; }
  body {
    font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
    color: var(--ink); background: var(--bg);
    display: flex; min-height: 100%;
  }
  a { color: var(--accent-ink); }

  /* Sidebar */
  #sidebar {
    width: var(--sidebar-w); min-width: var(--sidebar-w);
    height: 100vh; position: sticky; top: 0;
    background: var(--panel); border-right: 1px solid var(--line);
    display: flex; flex-direction: column;
  }
  .brand { padding: 1.1rem 1.25rem 0.85rem; border-bottom: 1px solid var(--line); }
  .brand h1 { font-size: 1.15rem; margin: 0; letter-spacing: -0.01em; }
  .brand h1 .my { color: var(--muted); font-weight: 600; }
  .brand p { margin: 0.3rem 0 0; font-size: 0.8rem; color: var(--muted); line-height: 1.45; }
  .search-wrap { padding: 0.75rem 1rem; border-bottom: 1px solid var(--line); }
  #search {
    width: 100%; font: inherit; font-size: 0.86rem;
    padding: 0.5rem 0.7rem; border: 1px solid var(--line); border-radius: 8px;
    background: #fbfbfd; color: var(--ink);
  }
  #search:focus { outline: none; border-color: var(--accent); }
  #nav { overflow-y: auto; flex: 1; padding: 0.5rem 0 2rem; }
  .group { margin: 0.4rem 0 0.2rem; }
  .group > .g-title {
    font-size: 0.7rem; text-transform: uppercase; letter-spacing: 0.06em;
    color: var(--muted); font-weight: 700; padding: 0.6rem 1.25rem 0.25rem;
  }
  .nav-item {
    display: block; padding: 0.4rem 1.25rem; cursor: pointer;
    border-left: 3px solid transparent; color: var(--ink);
    font-size: 0.875rem; text-decoration: none;
  }
  .nav-item:hover { background: #f7f7fa; }
  .nav-item.active { background: var(--accent-soft); border-left-color: var(--accent); color: var(--accent-ink); font-weight: 600; }
  .nav-item .ni-title { display: flex; align-items: baseline; gap: 0.4rem; }
  .badge {
    font-size: 0.62rem; text-transform: uppercase; letter-spacing: 0.04em;
    border: 1px solid var(--line); border-radius: 999px; padding: 0 0.45rem;
    color: var(--muted); font-weight: 600; white-space: nowrap;
  }
  .nav-item.hidden { display: none; }
  .group.hidden { display: none; }

  /* Content */
  #main { flex: 1; min-width: 0; height: 100vh; overflow-y: auto; }
  #content { max-width: 940px; margin: 0 auto; padding: 2.2rem 2.5rem 6rem; }
  .doc-head { border-bottom: 1px solid var(--line); padding-bottom: 1rem; margin-bottom: 1.6rem; }
  .doc-head h2 { font-size: 1.7rem; margin: 0 0 0.3rem; letter-spacing: -0.01em; }
  .doc-head .desc { color: var(--muted); margin: 0 0 0.6rem; }
  .doc-head .meta-row { display: flex; flex-wrap: wrap; gap: 0.6rem; align-items: center; font-size: 0.78rem; color: var(--muted); }
  .doc-head .path { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.74rem; background: #f0f0f3; padding: 1px 7px; border-radius: 5px; }
  .pdf-btn {
    font: inherit; font-size: 0.78rem; cursor: pointer;
    background: var(--accent-soft); color: var(--accent-ink);
    border: 1px solid #ecd9a6; border-radius: 7px; padding: 0.25rem 0.7rem;
  }
  .pdf-btn:hover { background: #fbefcf; }

  /* Rendered markdown */
  .md h1 { font-size: 1.5rem; margin: 1.8rem 0 0.6rem; }
  .md h2 { font-size: 1.25rem; margin: 1.6rem 0 0.5rem; padding-bottom: 0.2rem; border-bottom: 1px solid var(--line); }
  .md h3 { font-size: 1.05rem; margin: 1.3rem 0 0.4rem; }
  .md h4 { font-size: 0.95rem; margin: 1.1rem 0 0.3rem; color: #333; }
  .md p, .md li { font-size: 0.95rem; }
  .md img { max-width: 100%; height: auto; display: block; margin: 1rem 0; }
  .md a { word-break: break-word; }
  .md table { border-collapse: collapse; width: 100%; margin: 1rem 0; font-size: 0.88rem; display: block; overflow-x: auto; }
  .md th, .md td { border: 1px solid var(--line); padding: 0.4rem 0.6rem; text-align: left; vertical-align: top; }
  .md th { background: #f7f7fa; }
  .md blockquote { margin: 1rem 0; padding: 0.1rem 1rem; border-left: 3px solid var(--accent); background: var(--accent-soft); border-radius: 0 6px 6px 0; color: #4a4a4f; }
  .md code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.85em; background: #f0f0f3; padding: 1px 5px; border-radius: 4px; }
  .md pre { background: #1c1c1e; border-radius: 8px; padding: 0.9rem 1.1rem; overflow-x: auto; }
  .md pre code { background: none; padding: 0; font-size: 0.82rem; line-height: 1.5; }
  .md hr { border: none; border-top: 1px solid var(--line); margin: 1.8rem 0; }
  .mermaid { background: #fff; border: 1px solid var(--line); border-radius: 10px; padding: 1rem; margin: 1.1rem 0; overflow-x: auto; text-align: center; }
  .mermaid-error { background: #fff; border: 1px dashed var(--line); border-radius: 10px; padding: 1rem 1.1rem; margin: 1.1rem 0; color: var(--muted); font-size: 0.85rem; }
  .mermaid-error code { font-family: ui-monospace, Menlo, monospace; font-size: 0.78rem; }

  /* Embedded HTML docs */
  .frame-note { font-size: 0.78rem; color: var(--muted); margin: 0 0 0.7rem; }
  iframe.doc-frame { width: 100%; height: calc(100vh - 220px); min-height: 540px; border: 1px solid var(--line); border-radius: 10px; background: #fff; }

  /* Home / landing */
  .home-hero { padding: 1rem 0 1.6rem; }
  .home-hero h2 { font-size: 2rem; margin: 0 0 0.4rem; letter-spacing: -0.02em; }
  .home-hero p { color: var(--muted); margin: 0; max-width: 60ch; }
  .home-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 1rem; margin-top: 1.4rem; }
  .home-card { background: var(--panel); border: 1px solid var(--line); border-radius: 12px; padding: 1rem 1.1rem; }
  .home-card h3 { margin: 0 0 0.25rem; font-size: 0.95rem; }
  .home-card .blurb { color: var(--muted); font-size: 0.82rem; margin: 0 0 0.6rem; }
  .home-card ul { margin: 0; padding-left: 1.05rem; }
  .home-card li { margin: 0.2rem 0; font-size: 0.85rem; }
  .home-card a { cursor: pointer; text-decoration: none; }
  .home-card a:hover { text-decoration: underline; }
  .home-foot { margin-top: 2.4rem; padding-top: 1rem; border-top: 1px solid var(--line); color: var(--muted); font-size: 0.76rem; }

  /* Mobile */
  #menu-btn { display: none; }
  @media (max-width: 820px) {
    body { display: block; }
    #sidebar { position: fixed; left: 0; top: 0; z-index: 40; transform: translateX(-100%); transition: transform 0.2s ease; box-shadow: 0 0 40px rgba(0,0,0,0.15); }
    body.nav-open #sidebar { transform: translateX(0); }
    #main { height: auto; }
    #content { padding: 1.3rem 1.1rem 5rem; }
    #menu-btn { display: inline-flex; position: fixed; top: 0.8rem; left: 0.8rem; z-index: 50; background: var(--panel); border: 1px solid var(--line); border-radius: 9px; padding: 0.4rem 0.7rem; font: inherit; font-size: 0.9rem; cursor: pointer; box-shadow: 0 1px 4px rgba(0,0,0,0.08); }
    iframe.doc-frame { height: 70vh; }
  }
</style>
</head>
<body>
<button id="menu-btn" aria-label="Toggle navigation">☰ Docs</button>

<aside id="sidebar">
  <div class="brand">
    <h1><span class="my">my</span>Click Library</h1>
    <p id="brand-sub"></p>
  </div>
  <div class="search-wrap">
    <input id="search" type="search" placeholder="Filter documents…" autocomplete="off">
  </div>
  <nav id="nav"></nav>
</aside>

<main id="main">
  <div id="content"></div>
</main>

<script type="application/json" id="library-data">
/*__DATA_JSON__*/
</script>

<script>
/*__MARKED_JS__*/
</script>
<script>
/*__HLJS_JS__*/
</script>

<script type="module">
  // Load mermaid from the same CDN the rest of the repo uses. Resolves to the
  // library on success, or null when offline (diagrams then fail loud).
  window.__mermaidReady = (async () => {
    try {
      const m = await import('https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs');
      m.default.initialize({ startOnLoad: false, theme: 'neutral', flowchart: { htmlLabels: true, curve: 'basis' } });
      return m.default;
    } catch (e) {
      return null;
    }
  })();
</script>

<script>
(function () {
  const DATA = JSON.parse(document.getElementById('library-data').textContent);
  const nav = document.getElementById('nav');
  const content = document.getElementById('content');
  document.getElementById('brand-sub').textContent = DATA.meta.subtitle || '';

  // index slug -> {meta, group}
  const index = {};
  DATA.groups.forEach(g => g.items.forEach(it => { index[it.slug] = { meta: it, group: g }; }));
  const fileIndex = {};
  DATA.groups.forEach(g => g.items.forEach(it => { fileIndex[it.file] = it.slug; }));

  function el(tag, attrs, html) {
    const e = document.createElement(tag);
    if (attrs) for (const k in attrs) e.setAttribute(k, attrs[k]);
    if (html != null) e.innerHTML = html;
    return e;
  }

  // ---- Sidebar ----
  DATA.groups.forEach(g => {
    const gEl = el('div', { class: 'group' });
    gEl.dataset.group = g.title;
    gEl.appendChild(el('div', { class: 'g-title' }, g.title));
    g.items.forEach(it => {
      const a = el('a', { class: 'nav-item', href: '#' + it.slug });
      a.dataset.slug = it.slug;
      a.dataset.hay = (it.title + ' ' + it.desc).toLowerCase();
      const badge = it.badge ? ` <span class="badge">${it.badge}</span>` : '';
      a.innerHTML = `<span class="ni-title">${escapeHtml(it.title)}${badge}</span>`;
      gEl.appendChild(a);
    });
    nav.appendChild(gEl);
  });

  // ---- Search ----
  document.getElementById('search').addEventListener('input', e => {
    const q = e.target.value.trim().toLowerCase();
    document.querySelectorAll('.group').forEach(gEl => {
      let any = false;
      gEl.querySelectorAll('.nav-item').forEach(a => {
        const hit = !q || a.dataset.hay.includes(q);
        a.classList.toggle('hidden', !hit);
        if (hit) any = true;
      });
      gEl.classList.toggle('hidden', !any);
    });
  });

  // ---- Mobile nav ----
  const menuBtn = document.getElementById('menu-btn');
  menuBtn.addEventListener('click', () => document.body.classList.toggle('nav-open'));

  function escapeHtml(s) {
    return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  // ---- Rendering ----
  function setActive(slug) {
    document.querySelectorAll('.nav-item').forEach(a =>
      a.classList.toggle('active', a.dataset.slug === slug));
  }

  function renderHome() {
    setActive(null);
    const cards = DATA.groups.map(g => {
      const links = g.items.map(it =>
        `<li><a href="#${it.slug}">${escapeHtml(it.title)}</a></li>`).join('');
      return `<div class="home-card"><h3>${escapeHtml(g.title)}</h3>
        <p class="blurb">${escapeHtml(g.blurb || '')}</p><ul>${links}</ul></div>`;
    }).join('');
    const count = Object.keys(DATA.docs).length;
    content.innerHTML = `
      <div class="home-hero">
        <h2>${escapeHtml(DATA.meta.title)}</h2>
        <p>${escapeHtml(DATA.meta.subtitle || '')}</p>
      </div>
      <div class="home-grid">${cards}</div>
      <p class="home-foot">${count} documents. ${escapeHtml(DATA.meta.footer || '')}</p>`;
    document.getElementById('main').scrollTop = 0;
  }

  function docHeader(meta) {
    const pdf = meta.hasPdf
      ? `<button class="pdf-btn" id="open-pdf">Open original PDF ↗</button>` : '';
    const badge = meta.badge ? `<span class="badge">${escapeHtml(meta.badge)}</span>` : '';
    return `<div class="doc-head">
        <h2>${escapeHtml(meta.title)} ${badge}</h2>
        <p class="desc">${escapeHtml(meta.desc || '')}</p>
        <div class="meta-row"><span class="path">${escapeHtml(meta.file)}</span>${pdf}</div>
      </div>`;
  }

  async function renderDoc(slug) {
    const entry = index[slug];
    const doc = DATA.docs[slug];
    if (!entry || !doc) { renderHome(); return; }
    setActive(slug);
    document.body.classList.remove('nav-open');
    document.getElementById('main').scrollTop = 0;

    if (doc.kind === 'markdown') {
      const body = el('div', { class: 'md' });
      body.innerHTML = marked.parse(doc.content);
      content.innerHTML = docHeader(entry.meta);
      content.appendChild(body);
      rewriteLibraryLinks(body, entry.meta.file);
      await postProcess(body);
    } else {
      content.innerHTML = docHeader(entry.meta) +
        `<p class="frame-note">This document is shown in its own frame below.</p>`;
      const blob = new Blob([doc.content], { type: 'text/html' });
      const frame = el('iframe', { class: 'doc-frame', src: URL.createObjectURL(blob) });
      content.appendChild(frame);
    }

    if (doc.pdf) {
      const btn = document.getElementById('open-pdf');
      if (btn) btn.addEventListener('click', () => openPdf(doc));
    }
  }

  function openPdf(doc) {
    const bytes = Uint8Array.from(atob(doc.pdf), c => c.charCodeAt(0));
    const url = URL.createObjectURL(new Blob([bytes], { type: 'application/pdf' }));
    window.open(url, '_blank');
  }

  function normalizePath(path) {
    const parts = [];
    path.split('/').forEach(part => {
      if (!part || part === '.') return;
      if (part === '..') parts.pop();
      else parts.push(part);
    });
    return parts.join('/');
  }

  function rewriteLibraryLinks(container, sourceFile) {
    const base = sourceFile.split('/').slice(0, -1).join('/');
    container.querySelectorAll('a[href]').forEach(anchor => {
      const href = anchor.getAttribute('href');
      const external = ['#', '/', 'http:', 'https:', 'data:', 'mailto:', 'tel:'];
      if (!href || external.some(prefix => href.startsWith(prefix))) return;
      const rawPath = href.split('#', 1)[0].split('?', 1)[0];
      const target = normalizePath(`${base}/${rawPath}`);
      const slug = fileIndex[target];
      if (slug) anchor.setAttribute('href', `#${slug}`);
    });
  }

  async function postProcess(container) {
    // Convert ```mermaid code blocks into mermaid nodes.
    const mNodes = [];
    container.querySelectorAll('pre > code.language-mermaid').forEach(code => {
      const pre = code.parentElement;
      const div = el('div', { class: 'mermaid' });
      div.textContent = code.textContent;
      pre.replaceWith(div);
      mNodes.push(div);
    });
    // Highlight remaining code blocks.
    container.querySelectorAll('pre code').forEach(code => {
      try { hljs.highlightElement(code); } catch (e) {}
    });
    // Render mermaid (online) or fail loud (offline).
    if (mNodes.length) {
      const mermaid = await window.__mermaidReady;
      if (mermaid) {
        try { await mermaid.run({ nodes: mNodes }); }
        catch (e) { mNodes.forEach(n => failDiagram(n)); }
      } else {
        mNodes.forEach(n => failDiagram(n));
      }
    }
  }

  function failDiagram(node) {
    const src = node.textContent;
    node.className = 'mermaid-error';
    node.innerHTML = 'Diagram needs an internet connection to render. ' +
      'Source:<br><code></code>';
    node.querySelector('code').textContent = src;
  }

  // ---- Routing ----
  function route() {
    const slug = location.hash.replace(/^#/, '');
    if (slug && index[slug]) renderDoc(slug); else renderHome();
  }
  window.addEventListener('hashchange', route);
  route();
})();
</script>
</body>
</html>
"""


if __name__ == "__main__":
    build()
