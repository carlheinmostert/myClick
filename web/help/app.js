/* myClick Help shell — loads versioned pack, renders hubs/atoms/articles + diagram hotspots. */
(function () {
  "use strict";

  // Prefer absolute /help/pack on myclick.camera (URL may be /help without
  // trailing slash, which would resolve relative "pack/" to /pack/).
  const PACK_CANDIDATES = [
    "/help/pack/latest.json",
    "/help/pack/pack.json",
    "pack/latest.json",
    "pack/pack.json",
    "../dist/pack/latest.json",
    "../dist/pack/pack.json",
  ];

  let packCache = null;

  async function fetchJson(url) {
    const res = await fetch(url, { cache: "no-store" });
    if (!res.ok) throw new Error("HTTP " + res.status + " for " + url);
    return res.json();
  }

  async function loadPack() {
    if (packCache) return packCache;
    let latest = null;
    let base = "";
    for (const cand of PACK_CANDIDATES) {
      try {
        if (cand.endsWith("latest.json")) {
          latest = await fetchJson(cand);
          base = cand.replace(/latest\.json$/, "");
          const packUrl = base + (latest.url || "pack.json");
          packCache = await fetchJson(packUrl);
          packCache._meta = latest;
          packCache._base = base;
          return packCache;
        }
        packCache = await fetchJson(cand);
        packCache._meta = { version: packCache.version, url: cand };
        packCache._base = cand.replace(/[^/]+$/, "");
        return packCache;
      } catch (_) {
        /* try next */
      }
    }
    throw new Error("Could not load Help pack. Run: python3 scripts/build_pack.py");
  }

  function qs(name) {
    return new URLSearchParams(location.search).get(name);
  }

  function atomById(pack, id) {
    return (pack.atoms || []).find((a) => a.id === id);
  }

  function hubById(pack, id) {
    return (pack.hubs || []).find((h) => h.id === id);
  }

  function diagramById(pack, id) {
    return (pack.diagrams || []).find((d) => d.id === id);
  }

  function renderDiagram(pack, diagramId) {
    const d = diagramById(pack, diagramId);
    if (!d) return "";
    const wrap = document.createElement("div");
    wrap.className = "diagram-wrap";
    wrap.setAttribute("role", "group");
    wrap.setAttribute("aria-label", d.alt || diagramId);
    wrap.innerHTML = d.svg;
    const hotspots = d.hotspots || [];
    hotspots.forEach((hs) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "diagram-hotspot";
      btn.style.left = (hs.x * 100) + "%";
      btn.style.top = (hs.y * 100) + "%";
      btn.style.width = (hs.w * 100) + "%";
      btn.style.height = (hs.h * 100) + "%";
      btn.title = hs.label || hs.atomId;
      btn.setAttribute("aria-label", (hs.label || "Open") + ": " + hs.atomId);
      btn.addEventListener("click", () => {
        location.href = "atom.html?id=" + encodeURIComponent(hs.atomId);
      });
      wrap.appendChild(btn);
    });
    const cap = document.createElement("p");
    cap.className = "diagram-caption";
    cap.textContent = d.alt || "Interactive diagram — tap a region for a related topic.";
    const frag = document.createDocumentFragment();
    frag.appendChild(wrap);
    frag.appendChild(cap);
    return frag;
  }

  async function mountIndex() {
    const pack = await loadPack();
    const grid = document.getElementById("hub-grid");
    const label = document.getElementById("pack-label");
    if (label) {
      label.textContent = "v" + pack.version + (pack._meta && pack._meta.sha256 ? " · " + pack._meta.sha256.slice(0, 12) : "");
    }
    (pack.hubs || []).forEach((hub, i) => {
      const li = document.createElement("li");
      const a = document.createElement("a");
      a.className = "hub-tile";
      a.href = "hub.html?id=" + encodeURIComponent(hub.id);
      a.innerHTML =
        '<span class="order">' + (i + 1) + " / " + pack.hubs.length + "</span>" +
        "<h2>" + escapeHtml(hub.title) + "</h2>" +
        "<p>" + escapeHtml(stripTags(hub.introHtml || hub.introMarkdown || "").slice(0, 160)) + "</p>";
      li.appendChild(a);
      grid.appendChild(li);
    });
    const alist = document.getElementById("article-list");
    (pack.articles || []).forEach((art) => {
      const li = document.createElement("li");
      li.innerHTML =
        '<a href="article.html?id=' + encodeURIComponent(art.id) + '">' +
        escapeHtml(art.title) +
        '<span class="sum">' + escapeHtml(art.summary || "") + "</span></a>";
      alist.appendChild(li);
    });
  }

  async function mountHub() {
    const pack = await loadPack();
    const id = qs("id") || (pack.hubs[0] && pack.hubs[0].id);
    const hub = hubById(pack, id);
    const main = document.getElementById("main");
    if (!hub) {
      main.innerHTML = "<p>Hub not found.</p>";
      return;
    }
    document.title = hub.title + " — myClick Help";
    let html =
      "<h1>" + escapeHtml(hub.title) + "</h1>" +
      '<div class="help-prose">' + (hub.introHtml || "") + "</div>" +
      "<h2>Topics</h2><ul class=\"atom-list\">";
    (hub.atomIds || []).forEach((aid) => {
      const atom = atomById(pack, aid);
      const title = atom ? atom.title : aid;
      const sum = atom ? atom.summary : "";
      html +=
        "<li><a href=\"atom.html?id=" + encodeURIComponent(aid) + "\">" +
        escapeHtml(title) +
        '<span class="sum">' + escapeHtml(sum) + "</span></a></li>";
    });
    html += "</ul>";
    main.innerHTML = html;
  }

  async function mountAtom() {
    const pack = await loadPack();
    const id = qs("id");
    const atom = atomById(pack, id);
    const main = document.getElementById("main");
    if (!atom) {
      main.innerHTML = "<p>Topic not found. <a href=\"index.html\">Back to Help</a></p>";
      return;
    }
    document.title = atom.title + " — myClick Help";
    const hubId = (atom.hubs && atom.hubs[0]) || "";
    const hubLink = document.getElementById("hub-link");
    if (hubLink && hubId) {
      hubLink.href = "hub.html?id=" + encodeURIComponent(hubId);
      const hub = hubById(pack, hubId);
      hubLink.textContent = hub ? hub.title : "Hub";
    }
    main.innerHTML =
      "<h1>" + escapeHtml(atom.title) + "</h1>" +
      '<p class="help-summary">' + escapeHtml(atom.summary || "") + "</p>" +
      '<div class="meta-row" id="meta"></div>' +
      '<div id="diagram-slot"></div>' +
      '<div class="help-prose">' + (atom.bodyHtml || "") + "</div>";
    const meta = document.getElementById("meta");
    (atom.hubs || []).forEach((h) => {
      const s = document.createElement("span");
      s.textContent = h;
      meta.appendChild(s);
    });
    if (atom.diagram) {
      const slot = document.getElementById("diagram-slot");
      slot.appendChild(renderDiagram(pack, atom.diagram));
    }
  }

  async function mountArticle() {
    const pack = await loadPack();
    const id = qs("id");
    const art = (pack.articles || []).find((a) => a.id === id);
    const main = document.getElementById("main");
    if (!art) {
      main.innerHTML = "<p>Article not found.</p>";
      return;
    }
    document.title = art.title + " — myClick Help";
    let html =
      "<h1>" + escapeHtml(art.title) + "</h1>" +
      '<p class="help-summary">' + escapeHtml(art.summary || "") + "</p>" +
      '<div class="article-path"><h2 style="margin-top:0">Path</h2><ol>';
    (art.atomIds || []).forEach((aid) => {
      const atom = atomById(pack, aid);
      html +=
        "<li><a href=\"atom.html?id=" + encodeURIComponent(aid) + "\">" +
        escapeHtml(atom ? atom.title : aid) +
        "</a></li>";
    });
    html +=
      "</ol></div><div class=\"help-prose\">" + (art.bodyHtml || "") + "</div>";
    main.innerHTML = html;
  }

  function escapeHtml(s) {
    return String(s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function stripTags(html) {
    const d = document.createElement("div");
    d.innerHTML = html;
    return d.textContent || "";
  }

  window.HelpApp = {
    mountIndex,
    mountHub,
    mountAtom,
    mountArticle,
    loadPack,
  };
})();
