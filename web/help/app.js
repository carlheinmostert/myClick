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
  let glossaryById = null;
  let conceptIconById = null;
  let activePopup = null;

  function mountBuildLabel(buildId) {
    const id = String(buildId || "").trim();
    if (!id) return;
    window.__HELP_BUILD__ = id;
    let label = document.getElementById("help-build-label");
    if (!label) {
      label = document.createElement("div");
      label.id = "help-build-label";
      label.className = "help-build-label";
      label.setAttribute("aria-hidden", "true");
      document.body.appendChild(label);
    }
    label.textContent = "Help build · " + id;
  }

  function ensureBuildLabel() {
    if (window.__HELP_BUILD__) {
      mountBuildLabel(window.__HELP_BUILD__);
      return;
    }
    fetch("build-id.txt", { cache: "no-store" })
      .then(function (res) {
        if (!res.ok) throw new Error("missing build id");
        return res.text();
      })
      .then(function (text) {
        mountBuildLabel(text);
      })
      .catch(function () {
        /* build-id is generated on serve/build; absence is non-fatal */
      });
  }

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
          indexGlossary(packCache);
          indexConceptIcons(packCache);
          return packCache;
        }
        packCache = await fetchJson(cand);
        packCache._meta = { version: packCache.version, url: cand };
        packCache._base = cand.replace(/[^/]+$/, "");
        indexGlossary(packCache);
        indexConceptIcons(packCache);
        return packCache;
      } catch (_) {
        /* try next */
      }
    }
    throw new Error("Could not load Help pack. Run: python3 scripts/build_pack.py");
  }

  function indexGlossary(pack) {
    glossaryById = {};
    (pack.glossary || []).forEach(function (t) {
      glossaryById[t.id] = t;
    });
  }

  function indexConceptIcons(pack) {
    conceptIconById = {};
    (pack.conceptIcons || []).forEach(function (icon) {
      conceptIconById[icon.id] = icon;
    });
    if (document.getElementById("help-concept-icon-sprite")) return;
    const host = document.createElement("div");
    host.id = "help-concept-icon-sprite";
    host.hidden = true;
    host.setAttribute("aria-hidden", "true");
    (pack.iconAssets || []).forEach(function (asset) {
      if (asset.mediaType === "image/svg+xml" && asset.svg) {
        host.insertAdjacentHTML("beforeend", asset.svg);
      }
    });
    document.body.appendChild(host);
  }

  function conceptIconElement(iconId, className) {
    const icon = conceptIconById && conceptIconById[iconId];
    if (!icon || !icon.webAsset) return null;
    const symbolId = icon.webAsset.split("#")[1];
    if (!symbolId) return null;
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", className || "concept-icon");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("role", "img");
    svg.setAttribute("aria-label", icon.accessibleLabel);
    if (icon.reviewBlockId) {
      svg.setAttribute("data-help-block-id", icon.reviewBlockId);
      svg.setAttribute("data-help-content-hash", icon.contentHash || "");
      svg.setAttribute("data-help-media-identity", "concept-icon:" + icon.id);
    }
    const use = document.createElementNS("http://www.w3.org/2000/svg", "use");
    use.setAttribute("href", "#" + symbolId);
    svg.appendChild(use);
    return svg;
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

  function articleById(pack, id) {
    return (pack.articles || []).find((a) => a.id === id);
  }

  function diagramById(pack, id) {
    return (pack.diagrams || []).find((d) => d.id === id);
  }

  function pageKind() {
    const path = location.pathname;
    if (/atom\.html$/.test(path) || /\/atom\/?$/.test(path)) return "atom";
    if (/hub\.html$/.test(path) || /\/hub\/?$/.test(path)) return "hub";
    if (/article\.html$/.test(path) || /\/article\/?$/.test(path)) return "article";
    return "index";
  }

  function currentOriginToken() {
    const kind = pageKind();
    const id = qs("id");
    if (kind === "atom" && id) return "atom:" + id;
    if (kind === "hub" && id) return "hub:" + id;
    if (kind === "article" && id) return "article:" + id;
    return "index";
  }

  function parseOrigin(token) {
    if (!token || token === "index") return { kind: "index" };
    const i = token.indexOf(":");
    if (i < 0) return { kind: "index" };
    return { kind: token.slice(0, i), id: token.slice(i + 1) };
  }

  function hrefForOrigin(token) {
    const o = parseOrigin(token);
    if (o.kind === "atom" && o.id) return "atom.html?id=" + encodeURIComponent(o.id);
    if (o.kind === "hub" && o.id) {
      return "hub.html?id=" + encodeURIComponent(o.id);
    }
    if (o.kind === "article" && o.id) {
      return "article.html?id=" + encodeURIComponent(o.id);
    }
    return "index.html";
  }

  function labelForOrigin(pack, token) {
    const o = parseOrigin(token);
    if (o.kind === "atom" && o.id) {
      const a = atomById(pack, o.id);
      return a ? a.title : o.id;
    }
    if (o.kind === "hub" && o.id) {
      const h = hubById(pack, o.id);
      return h ? h.title : o.id;
    }
    if (o.kind === "article" && o.id) {
      const art = articleById(pack, o.id);
      return art ? art.title : o.id;
    }
    return "Help home";
  }

  function originQuery() {
    return "from=" + encodeURIComponent(currentOriginToken());
  }

  function explicitParentContext() {
    const article = qs("article");
    if (article) return { kind: "article", id: article };
    const hub = qs("hub");
    if (hub) return { kind: "hub", id: hub };
    const from = qs("from");
    if (from) {
      const origin = parseOrigin(from);
      if (origin.kind === "article" && origin.id) {
        return { kind: "article", id: origin.id };
      }
      if (origin.kind === "hub" && origin.id) {
        return { kind: "hub", id: origin.id };
      }
    }
    return null;
  }

  function resolveParentContext(pack, atom) {
    const explicit = explicitParentContext();
    if (explicit) {
      if (explicit.kind === "hub" && hubById(pack, explicit.id)) return explicit;
      if (explicit.kind === "article" && articleById(pack, explicit.id)) {
        return explicit;
      }
    }
    const primaryHub = atom && atom.hubs && atom.hubs[0];
    if (primaryHub && hubById(pack, primaryHub)) {
      return { kind: "hub", id: primaryHub };
    }
    return null;
  }

  function parentAtomIds(pack, parent) {
    if (!parent) return [];
    if (parent.kind === "hub") {
      const hub = hubById(pack, parent.id);
      return (hub && hub.atomIds) || [];
    }
    const art = articleById(pack, parent.id);
    return (art && art.atomIds) || [];
  }

  function parentLabel(pack, parent) {
    if (!parent) return "";
    if (parent.kind === "hub") {
      const hub = hubById(pack, parent.id);
      return hub ? hub.title : parent.id;
    }
    const art = articleById(pack, parent.id);
    return art ? art.title : parent.id;
  }

  function parentEntryHref(pack, parent) {
    if (!parent) return "index.html";
    const ids = parentAtomIds(pack, parent);
    if (!ids.length) {
      return parent.kind === "article"
        ? "article.html?id=" + encodeURIComponent(parent.id)
        : "hub.html?id=" + encodeURIComponent(parent.id);
    }
    return atomHrefInContext(ids[0], parent);
  }

  function atomHrefInContext(id, parent) {
    let href = "atom.html?id=" + encodeURIComponent(id);
    if (parent && parent.kind === "article") {
      href += "&article=" + encodeURIComponent(parent.id);
    } else if (parent && parent.kind === "hub") {
      href += "&hub=" + encodeURIComponent(parent.id);
    }
    return href;
  }

  function atomHref(id, withOrigin) {
    const parent = explicitParentContext();
    if (parent) return atomHrefInContext(id, parent);
    let href = "atom.html?id=" + encodeURIComponent(id);
    if (withOrigin) href += "&" + originQuery();
    return href;
  }

  function preserveQueryExcept(keysToReplace) {
    const params = new URLSearchParams(location.search);
    Object.keys(keysToReplace || {}).forEach(function (key) {
      const value = keysToReplace[key];
      if (value == null || value === "") params.delete(key);
      else params.set(key, value);
    });
    const query = params.toString();
    return query ? "?" + query : "";
  }

  function redirectToAtomInContext(atomId, parent) {
    const replace = { id: atomId, hub: "", article: "" };
    if (parent.kind === "hub") replace.hub = parent.id;
    else replace.article = parent.id;
    const query = preserveQueryExcept(replace);
    location.replace("atom.html" + query + location.hash);
  }

  function setBreadcrumb(pack, crumbs) {
    const nav = document.querySelector(".help-nav");
    if (!nav) return;
    nav.innerHTML = "";
    crumbs.forEach(function (c, i) {
      if (i > 0) {
        const sep = document.createElement("span");
        sep.className = "help-nav-sep";
        sep.setAttribute("aria-hidden", "true");
        sep.textContent = "/";
        nav.appendChild(sep);
      }
      if (c.href && i < crumbs.length - 1) {
        const a = document.createElement("a");
        a.href = c.href;
        a.textContent = c.label;
        nav.appendChild(a);
      } else {
        const span = document.createElement("span");
        span.className = "help-nav-current";
        span.textContent = c.label;
        if (i === crumbs.length - 1) span.setAttribute("aria-current", "page");
        nav.appendChild(span);
      }
    });
  }

  function setOutlineDrawer(open) {
    const drawer = document.getElementById("outline-drawer");
    const backdrop = document.getElementById("outline-drawer-backdrop");
    const toggle = document.getElementById("outline-toggle");
    if (!drawer || !backdrop) return;
    drawer.classList.toggle("is-open", open);
    backdrop.classList.toggle("is-open", open);
    backdrop.hidden = !open;
    drawer.setAttribute("aria-hidden", open ? "false" : "true");
    if (toggle) toggle.setAttribute("aria-expanded", open ? "true" : "false");
  }

  function renderOutlineList(pack, parent, activeId, target) {
    if (!target || !parent) return;
    const ids = parentAtomIds(pack, parent);
    const activeIdx = ids.indexOf(activeId);
    const isPath = parent.kind === "article";
    const list = document.createElement("ul");
    list.className = "help-outline";
    ids.forEach(function (aid, i) {
      const atom = atomById(pack, aid);
      const li = document.createElement("li");
      const a = document.createElement("a");
      a.href = atomHrefInContext(aid, parent);
      a.dataset.atomId = aid;
      if (aid === activeId) a.classList.add("is-active");
      if (isPath && activeIdx >= 0 && i < activeIdx) a.classList.add("is-done");
      if (isPath) {
        const step = document.createElement("span");
        step.className = "step";
        step.textContent = i + 1 + ".";
        a.appendChild(step);
      }
      a.appendChild(document.createTextNode(atom ? atom.title : aid));
      li.appendChild(a);
      list.appendChild(li);
    });
    target.textContent = "";
    target.appendChild(list);
  }

  function mountOutlineChrome(pack, parent, activeId) {
    const shell = document.getElementById("help-shell");
    const body = document.getElementById("help-body");
    const rail = document.getElementById("outline-rail");
    const toggle = document.getElementById("outline-toggle");
    const drawer = document.getElementById("outline-drawer");
    const drawerBody = document.getElementById("outline-drawer-body");
    const drawerTitle = document.getElementById("outline-drawer-title");
    const backdrop = document.getElementById("outline-drawer-backdrop");
    const closeBtn = document.getElementById("outline-drawer-close");

    if (!parent || !rail || !body) {
      if (shell) shell.classList.remove("has-outline", "is-path");
      if (body) body.classList.remove("has-outline", "is-path");
      if (rail) rail.hidden = true;
      if (toggle) toggle.hidden = true;
      setOutlineDrawer(false);
      return null;
    }

    const isPath = parent.kind === "article";
    const inLabel = isPath ? "In this path" : "In this hub";
    const ids = parentAtomIds(pack, parent);
    const activeIdx = ids.indexOf(activeId);

    if (shell) {
      shell.classList.add("has-outline");
      shell.classList.toggle("is-path", isPath);
    }
    body.classList.add("has-outline");
    body.classList.toggle("is-path", isPath);
    rail.hidden = false;
    rail.textContent = "";

    const label = document.createElement("p");
    label.className = "help-rail-label";
    label.textContent = inLabel;
    rail.appendChild(label);

    const title = document.createElement("h2");
    title.className = "help-rail-title";
    title.textContent = parentLabel(pack, parent);
    rail.appendChild(title);

    if (isPath && activeIdx >= 0) {
      const progress = document.createElement("div");
      progress.className = "help-rail-progress";
      progress.innerHTML =
        "Step <span>" +
        (activeIdx + 1) +
        "</span> of <span>" +
        ids.length +
        "</span>" +
        '<div class="help-progress-track"><div class="help-progress-fill" style="width:' +
        ((activeIdx + 1) / ids.length) * 100 +
        '%"></div></div>';
      rail.appendChild(progress);
    }

    const railListHost = document.createElement("div");
    rail.appendChild(railListHost);
    renderOutlineList(pack, parent, activeId, railListHost);

    if (toggle) {
      toggle.hidden = false;
      toggle.textContent = inLabel;
    }
    if (drawerTitle) drawerTitle.textContent = inLabel;
    if (drawerBody) {
      drawerBody.textContent = "";
      const drawerLabel = document.createElement("p");
      drawerLabel.className = "help-rail-label";
      drawerLabel.textContent = parentLabel(pack, parent);
      drawerBody.appendChild(drawerLabel);
      const drawerListHost = document.createElement("div");
      drawerBody.appendChild(drawerListHost);
      renderOutlineList(pack, parent, activeId, drawerListHost);
    }

    if (toggle && !toggle.dataset.bound) {
      toggle.dataset.bound = "1";
      toggle.addEventListener("click", function () {
        const open = !drawer.classList.contains("is-open");
        setOutlineDrawer(open);
      });
    }
    if (closeBtn && !closeBtn.dataset.bound) {
      closeBtn.dataset.bound = "1";
      closeBtn.addEventListener("click", function () {
        setOutlineDrawer(false);
      });
    }
    if (backdrop && !backdrop.dataset.bound) {
      backdrop.dataset.bound = "1";
      backdrop.addEventListener("click", function () {
        setOutlineDrawer(false);
      });
    }

    return parent;
  }

  function closeGlossaryPopup() {
    if (activePopup) {
      activePopup.remove();
      activePopup = null;
    }
    document.querySelectorAll(".glossary-term.is-open").forEach(function (el) {
      el.classList.remove("is-open");
      el.setAttribute("aria-expanded", "false");
    });
  }

  function normalizeGlossaryLabel(value) {
    return String(value || "").replace(/\s+/g, " ").trim();
  }

  function resolveGlossaryLabel(termEl, term) {
    if (!termEl || !term) return "";
    const existing = normalizeGlossaryLabel(termEl.getAttribute("data-glossary-label"));
    if (existing) return existing;

    const directText = Array.prototype.filter
      .call(termEl.childNodes || [], function (node) {
        return node.nodeType === 3;
      })
      .map(function (node) {
        return node.nodeValue || "";
      })
      .join("");
    const candidate = normalizeGlossaryLabel(directText);
    if (!candidate) return "";

    const candidateFolded = candidate.toLocaleLowerCase();
    const matchesForm = (term.forms || []).some(function (form) {
      return normalizeGlossaryLabel(form).toLocaleLowerCase() === candidateFolded;
    });
    return matchesForm ? candidate : "";
  }

  function openGlossaryPopup(termEl, term) {
    const label = normalizeGlossaryLabel(
      termEl && termEl.getAttribute("data-glossary-label")
    );
    if (!termEl || !term || !label) return;

    closeGlossaryPopup();
    termEl.classList.add("is-open");
    termEl.setAttribute("aria-expanded", "true");

    const pop = document.createElement("div");
    pop.className = "glossary-popup";
    pop.setAttribute("role", "dialog");
    pop.setAttribute("aria-label", label + " definition");

    const title = document.createElement("p");
    title.className = "glossary-popup-term";
    const popupIcon = conceptIconElement(term.iconId, "concept-icon concept-icon-popup");
    if (popupIcon) title.appendChild(popupIcon);
    title.appendChild(document.createTextNode(label));
    pop.appendChild(title);

    const def = document.createElement("p");
    def.className = "glossary-popup-def";
    def.textContent = term.definition;
    pop.appendChild(def);

    // A coined term is OUR word for a surface the app does not label. Say so, or a
    // reader goes looking on screen for a control by a name that is not there.
    if (term.coined) {
      const note = document.createElement("p");
      note.className = "glossary-popup-coined";
      note.textContent = "Our word for this. The app does not label it on screen.";
      pop.appendChild(note);
    }

    if (term.atomId) {
      const link = document.createElement("a");
      link.className = "glossary-popup-link";
      link.href = atomHref(term.atomId, true);
      link.textContent = "Read more";
      pop.appendChild(link);
    } else if (term.articleId) {
      const link = document.createElement("a");
      link.className = "glossary-popup-link";
      link.href =
        "article.html?id=" +
        encodeURIComponent(term.articleId) +
        "&" +
        originQuery();
      link.textContent = "Read more";
      pop.appendChild(link);
    }

    document.body.appendChild(pop);
    activePopup = pop;

    const rect = termEl.getBoundingClientRect();
    const pad = 8;
    let top = rect.bottom + window.scrollY + pad;
    let left = rect.left + window.scrollX;
    pop.style.left = "0px";
    pop.style.top = "0px";
    const pw = pop.offsetWidth;
    const ph = pop.offsetHeight;
    const maxLeft = window.scrollX + document.documentElement.clientWidth - pw - pad;
    left = Math.max(window.scrollX + pad, Math.min(left, maxLeft));
    if (rect.bottom + ph + pad > window.innerHeight && rect.top > ph + pad) {
      top = rect.top + window.scrollY - ph - pad;
    }
    pop.style.left = left + "px";
    pop.style.top = top + "px";
  }

  function bindGlossary(root) {
    if (!root || !glossaryById) return;
    root.querySelectorAll(".glossary-term").forEach(function (el) {
      if (el.dataset.bound === "1") return;
      const id = el.getAttribute("data-glossary-id");
      const term = glossaryById[id];
      const label = resolveGlossaryLabel(el, term);
      if (!term || !label) {
        el.removeAttribute("role");
        el.removeAttribute("tabindex");
        el.removeAttribute("aria-expanded");
        el.removeAttribute("aria-label");
        return;
      }
      el.setAttribute("data-glossary-label", label);
      el.dataset.bound = "1";
      el.setAttribute("aria-expanded", "false");
      el.setAttribute("aria-label", label + " definition");
      const iconId = el.getAttribute("data-icon-id");
      if (iconId && !el.querySelector(".concept-icon")) {
        const icon = conceptIconElement(iconId, "concept-icon concept-icon-inline");
        if (icon) el.insertBefore(icon, el.firstChild);
      }
      el.addEventListener("click", function (ev) {
        ev.preventDefault();
        ev.stopPropagation();
        if (el.classList.contains("is-open")) {
          closeGlossaryPopup();
          return;
        }
        openGlossaryPopup(el, term);
      });
      el.addEventListener("keydown", function (ev) {
        if (ev.key === "Enter" || ev.key === " ") {
          ev.preventDefault();
          el.click();
        }
      });
    });
  }

  document.addEventListener("click", function (ev) {
    if (!activePopup) return;
    if (activePopup.contains(ev.target)) return;
    if (ev.target.closest && ev.target.closest(".glossary-term")) return;
    closeGlossaryPopup();
  });

  document.addEventListener("keydown", function (ev) {
    if (ev.key === "Escape") closeGlossaryPopup();
  });

  function sanitizeSvgMarkup(svgText) {
    const template = document.createElement("template");
    template.innerHTML = String(svgText || "").trim();
    const svg = template.content.querySelector("svg");
    if (!svg) return null;
    const banned = new Set([
      "SCRIPT", "FOREIGNOBJECT", "IFRAME", "OBJECT", "EMBED",
    ]);
    Array.from(svg.querySelectorAll("*")).forEach(function (node) {
      if (banned.has(node.tagName)) {
        node.remove();
        return;
      }
      Array.from(node.attributes).forEach(function (attribute) {
        const name = attribute.name.toLowerCase();
        const value = String(attribute.value || "");
        if (name.startsWith("on") || /javascript:/i.test(value)) {
          node.removeAttribute(attribute.name);
          return;
        }
        if ((name === "href" || name === "xlink:href") && value && value.charAt(0) !== "#") {
          node.removeAttribute(attribute.name);
        }
      });
    });
    Array.from(svg.attributes).forEach(function (attribute) {
      const name = attribute.name.toLowerCase();
      if (name.startsWith("on") || /javascript:/i.test(attribute.value || "")) {
        svg.removeAttribute(attribute.name);
      }
    });
    return svg;
  }

  function renderDiagramSnapshot(diagram, options) {
    if (!diagram || !diagram.id) return document.createDocumentFragment();
    const opts = options || {};
    // Figure owns the review block id so the HTML caption is inside the
    // annotatable host. SVG whiteboard labels stay visual-only (not selectable).
    const figure = document.createElement("figure");
    figure.className = "diagram-figure";
    figure.setAttribute("role", "group");
    figure.setAttribute("aria-label", diagram.alt || diagram.id);
    figure.setAttribute("data-help-block-id", diagram.reviewBlockId || "");
    figure.setAttribute("data-help-content-hash", diagram.contentHash || "");
    figure.setAttribute("data-help-media-identity", "diagram:" + diagram.id);
    const captionText =
      diagram.alt || "Interactive diagram — tap a region for a related topic.";
    figure.setAttribute("data-review-snapshot", captionText);
    const wrap = document.createElement("div");
    wrap.className = "diagram-wrap";
    const svg = sanitizeSvgMarkup(diagram.svg);
    if (svg) wrap.appendChild(svg);
    (diagram.hotspots || []).forEach(function (hs) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "diagram-hotspot";
      btn.style.left = hs.x * 100 + "%";
      btn.style.top = hs.y * 100 + "%";
      btn.style.width = hs.w * 100 + "%";
      btn.style.height = hs.h * 100 + "%";
      btn.title = hs.label || hs.atomId;
      btn.setAttribute("aria-label", (hs.label || "Open") + ": " + hs.atomId);
      btn.addEventListener("click", function () {
        if (typeof opts.onHotspot === "function") {
          opts.onHotspot(hs);
          return;
        }
        location.href = atomHref(hs.atomId, true);
      });
      wrap.appendChild(btn);
    });
    const cap = document.createElement("figcaption");
    cap.className = "diagram-caption";
    cap.setAttribute("data-help-media-caption", "1");
    cap.textContent = captionText;
    figure.appendChild(wrap);
    figure.appendChild(cap);
    return figure;
  }

  function renderDiagram(pack, diagramId) {
    const d = diagramById(pack, diagramId);
    if (!d) return document.createDocumentFragment();
    return renderDiagramSnapshot(d);
  }

  async function mountIndex() {
    const pack = await loadPack();
    const grid = document.getElementById("hub-grid");
    const alist = document.getElementById("article-list");
    const label = document.getElementById("pack-label");
    const panelLabel = document.getElementById("panel-label");
    const tabHubs = document.getElementById("tab-hubs");
    const tabPaths = document.getElementById("tab-paths");
    if (label) {
      label.textContent =
        "v" +
        pack.version +
        (pack._meta && pack._meta.sha256
          ? " · " + pack._meta.sha256.slice(0, 12)
          : "");
    }

    function setBrowseMode(mode) {
      const hubsOn = mode === "hubs";
      if (tabHubs) tabHubs.setAttribute("aria-pressed", hubsOn ? "true" : "false");
      if (tabPaths) tabPaths.setAttribute("aria-pressed", hubsOn ? "false" : "true");
      if (grid) grid.hidden = !hubsOn;
      if (alist) alist.hidden = hubsOn;
      if (panelLabel) {
        panelLabel.textContent = hubsOn ? "Browse by hub" : "Reading paths";
      }
      try {
        const url = new URL(location.href);
        if (hubsOn) {
          url.searchParams.delete("mode");
          if (url.hash === "#paths") url.hash = "";
        } else {
          url.searchParams.set("mode", "paths");
        }
        history.replaceState(null, "", url.pathname + url.search + url.hash);
      } catch (_) {
        /* ignore */
      }
    }

    if (grid) {
      grid.textContent = "";
      (pack.hubs || []).forEach(function (hub, i) {
        const first = (hub.atomIds || [])[0];
        const li = document.createElement("li");
        const a = document.createElement("a");
        a.className = "hub-tile";
        a.dataset.hubId = hub.id;
        a.href = first
          ? atomHrefInContext(first, { kind: "hub", id: hub.id })
          : "hub.html?id=" + encodeURIComponent(hub.id);
        a.innerHTML =
          '<span class="order">' +
          (i + 1) +
          " / " +
          pack.hubs.length +
          "</span>" +
          "<h2>" +
          escapeHtml(hub.title) +
          "</h2>" +
          "<p>" +
          escapeHtml(
            stripTags(hub.introHtml || hub.introMarkdown || "").slice(0, 160)
          ) +
          "</p>" +
          '<span class="meta">Open hub →</span>';
        li.appendChild(a);
        grid.appendChild(li);
      });
    }

    if (alist) {
      alist.textContent = "";
      (pack.articles || []).forEach(function (art) {
        const first = (art.atomIds || [])[0];
        const steps = (art.atomIds || []).length;
        const li = document.createElement("li");
        const a = document.createElement("a");
        a.className = "hub-tile path-tile";
        a.dataset.articleId = art.id;
        a.href = first
          ? atomHrefInContext(first, { kind: "article", id: art.id })
          : "article.html?id=" + encodeURIComponent(art.id);
        a.innerHTML =
          '<span class="order">Reading path</span>' +
          "<h2>" +
          escapeHtml(art.title) +
          "</h2>" +
          "<p>" +
          escapeHtml(art.summary || "") +
          "</p>" +
          '<span class="steps">' +
          steps +
          " steps · ordered</span>" +
          '<span class="meta">Start path →</span>';
        li.appendChild(a);
        alist.appendChild(li);
      });
    }

    if (tabHubs && !tabHubs.dataset.bound) {
      tabHubs.dataset.bound = "1";
      tabHubs.addEventListener("click", function () {
        setBrowseMode("hubs");
      });
    }
    if (tabPaths && !tabPaths.dataset.bound) {
      tabPaths.dataset.bound = "1";
      tabPaths.addEventListener("click", function () {
        setBrowseMode("paths");
      });
    }

    const params = new URLSearchParams(location.search);
    const hash = (location.hash || "").replace(/^#/, "");
    if (params.get("mode") === "paths" || hash === "paths" || hash === "articles") {
      setBrowseMode("paths");
    } else {
      setBrowseMode("hubs");
    }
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
    const first = (hub.atomIds || [])[0];
    if (first) {
      redirectToAtomInContext(first, { kind: "hub", id: hub.id });
      return;
    }
    document.title = hub.title + " — myClick Help";
    setBreadcrumb(pack, [
      { label: "Help", href: "index.html" },
      { label: hub.title },
    ]);
    main.innerHTML =
      "<h1>" +
      escapeHtml(hub.title) +
      "</h1>" +
      '<div class="help-prose">' +
      (hub.introHtml || "") +
      "</div>" +
      "<p>This hub has no topics yet.</p>";
    bindGlossary(main);
  }

  function applyReferenceLayout(prose) {
    if (!prose || prose.dataset.refApplied) return;
    var kids = Array.prototype.slice.call(prose.children);
    var firstH2 = -1;
    for (var k = 0; k < kids.length; k++) {
      if (kids[k].tagName === "H2") { firstH2 = k; break; }
    }
    if (firstH2 < 0) return;
    prose.dataset.refApplied = "1";
    prose.classList.add("ref-layout");
    var groups = [];
    var cur = null;
    kids.slice(firstH2).forEach(function (el) {
      if (el.tagName === "H2") { cur = { head: el, body: [] }; groups.push(cur); }
      else if (cur) { cur.body.push(el); }
    });
    var index = document.createElement("div");
    index.className = "ref-index";
    var acc = document.createElement("div");
    acc.className = "ref-acc";
    var CHEV = '<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6"/></svg>';
    groups.forEach(function (g, i) {
      var section = document.createElement("section");
      section.className = "ref-item" + (i > 0 ? " ref-collapsed" : "");
      var head = document.createElement("button");
      head.className = "ref-head";
      head.type = "button";
      head.setAttribute("aria-expanded", i === 0 ? "true" : "false");
      head.appendChild(g.head);
      var chev = document.createElement("span");
      chev.className = "ref-chev";
      chev.innerHTML = CHEV;
      head.appendChild(chev);
      var body = document.createElement("div");
      body.className = "ref-body";
      g.body.forEach(function (el) { body.appendChild(el); });
      section.appendChild(head);
      section.appendChild(body);
      acc.appendChild(section);
      head.addEventListener("click", function () {
        var collapsed = section.classList.toggle("ref-collapsed");
        head.setAttribute("aria-expanded", collapsed ? "false" : "true");
      });
      var chip = document.createElement("button");
      chip.className = "ref-chip";
      chip.type = "button";
      var m = g.head.textContent.match(/^\s*(\d+)/);
      chip.textContent = m ? m[1] : String(i + 1);
      chip.setAttribute("aria-label", "Jump to " + g.head.textContent.trim());
      chip.addEventListener("click", function () {
        section.classList.remove("ref-collapsed");
        head.setAttribute("aria-expanded", "true");
        section.scrollIntoView({ behavior: "smooth", block: "start" });
      });
      index.appendChild(chip);
    });
    prose.appendChild(index);
    prose.appendChild(acc);
  }

  async function mountAtom() {
    const pack = await loadPack();
    const id = qs("id");
    const atom = atomById(pack, id);
    const main = document.getElementById("main");
    if (!atom) {
      const reviewItem = qs("review") === "1" && /^\d+$/.test(qs("issue") || "");
      mountOutlineChrome(pack, null, null);
      main.innerHTML = reviewItem
        ? '<p class="review-comparison-loading" role="status">Loading review topic…</p>'
        : '<p>Topic not found. <a href="index.html">Back to Help</a></p>';
      return;
    }
    document.title = atom.title + " — myClick Help";

    const parent = resolveParentContext(pack, atom);
    const from = qs("from");
    const crumbs = [{ label: "Help", href: "index.html" }];
    if (parent) {
      crumbs.push({
        label: parentLabel(pack, parent),
        href: parentEntryHref(pack, parent),
      });
    } else if (from && from !== "index" && from !== "atom:" + id) {
      crumbs.push({
        label: labelForOrigin(pack, from),
        href: hrefForOrigin(from),
      });
    }
    crumbs.push({ label: atom.title });
    setBreadcrumb(pack, crumbs);
    mountOutlineChrome(pack, parent, id);

    let backHtml = "";
    if (!parent && from && from !== "atom:" + id) {
      const backLabel =
        parseOrigin(from).kind === "atom" && atomById(pack, parseOrigin(from).id)
          ? "Back to diagram topic"
          : "Back to " + labelForOrigin(pack, from);
      backHtml =
        '<p class="help-back"><a href="' +
        hrefForOrigin(from) +
        '" id="back-origin">' +
        escapeHtml(backLabel) +
        "</a></p>";
    }

    let pathNavHtml = "";
    if (parent && parent.kind === "article") {
      const ids = parentAtomIds(pack, parent);
      const idx = ids.indexOf(id);
      if (idx >= 0) {
        const prevId = idx > 0 ? ids[idx - 1] : null;
        const nextId = idx < ids.length - 1 ? ids[idx + 1] : null;
        pathNavHtml =
          '<div class="help-path-nav">' +
          (prevId
            ? '<a class="help-path-nav-btn" href="' +
              atomHrefInContext(prevId, parent) +
              '">Previous</a>'
            : '<span class="help-path-nav-btn is-disabled">Previous</span>') +
          (nextId
            ? '<a class="help-path-nav-btn is-accent" href="' +
              atomHrefInContext(nextId, parent) +
              '">Next step</a>'
            : '<span class="help-path-nav-btn is-disabled">Next step</span>') +
          "</div>";
      }
    }

    main.innerHTML =
      backHtml +
      "<h1>" +
      escapeHtml(atom.title) +
      "</h1>" +
      '<p class="help-summary">' +
      escapeHtml(atom.summary || "") +
      "</p>" +
      '<div class="meta-row" id="meta"></div>' +
      '<div id="diagram-slot"></div>' +
      '<div class="help-prose">' +
      (atom.bodyHtml || "") +
      "</div>" +
      pathNavHtml;

    if (atom.layout === "reference" && qs("review") !== "1") {
      applyReferenceLayout(main.querySelector(".help-prose"));
    }

    const meta = document.getElementById("meta");
    (atom.hubs || []).forEach(function (h) {
      const s = document.createElement("span");
      s.textContent = h;
      meta.appendChild(s);
    });
    if (atom.diagram) {
      const slot = document.getElementById("diagram-slot");
      slot.appendChild(renderDiagram(pack, atom.diagram));
    }

    const back = document.getElementById("back-origin");
    if (back && from) {
      back.addEventListener("click", function (ev) {
        if (window.history.length > 1 && document.referrer) {
          try {
            const ref = new URL(document.referrer);
            if (ref.origin === location.origin) {
              ev.preventDefault();
              history.back();
            }
          } catch (_) {
            /* fall through to href */
          }
        }
      });
    }

    bindGlossary(main);
  }

  async function mountArticle() {
    const pack = await loadPack();
    const id = qs("id");
    const art = articleById(pack, id);
    const main = document.getElementById("main");
    if (!art) {
      main.innerHTML = "<p>Article not found.</p>";
      return;
    }
    const first = (art.atomIds || [])[0];
    if (first) {
      redirectToAtomInContext(first, { kind: "article", id: art.id });
      return;
    }
    document.title = art.title + " — myClick Help";
    setBreadcrumb(pack, [
      { label: "Help", href: "index.html" },
      { label: art.title },
    ]);
    main.innerHTML =
      "<h1>" +
      escapeHtml(art.title) +
      "</h1>" +
      '<p class="help-summary">' +
      escapeHtml(art.summary || "") +
      "</p>" +
      "<p>This reading path has no topics yet.</p>";
    bindGlossary(main);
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

  function announceMounted(pack) {
    document.dispatchEvent(
      new CustomEvent("help:mounted", { detail: { pack, kind: pageKind() } })
    );
  }

  function invalidatePackCache() {
    packCache = null;
  }

  window.HelpApp = {
    mountIndex,
    mountHub,
    mountAtom,
    mountArticle,
    loadPack,
    invalidatePackCache,
    renderDiagramSnapshot,
    _test: {
      bindGlossary,
      closeGlossaryPopup,
      indexGlossary,
      openGlossaryPopup,
      resolveGlossaryLabel,
      renderDiagramSnapshot,
      sanitizeSvgMarkup,
      atomHrefInContext,
      resolveParentContext,
      explicitParentContext,
      parentAtomIds,
      setOutlineDrawer,
    },
  };

  const originalMounts = {
    mountIndex,
    mountHub,
    mountAtom,
    mountArticle,
  };
  Object.keys(originalMounts).forEach(function (name) {
    window.HelpApp[name] = async function () {
      ensureBuildLabel();
      await originalMounts[name]();
      announceMounted(await loadPack());
    };
  });

  ensureBuildLabel();
})();
