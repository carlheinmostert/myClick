(function () {
  "use strict";

  const Core = window.HelpReviewCore;
  const API = "/api/help-review";
  const state = {
    session: null,
    pack: null,
    composition: null,
    threads: [],
    baseline: null,
    enabled: false,
    drawer: null,
    lastFocus: null,
    activeThread: null,
    dashboard: null,
    rollup: null,
    toggleBadge: null,
    liveRegion: null,
    deepLinkApplied: false,
    comparison: null,
    selectionBound: false,
    pendingThreads: [],
  };

  function api(action, options) {
    const init = Object.assign({ credentials: "same-origin", cache: "no-store" }, options || {});
    const query = init.query || {};
    delete init.query;
    init.headers = Object.assign({ Accept: "application/json" }, init.headers || {});
    if (init.body && typeof init.body !== "string") {
      init.headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(init.body);
    }
    if (init.method && init.method !== "GET" && state.session && state.session.csrf) {
      init.headers["X-Help-Review-CSRF"] = state.session.csrf;
    }
    const params = new URLSearchParams(Object.assign({ action }, query));
    return fetch(API + "?" + params.toString(), init).then(async function (res) {
      const value = await res.json().catch(function () { return {}; });
      if (!res.ok) throw new Error(value.error || "Review request failed (" + res.status + ")");
      return value;
    });
  }

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function reviewUrl(href, options) {
    const url = new URL(href, location.href);
    url.searchParams.set("review", "1");
    Object.keys(options || {}).forEach(function (key) {
      if (options[key] != null && options[key] !== "") {
        url.searchParams.set(key, String(options[key]));
      }
    });
    return url.pathname.split("/").pop() + url.search + url.hash;
  }

  function alertBadge(count, label, tag) {
    const value = Core.badgeValue(count);
    const badge = el(tag || "span", "review-alert-badge", value.text);
    badge.setAttribute("aria-label", label || value.label);
    if (tag === "button") badge.type = "button";
    return badge;
  }

  function announceCount() {
    if (!state.liveRegion || !state.rollup) return;
    state.liveRegion.textContent = Core.badgeValue(state.rollup.total).label;
  }

  function compositionIdentity() {
    const params = new URLSearchParams(location.search);
    const path = location.pathname;
    if (/atom/.test(path)) return "atom:" + (params.get("id") || "");
    if (/hub/.test(path)) return "hub:" + (params.get("id") || "");
    if (/article/.test(path)) return "article:" + (params.get("id") || "");
    return "index";
  }

  function currentBlocks() {
    return Array.from(document.querySelectorAll("[data-help-block-id]")).map(function (node) {
      return {
        id: node.dataset.helpBlockId,
        contentHash: node.dataset.helpContentHash || "",
        snapshot: Core.normalize(node.textContent) || node.dataset.helpMediaIdentity || "",
      };
    });
  }

  function currentAtomSnapshot() {
    if (state.composition.indexOf("atom:") !== 0) return null;
    const atomId = state.composition.slice(5);
    const atom = (state.pack.atoms || []).find(function (item) { return item.id === atomId; });
    if (!atom) return null;
    const snapshot = JSON.parse(JSON.stringify(atom));
    const rendered = new Map(currentBlocks().map(function (block) { return [block.id, block]; }));
    snapshot.blocks = (snapshot.blocks || []).map(function (block) {
      return Object.assign({}, block, {
        snapshot: (rendered.get(block.id) || {}).snapshot || "",
      });
    });
    if (atom.diagram || (Array.isArray(atom.diagrams) && atom.diagrams.length)) {
      const ids = Array.isArray(atom.diagrams) && atom.diagrams.length
        ? atom.diagrams
        : [atom.diagram];
      snapshot.diagramSnapshots = ids.map(function (diagramId) {
        return JSON.parse(JSON.stringify(
          (state.pack.diagrams || []).find(function (item) { return item.id === diagramId; }) || null
        ));
      }).filter(Boolean);
    }
    delete snapshot.diagram;
    delete snapshot.diagrams;
    return snapshot;
  }

  function diagramSnapshotsFor(atom) {
    if (!atom) return [];
    if (Array.isArray(atom.diagramSnapshots) && atom.diagramSnapshots.length) {
      return atom.diagramSnapshots;
    }
    return atom.diagramSnapshot ? [atom.diagramSnapshot] : [];
  }

  function sanitizeComparisonSvg(svgText) {
    if (window.HelpApp && window.HelpApp._test && window.HelpApp._test.sanitizeSvgMarkup) {
      return window.HelpApp._test.sanitizeSvgMarkup(svgText);
    }
    const template = document.createElement("template");
    template.innerHTML = String(svgText || "").trim();
    const svg = template.content.querySelector("svg");
    if (!svg) return null;
    Array.from(svg.querySelectorAll("script, foreignObject, iframe, object, embed")).forEach(
      function (node) { node.remove(); }
    );
    Array.from(svg.querySelectorAll("*")).forEach(function (node) {
      Array.from(node.attributes).forEach(function (attribute) {
        const name = attribute.name.toLowerCase();
        const value = String(attribute.value || "");
        if (name.startsWith("on") || /javascript:/i.test(value)) {
          node.removeAttribute(attribute.name);
        }
      });
    });
    return svg;
  }

  function renderDurableDiagram(diagram, options) {
    if (window.HelpApp && typeof window.HelpApp.renderDiagramSnapshot === "function") {
      return window.HelpApp.renderDiagramSnapshot(diagram, options);
    }
    if (!diagram || !diagram.id) return document.createDocumentFragment();
    const wrap = el("div", "diagram-wrap");
    wrap.setAttribute("role", "group");
    wrap.setAttribute("aria-label", diagram.alt || diagram.id);
    wrap.dataset.helpBlockId = diagram.reviewBlockId || "";
    wrap.dataset.helpContentHash = diagram.contentHash || "";
    wrap.dataset.helpMediaIdentity = "diagram:" + diagram.id;
    const svg = sanitizeComparisonSvg(diagram.svg);
    if (svg) wrap.appendChild(svg);
    (diagram.hotspots || []).forEach(function (hs) {
      const btn = el("button", "diagram-hotspot");
      btn.type = "button";
      btn.style.left = hs.x * 100 + "%";
      btn.style.top = hs.y * 100 + "%";
      btn.style.width = hs.w * 100 + "%";
      btn.style.height = hs.h * 100 + "%";
      btn.title = hs.label || hs.atomId;
      btn.setAttribute("aria-label", (hs.label || "Open") + ": " + hs.atomId);
      btn.addEventListener("click", function () {
        if (options && typeof options.onHotspot === "function") {
          options.onHotspot(hs);
          return;
        }
        location.href = "atom.html?id=" + encodeURIComponent(hs.atomId) +
          "&from=" + encodeURIComponent("atom:" + (diagram.id || ""));
      });
      wrap.appendChild(btn);
    });
    const frag = document.createDocumentFragment();
    frag.appendChild(wrap);
    frag.appendChild(el(
      "p",
      "diagram-caption",
      diagram.alt || "Interactive diagram — tap a region for a related topic."
    ));
    return frag;
  }

  function loginPrompt() {
    if (!new URLSearchParams(location.search).has("review")) return;
    const box = el("aside", "review-login");
    box.setAttribute("aria-label", "Help Review Mode");
    box.appendChild(el("strong", "", "Help Review Mode"));
    box.appendChild(el("p", "", "Sign in as an approved myclick-help collaborator."));
    const link = el("a", "review-button", location.hostname === "localhost" || location.hostname === "127.0.0.1"
      ? "Start local review" : "Sign in with GitHub");
    link.href = API + "?action=login&returnTo=" + encodeURIComponent(location.href);
    box.appendChild(link);
    document.body.appendChild(box);
  }

  function createToggle() {
    const wrap = el("div", "review-toggle");
    const button = el("button", "review-button", "");
    button.type = "button";
    button.setAttribute("aria-pressed", String(state.enabled));
    function label() {
      button.textContent = state.enabled ? "Review Mode on" : "Review Mode off";
      button.setAttribute("aria-pressed", String(state.enabled));
    }
    label();
    button.addEventListener("click", function () {
      state.enabled = !state.enabled;
      sessionStorage.setItem("helpReviewEnabled", String(state.enabled));
      label();
      document.documentElement.classList.toggle("review-mode", state.enabled);
      if (state.enabled) activate();
      else deactivate();
    });
    wrap.appendChild(button);
    const countLink = alertBadge(0, "No review actions waiting on you", "a");
    countLink.classList.add("review-global-count");
    countLink.href = reviewUrl("index.html", { attention: 1 });
    countLink.hidden = true;
    wrap.appendChild(countLink);
    state.toggleBadge = countLink;
    const who = el("span", "review-user", state.session.user.login);
    wrap.appendChild(who);
    const live = el("span", "review-live-region", "");
    live.setAttribute("aria-live", "polite");
    live.setAttribute("aria-atomic", "true");
    wrap.appendChild(live);
    state.liveRegion = live;
    document.body.appendChild(wrap);
  }

  function createDrawer() {
    if (state.drawer) return;
    const drawer = el("aside", "review-drawer");
    drawer.id = "help-review-drawer";
    drawer.setAttribute("aria-label", "Review conversations");
    drawer.setAttribute("aria-hidden", "true");
    drawer.tabIndex = -1;
    const head = el("div", "review-drawer-head");
    head.appendChild(el("h2", "", "Review"));
    const headActions = el("div", "review-actions");
    const reload = el("button", "review-icon-button", "Refresh");
    reload.type = "button";
    reload.addEventListener("click", function () {
      reload.disabled = true;
      reload.textContent = "Refreshing…";
      refresh(state.activeThread)
        .catch(showError)
        .finally(function () {
          reload.disabled = false;
          reload.textContent = "Refresh";
        });
    });
    headActions.appendChild(reload);
    const close = el("button", "review-icon-button", "Close");
    close.type = "button";
    close.addEventListener("click", closeDrawer);
    headActions.appendChild(close);
    head.appendChild(headActions);
    drawer.appendChild(head);
    drawer.appendChild(el("div", "review-drawer-body"));
    document.body.appendChild(drawer);
    state.drawer = drawer;
  }

  function openDrawer(threadId) {
    createDrawer();
    state.lastFocus = document.activeElement;
    state.drawer.classList.add("is-open");
    state.drawer.setAttribute("aria-hidden", "false");
    state.activeThread = threadId || null;
    renderDrawer(threadId);
    state.drawer.focus();
  }

  function closeDrawer() {
    if (!state.drawer) return;
    state.drawer.classList.remove("is-open");
    state.drawer.setAttribute("aria-hidden", "true");
    if (state.lastFocus && state.lastFocus.focus) state.lastFocus.focus();
  }

  function formatTime(value) {
    if (!value) return "";
    const stamp = new Date(value);
    if (Number.isNaN(stamp.getTime())) return "";
    return stamp.toLocaleString([], {
      dateStyle: "medium",
      timeStyle: "short",
    });
  }

  function authorLabel(author) {
    if (typeof author === "string") return author;
    return (author && (author.displayName || author.login)) || "GitHub user";
  }

  function authorRole(author) {
    const role = author && author.association;
    if (!role || role === "none") return "";
    return role === "owner" ? "repository owner" : role;
  }

  function renderLimitedText(value, host) {
    Core.limitedMarkdown(value).forEach(function (part) {
      if (part.type === "link") {
        const link = el("a", "", part.value);
        link.href = part.value;
        link.target = "_blank";
        link.rel = "noreferrer";
        host.appendChild(link);
      } else {
        host.appendChild(document.createTextNode(part.value));
      }
    });
  }

  function conversationEntry(author, body, createdAt, className) {
    const entry = el("section", "review-conversation-entry " + (className || ""));
    const head = el("p", "review-conversation-head");
    head.appendChild(el("strong", "", authorLabel(author)));
    const details = [authorRole(author), formatTime(createdAt)].filter(Boolean).join(" · ");
    if (details) head.appendChild(document.createTextNode(" · " + details));
    entry.appendChild(head);
    const content = el("div", "review-conversation-body");
    renderLimitedText(body, content);
    entry.appendChild(content);
    return entry;
  }

  function refreshThreadContext(issueNumber, focusReply) {
    if (state.comparison) return openComparison(issueNumber);
    return refresh(issueNumber, focusReply);
  }

  function replyComposer(thread, timeline) {
    const form = el("form", "review-reply-composer");
    const label = el("label", "", "Reply to this conversation");
    const textarea = el("textarea");
    textarea.id = "review-reply-" + thread.number;
    textarea.name = "comment";
    textarea.rows = 4;
    textarea.required = true;
    textarea.maxLength = 8000;
    label.htmlFor = textarea.id;
    form.append(label, textarea);
    const status = el("p", "review-reply-status", "");
    status.setAttribute("aria-live", "polite");
    const submit = el("button", "review-button review-primary", "Send reply");
    submit.type = "submit";
    form.append(status, submit);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      const comment = textarea.value.trim();
      if (!comment) return;
      submit.disabled = true;
      textarea.disabled = true;
      status.textContent = "Sending reply…";
      status.classList.remove("is-error");
      const pending = conversationEntry(
        state.session.user,
        comment,
        new Date().toISOString(),
        "is-pending"
      );
      pending.setAttribute("aria-label", "Reply sending");
      timeline.appendChild(pending);
      api("reply-thread", {
        method: "POST",
        body: { issueNumber: thread.number, comment },
      })
        .then(function () {
          textarea.value = "";
          return refreshThreadContext(thread.number, true);
        })
        .catch(function (error) {
          pending.remove();
          submit.disabled = false;
          textarea.disabled = false;
          status.textContent = error.message || "Reply could not be sent.";
          status.classList.add("is-error");
          textarea.focus();
        });
    });
    return form;
  }

  function threadCard(thread) {
    const card = el("article", "review-thread");
    card.dataset.issue = String(thread.number);
    const type = thread.annotation && thread.annotation.type === "discuss-this"
      ? "Discuss this" : "Fix this";
    const meta = el("p", "review-thread-meta", type + " · " + thread.stateLabel);
    meta.dataset.state = thread.state;
    card.appendChild(meta);
    const context = el("section", "review-annotation-context");
    context.appendChild(el("p", "review-context-label", thread.annotation.mediaIdentity ? "Media context" : "Selected text"));
    context.appendChild(el("blockquote", "", thread.annotation.quote || thread.annotation.mediaIdentity || "Whole block"));
    card.appendChild(context);
    const timeline = el("div", "review-conversation");
    timeline.appendChild(conversationEntry(
      thread.author,
      thread.annotation.comment || "",
      thread.createdAt,
      "is-original"
    ));
    (thread.comments || []).forEach(function (comment) {
      timeline.appendChild(conversationEntry(
        comment.author,
        comment.body,
        comment.createdAt,
        "is-comment"
      ));
    });
    card.appendChild(timeline);
    if (thread.stateLabel === "Ready for your review") {
      const resolved = Core.resolveAnchor(
        thread.annotation,
        document.querySelectorAll("[data-help-block-id]")
      );
      if (resolved) {
        const details = el("details", "review-diff");
        details.appendChild(el("summary", "", "Before and after"));
        const diff = el("div", "review-diff-body");
        renderDiff(
          Core.diffWords(
            thread.annotation.originalSnapshot || "",
            Core.normalize(resolved.block.textContent)
          ),
          diff
        );
        details.appendChild(diff);
        card.appendChild(details);
        if (thread.annotation.atomId) {
          const updated = el("a", "", "Open updated atom");
          updated.href = "atom.html?id=" + encodeURIComponent(thread.annotation.atomId) + "&review=1";
          card.appendChild(updated);
        }
      }
      if (thread.annotation.atomId) {
        const compare = el(
          "button",
          "review-button review-primary review-open-comparison",
          "Compare full atom"
        );
        compare.type = "button";
        compare.addEventListener("click", function () {
          openComparison(thread.number).catch(showError);
        });
        card.appendChild(compare);
      }
    }
    const actions = el("div", "review-actions");
    if (thread.url) {
      const link = el("a", "review-github-link", "View on GitHub");
      link.href = thread.url;
      link.target = "_blank";
      link.rel = "noreferrer";
      actions.appendChild(link);
    }
    if (thread.state === "open") {
      const close = el("button", "review-button", "Resolve thread");
      close.type = "button";
      close.addEventListener("click", function () {
        if (!confirm("Resolve this review thread? Publishing remains a separate action.")) return;
        api("close-thread", { method: "POST", body: { issueNumber: thread.number } })
          .then(function () { return refreshThreadContext(thread.number, false); })
          .catch(showError);
      });
      actions.appendChild(close);
    }
    if (thread.state === "open") card.appendChild(replyComposer(thread, timeline));
    card.appendChild(actions);
    return card;
  }

  function renderDrawer(focusId) {
    const body = state.drawer.querySelector(".review-drawer-body");
    body.textContent = "";
    const anchored = [];
    const orphaned = [];
    const nodes = document.querySelectorAll("[data-help-block-id]");
    state.threads.forEach(function (thread) {
      if (Core.resolveAnchor(thread.annotation, nodes)) anchored.push(thread);
      else orphaned.push(thread);
    });
    if (!state.threads.length) body.appendChild(el("p", "", "No review conversations on this item."));
    anchored.forEach(function (thread) { body.appendChild(threadCard(thread)); });
    if (orphaned.length) {
      body.appendChild(el("h3", "", "Changed or removed"));
      orphaned.forEach(function (thread) { body.appendChild(threadCard(thread)); });
    }
    if (focusId) {
      state.activeThread = focusId;
      const target = body.querySelector('[data-issue="' + String(focusId) + '"]');
      if (target) target.scrollIntoView({ block: "nearest" });
    }
  }

  function markAnchors() {
    document.querySelectorAll(".review-anchor-marker").forEach(function (node) { node.remove(); });
    if (!state.rollup || state.composition.indexOf("atom:") !== 0) return;
    const atomId = state.composition.slice(5);
    const nodes = document.querySelectorAll("[data-help-block-id]");
    const blockBuckets = (state.rollup.blocks && state.rollup.blocks[atomId]) || {};
    Object.keys(blockBuckets).forEach(function (blockId) {
      const bucket = blockBuckets[blockId];
      const target = Array.from(nodes).find(function (node) {
        return node.dataset.helpBlockId === blockId;
      });
      if (!target) return;
      const button = alertBadge(
        bucket.count,
        Core.badgeValue(bucket.count).label + " on this block",
        "button"
      );
      button.classList.add("review-anchor-marker");
      button.type = "button";
      button.dataset.reviewTarget = blockId;
      button.addEventListener("click", function () {
        const threadAction = bucket.actions.find(function (action) {
          return action.issueNumber;
        });
        if (threadAction) openComparison(threadAction.issueNumber).catch(showError);
        else {
          target.scrollIntoView({ behavior: "smooth", block: "center" });
          target.focus({ preventScroll: true });
        }
      });
      if (!target.hasAttribute("tabindex")) target.tabIndex = -1;
      (target.namespaceURI === "http://www.w3.org/2000/svg"
        ? target.parentElement
        : target
      ).appendChild(button);
    });
  }

  function renderDiff(parts, host) {
    parts.forEach(function (part) {
      const node = part.type === "same" ? document.createTextNode(part.value) : el(
        part.type === "insert" ? "ins" : "del",
        "review-diff-" + part.type,
        part.value
      );
      host.appendChild(node);
    });
  }

  function safeAtomFragment(atom) {
    const template = document.createElement("template");
    template.innerHTML = String(atom.bodyHtml || "");
    const allowedTags = new Set([
      "P", "H1", "H2", "H3", "UL", "OL", "LI", "STRONG", "EM", "CODE",
      "A", "SPAN", "TABLE", "THEAD", "TBODY", "TR", "TH", "TD",
    ]);
    const allowedAttributes = new Set([
      "class", "href", "data-help-block-id", "data-help-content-hash",
      "data-glossary-id", "data-glossary-label", "data-icon-id",
      "role", "tabindex", "aria-expanded", "aria-label",
    ]);
    Array.from(template.content.querySelectorAll("*")).forEach(function (node) {
      if (!allowedTags.has(node.tagName)) {
        node.replaceWith(document.createTextNode(node.textContent || ""));
        return;
      }
      Array.from(node.attributes).forEach(function (attribute) {
        if (!allowedAttributes.has(attribute.name)) node.removeAttribute(attribute.name);
      });
      if (node.hasAttribute("class")) {
        const classes = Array.from(node.classList).filter(function (name) {
          return ["help-table", "glossary-term"].includes(name);
        });
        node.className = classes.join(" ");
      }
      if (node.tagName === "A") {
        try {
          const url = new URL(node.getAttribute("href") || "", location.href);
          if (!["http:", "https:"].includes(url.protocol)) node.removeAttribute("href");
        } catch (_) {
          node.removeAttribute("href");
        }
      }
    });
    return template.content;
  }

  function setTrustedReviewTarget(node, block, mediaIdentity) {
    if (!node || !block) return;
    node.dataset.helpBlockId = block.id;
    node.dataset.helpContentHash = block.contentHash || "";
    node.dataset.reviewSnapshot = block.snapshot || mediaIdentity || "";
    node.dataset.reviewComparisonSide = "after";
    if (mediaIdentity) node.dataset.helpMediaIdentity = mediaIdentity;
  }

  function comparisonPane(label, snapshot, rows, issueNumber, source) {
    const pane = el("section", "review-comparison-pane review-comparison-" + label.toLowerCase());
    pane.dataset.side = label.toLowerCase();
    pane.setAttribute("aria-label", label + " atom");
    const head = el("header", "review-comparison-pane-head");
    head.appendChild(el("span", "review-comparison-kicker", label));
    head.appendChild(el("h2", "", snapshot.title));
    pane.appendChild(head);
    const scroll = el("div", "review-comparison-scroll");
    const article = el("article", "review-comparison-atom");
    if (label === "Before" && source === "not-present") {
      article.appendChild(el(
        "p",
        "review-comparison-not-present",
        "Not present in your reviewed version"
      ));
    }
    article.appendChild(el("p", "help-summary", snapshot.summary || ""));
    const diagrams = diagramSnapshotsFor(snapshot);
    const diagramSlot = el("div", "review-comparison-diagrams");
    diagrams.forEach(function (diagram) {
      diagramSlot.appendChild(renderDurableDiagram(diagram, {
        onHotspot: function (hs) {
          sessionStorage.setItem("helpReviewComparisonReturn", location.href);
          location.href = "atom.html?id=" + encodeURIComponent(hs.atomId) +
            "&from=" + encodeURIComponent("atom:" + snapshot.id) +
            "&review=1";
        },
      }));
    });
    if (diagrams.length) article.appendChild(diagramSlot);
    if (label === "After") {
      diagramSlot.querySelectorAll(".diagram-wrap").forEach(function (wrap) {
        const diagram = diagrams.find(function (item) {
          return "diagram:" + item.id === wrap.dataset.helpMediaIdentity;
        });
        if (!diagram) return;
        setTrustedReviewTarget(wrap, {
          id: diagram.reviewBlockId,
          contentHash: diagram.contentHash,
          snapshot: diagram.alt || diagram.id,
        }, "diagram:" + diagram.id);
      });
    }
    const body = el("div", "help-prose");
    body.appendChild(safeAtomFragment(snapshot));
    article.appendChild(body);
    if (window.HelpApp && window.HelpApp._test && window.HelpApp._test.bindGlossary) {
      window.HelpApp._test.bindGlossary(body);
    }
    scroll.appendChild(article);
    pane.appendChild(scroll);
    const isNewAtom = source === "not-present";
    rows.forEach(function (row, index) {
      const block = label === "Before" ? row.before : row.after;
      if (!block) return;
      const node = body.querySelector(
        '[data-help-block-id="' + CSS.escape(block.id) + '"]'
      );
      if (!node) return;
      if (label === "After") setTrustedReviewTarget(node, block, "");
      node.classList.add("review-comparison-block", "is-" + row.status);
      node.dataset.compareIndex = String(index);
      if (row.status !== "aligned" && !isNewAtom) {
        const marker = el("span", "review-comparison-change-marker", String(index + 1));
        marker.setAttribute(
          "aria-label",
          label + " " + row.status + " block " + (index + 1)
        );
        node.appendChild(marker);
      }
      if (issueNumber && block.id === (
        state.comparison && state.comparison.thread &&
        state.comparison.thread.annotation.blockId
      )) {
        node.classList.add("has-review-thread");
      }
    });
    if (label === "After") {
      body.querySelectorAll("[data-help-media-identity]").forEach(function (media) {
        const parent = media.parentElement &&
          media.parentElement.closest('[data-review-comparison-side="after"]');
        if (!parent) return;
        setTrustedReviewTarget(media, {
          id: parent.dataset.helpBlockId,
          contentHash: parent.dataset.helpContentHash,
          snapshot: parent.dataset.reviewSnapshot,
        }, media.dataset.helpMediaIdentity);
      });
    }
    return pane;
  }

  function renderInlineComparison(host, before, after, rows) {
    const section = el("section", "review-comparison-inline");
    section.setAttribute("aria-label", "Inline atom changes");
    section.appendChild(el("h2", "", after.title));
    const statusLabels = {
      aligned: "Unchanged",
      changed: "Changed",
      added: "Added",
      deleted: "Deleted",
    };
    const beforeSummary = before.summary || "";
    const afterSummary = after.summary || "";
    const summaryStatus = beforeSummary === afterSummary
      ? "aligned"
      : !beforeSummary
        ? "added"
        : !afterSummary
          ? "deleted"
          : "changed";
    const summary = el(
      "article",
      "review-inline-block review-inline-summary is-" + summaryStatus
    );
    summary.setAttribute(
      "aria-label",
      statusLabels[summaryStatus] + " atom summary"
    );
    summary.appendChild(el(
      "p",
      "review-comparison-kicker",
      statusLabels[summaryStatus] + " summary"
    ));
    const summaryContent = el("div", "review-diff-body");
    if (summaryStatus === "changed") {
      renderDiff(Core.diffWords(beforeSummary, afterSummary), summaryContent);
    } else {
      summaryContent.textContent = summaryStatus === "deleted"
        ? beforeSummary
        : afterSummary;
    }
    summary.appendChild(summaryContent);
    section.appendChild(summary);
    const afterDiagrams = diagramSnapshotsFor(after);
    if (afterDiagrams.length) {
      const diagramHost = el("div", "review-comparison-diagrams");
      afterDiagrams.forEach(function (diagram) {
        diagramHost.appendChild(renderDurableDiagram(diagram, {
          onHotspot: function (hs) {
            sessionStorage.setItem("helpReviewComparisonReturn", location.href);
            location.href = "atom.html?id=" + encodeURIComponent(hs.atomId) +
              "&from=" + encodeURIComponent("atom:" + after.id) +
              "&review=1";
          },
        }));
      });
      diagramHost.querySelectorAll(".diagram-wrap").forEach(function (wrap) {
        const diagram = afterDiagrams.find(function (item) {
          return "diagram:" + item.id === wrap.dataset.helpMediaIdentity;
        });
        if (!diagram) return;
        setTrustedReviewTarget(wrap, {
          id: diagram.reviewBlockId,
          contentHash: diagram.contentHash,
          snapshot: diagram.alt || diagram.id,
        }, "diagram:" + diagram.id);
      });
      section.appendChild(diagramHost);
    }
    rows.forEach(function (row, index) {
      const block = el("article", "review-inline-block is-" + row.status);
      block.dataset.compareIndex = String(index);
      const statusLabel = statusLabels[row.status] || "Changed";
      block.setAttribute("aria-label", statusLabel + " block " + (index + 1));
      block.appendChild(el("p", "review-comparison-kicker", statusLabel));
      const beforeText = row.before && (row.before.snapshot || "");
      const afterText = row.after && (row.after.snapshot || "");
      const content = el("div", "review-diff-body");
      if (row.status === "changed") renderDiff(Core.diffWords(beforeText, afterText), content);
      else content.textContent = row.status === "deleted" ? beforeText : afterText;
      block.appendChild(content);
      if (row.after) setTrustedReviewTarget(block, row.after, "");
      section.appendChild(block);
    });
    host.appendChild(section);
  }

  function alignComparisonPanes(overlay, rows) {
    const before = overlay.querySelector(".review-comparison-before");
    const after = overlay.querySelector(".review-comparison-after");
    if (!before || !after || overlay.dataset.mode !== "side-by-side") return;
    before.querySelectorAll("[data-compare-index]").forEach(function (node) {
      node.style.marginTop = "";
    });
    after.querySelectorAll("[data-compare-index]").forEach(function (node) {
      node.style.marginTop = "";
    });
    rows.forEach(function (row, index) {
      if (!row.before || !row.after) return;
      const left = before.querySelector('[data-compare-index="' + index + '"]');
      const right = after.querySelector('[data-compare-index="' + index + '"]');
      if (!left || !right) return;
      const difference = left.getBoundingClientRect().top - right.getBoundingClientRect().top;
      if (Math.abs(difference) < 2) return;
      (difference < 0 ? left : right).style.marginTop = Math.abs(difference) + "px";
    });
  }

  function closeComparison() {
    if (!state.comparison) return;
    if (state.comparison.scrollSync) state.comparison.scrollSync.destroy();
    if (state.comparison.resizeHandler) {
      window.removeEventListener("resize", state.comparison.resizeHandler);
    }
    state.comparison.overlay.remove();
    state.comparison = null;
    const url = new URL(location.href);
    url.searchParams.delete("compare");
    url.searchParams.delete("compareMode");
    history.replaceState(null, "", url.pathname + url.search + url.hash);
  }

  async function openComparison(issueNumber) {
    if (!Core.privateReviewActive(state.session, state.enabled)) {
      throw new Error("Turn on authenticated Review Mode to compare atoms.");
    }
    closeDrawer();
    const previousMode = state.comparison && state.comparison.mode;
    const previousSync = state.comparison && state.comparison.syncEnabled;
    closeComparison();
    const result = await api("comparison", { query: { issue: issueNumber } });
    const manifest = result.comparison;
    if (!manifest || !manifest.before || !manifest.before.atom) {
      throw new Error("The Before atom snapshot is unavailable; comparison cannot open safely.");
    }
    if (!manifest.after || !manifest.after.atom) {
      throw new Error("The After atom is unavailable; comparison cannot open safely.");
    }
    const before = manifest.before.atom;
    const after = manifest.after.atom;
    const fetchedThreads = result.threads || (result.thread ? [result.thread] : []);
    const fetchedIds = new Set(fetchedThreads.map(function (thread) { return thread.number; }));
    state.pendingThreads = state.pendingThreads.filter(function (thread) {
      return !fetchedIds.has(thread.number);
    });
    const relatedPending = state.pendingThreads.filter(function (thread) {
      const context = thread.annotation && thread.annotation.reviewContext;
      return context && context.parentIssueNumber === issueNumber;
    });
    const comparisonThreads = fetchedThreads.concat(relatedPending);
    const rows = Core.alignAtomBlocks(before.blocks, after.blocks);
    const overlay = el("section", "review-comparison");
    overlay.setAttribute("role", "dialog");
    overlay.setAttribute("aria-modal", "true");
    overlay.setAttribute("aria-labelledby", "review-comparison-title");
    overlay.dataset.mode = "side-by-side";
    const toolbar = el("header", "review-comparison-toolbar");
    const title = el("div");
    title.appendChild(el("p", "review-comparison-kicker", "Ready for review · issue #" + issueNumber));
    const heading = el("h1", "", "Compare full atom");
    heading.id = "review-comparison-title";
    title.appendChild(heading);
    const isNewAtom = manifest.before.source === "not-present";
    if (isNewAtom) {
      title.appendChild(el(
        "p",
        "review-comparison-new-content",
        "New content · 1 review item"
      ));
    }
    toolbar.appendChild(title);
    const controls = el("div", "review-comparison-controls");
    const modes = [
      ["side-by-side", "Side by side"],
      ["inline", "Inline diff"],
      ["updated-only", "Updated only"],
    ];
    const content = el("div", "review-comparison-content");
    const panes = el("div", "review-comparison-panes");
    const beforePane = comparisonPane(
      "Before",
      before,
      rows,
      issueNumber,
      manifest.before.source
    );
    const afterPane = comparisonPane(
      "After",
      after,
      rows,
      issueNumber,
      manifest.before.source
    );
    panes.append(beforePane, afterPane);
    const inline = el("div", "review-comparison-inline-host");
    renderInlineComparison(inline, before, after, rows);
    bindReviewRoot(afterPane);
    bindReviewRoot(inline);
    content.append(panes, inline);
    const params = new URLSearchParams(location.search);
    const rememberedMode = previousMode ||
      params.get("compareMode") ||
      sessionStorage.getItem("helpReviewComparisonMode") ||
      "side-by-side";
    const rememberedSync = previousSync == null
      ? sessionStorage.getItem("helpReviewComparisonSync") !== "false"
      : previousSync;
    function applyMode(mode, mobileSide) {
      const layout = Core.comparisonLayout(innerWidth, mode, mobileSide || "before");
      overlay.dataset.mode = layout.mode;
      overlay.dataset.mobileSide = mobileSide || "before";
      state.comparison.mode = layout.mode;
      beforePane.hidden = !layout.showBefore;
      afterPane.hidden = !layout.showAfter;
      panes.hidden = layout.mode === "inline";
      inline.hidden = layout.mode !== "inline";
      syncLabel.hidden = layout.mode !== "side-by-side";
      sync.disabled = layout.mode !== "side-by-side";
      overlay.classList.toggle("is-narrow", layout.narrow);
      controls.querySelectorAll("[data-compare-mode]").forEach(function (button) {
        button.setAttribute("aria-pressed", String(button.dataset.compareMode === layout.mode));
      });
      controls.querySelectorAll("[data-mobile-side]").forEach(function (button) {
        button.hidden = !layout.narrow || layout.mode !== "side-by-side";
        button.setAttribute("aria-pressed", String(button.dataset.mobileSide === (mobileSide || "before")));
      });
      sessionStorage.setItem("helpReviewComparisonMode", layout.mode);
      setSync();
      const url = new URL(location.href);
      url.searchParams.set("review", "1");
      url.searchParams.set("compare", "1");
      url.searchParams.set("issue", String(issueNumber));
      url.searchParams.set("compareMode", layout.mode);
      history.replaceState(null, "", url.pathname + url.search + url.hash);
      requestAnimationFrame(function () { alignComparisonPanes(overlay, rows); });
    }
    modes.forEach(function (entry) {
      const button = el("button", "review-button", entry[1]);
      button.type = "button";
      button.dataset.compareMode = entry[0];
      button.addEventListener("click", function () {
        applyMode(entry[0], overlay.dataset.mobileSide);
      });
      controls.appendChild(button);
    });
    ["before", "after"].forEach(function (side) {
      const button = el("button", "review-button review-mobile-side", side === "before" ? "Before" : "After");
      button.type = "button";
      button.dataset.mobileSide = side;
      button.addEventListener("click", function () {
        applyMode("side-by-side", side);
      });
      controls.appendChild(button);
    });
    const syncLabel = el("label", "review-sync-toggle");
    const sync = document.createElement("input");
    sync.type = "checkbox";
    sync.checked = rememberedSync;
    syncLabel.append(sync, document.createTextNode(" Sync scrolling"));
    controls.appendChild(syncLabel);
    let changeIndex = -1;
    const changes = rows.map(function (row, index) {
      return row.status === "aligned" ? null : index;
    }).filter(function (value) { return value != null; });
    if (!isNewAtom) {
      ["Previous change", "Next change"].forEach(function (label, direction) {
        const button = el("button", "review-button", label);
        button.type = "button";
        button.dataset.changeNavigation = direction ? "next" : "previous";
        button.disabled = !changes.length;
        button.addEventListener("click", function () {
          if (!changes.length) return;
          changeIndex = (changeIndex + (direction ? 1 : -1) + changes.length) % changes.length;
          overlay.querySelectorAll('[data-compare-index="' + changes[changeIndex] + '"]')
            .forEach(function (node) {
              node.scrollIntoView({ behavior: "smooth", block: "center" });
              node.tabIndex = -1;
              node.focus({ preventScroll: true });
            });
        });
        controls.appendChild(button);
      });
    }
    const close = el("button", "review-button", "Return to atom");
    close.type = "button";
    close.addEventListener("click", closeComparison);
    controls.appendChild(close);
    toolbar.appendChild(controls);
    overlay.append(toolbar, content);
    const provenance = el(
      "p",
      "review-comparison-provenance",
      "Before: " + manifest.before.source.replace("-", " ") +
      " · After: PR #" + manifest.pullRequest.number +
      " at " + manifest.commits.head.slice(0, 12) +
      " · durable pack " + manifest.preview.packSha256.slice(0, 12)
    );
    overlay.appendChild(provenance);
    const conversation = el("aside", "review-comparison-conversation");
    conversation.setAttribute("aria-label", "Review conversation and actions");
    comparisonThreads.forEach(function (thread) {
      const card = threadCard(thread);
      card.querySelectorAll(".review-open-comparison").forEach(function (button) { button.remove(); });
      conversation.appendChild(card);
    });
    const reviewed = el(
      "p",
      "review-comparison-publish-note",
      "Mark reviewed remains on the published atom. Resolving this thread does not merge or publish the PR."
    );
    conversation.appendChild(reviewed);
    overlay.appendChild(conversation);
    document.body.appendChild(overlay);
    state.comparison = {
      overlay,
      manifest,
      thread: result.thread,
      threads: comparisonThreads,
      rows,
      scrollSync: null,
      resizeHandler: null,
      mode: rememberedMode,
      syncEnabled: rememberedSync,
    };
    state.comparison.threads.forEach(function (thread) {
      overlay.querySelectorAll(
        '[data-review-comparison-side="after"][data-help-block-id="' +
          CSS.escape(thread.annotation.blockId || "") + '"]'
      ).forEach(function (node) { node.classList.add("has-review-thread"); });
    });
    function setSync() {
      if (state.comparison.scrollSync) state.comparison.scrollSync.destroy();
      state.comparison.scrollSync = sync.checked && overlay.dataset.mode === "side-by-side"
        ? Core.synchronizeScroll(
            beforePane.querySelector(".review-comparison-scroll"),
            afterPane.querySelector(".review-comparison-scroll")
          )
        : null;
    }
    sync.addEventListener("change", function () {
      state.comparison.syncEnabled = sync.checked;
      sessionStorage.setItem("helpReviewComparisonSync", String(sync.checked));
      setSync();
    });
    applyMode(rememberedMode, "before");
    state.comparison.resizeHandler = function () {
      applyMode(overlay.dataset.mode, overlay.dataset.mobileSide);
    };
    window.addEventListener("resize", state.comparison.resizeHandler);
    close.focus();
  }

  function markChanges() {
    document.querySelectorAll(".review-changed").forEach(function (node) {
      node.classList.remove("review-changed");
    });
    document.querySelectorAll(".review-diff").forEach(function (node) { node.remove(); });
    document.querySelectorAll(".review-change-banner,.review-change-nav").forEach(function (node) {
      node.remove();
    });
    if (!state.baseline || !state.baseline.blocks) return;
    const changed = Core.changedBlocks(state.baseline.blocks, currentBlocks());
    changed.changed.forEach(function (block) {
      const node = document.querySelector('[data-help-block-id="' + CSS.escape(block.id) + '"]');
      if (!node) return;
      node.classList.add("review-changed");
      const old = state.baseline.blocks.find(function (item) { return item.id === block.id; });
      if (!old) return;
      const details = el("details", "review-diff");
      details.appendChild(el("summary", "", "Show what changed"));
      const diff = el("div", "review-diff-body");
      renderDiff(Core.diffWords(old.snapshot, block.snapshot), diff);
      details.appendChild(diff);
      node.insertAdjacentElement("afterend", details);
    });
    if (changed.changed.length || changed.removed.length) {
      const banner = el("div", "review-change-banner",
        "Changed since you reviewed this atom. " + changed.changed.length +
        " changed, " + changed.removed.length + " removed.");
      const main = document.getElementById("main") || document.querySelector(".help-shell");
      main.insertBefore(banner, main.firstChild);
    }
  }

  function addAttentionNavigation(actions) {
    if (!actions.length) return;
    let index = -1;
    const nav = el("div", "review-change-nav");
    nav.setAttribute("aria-label", "Review attention navigation");
    ["Previous attention", "Next attention"].forEach(function (label, direction) {
      const button = el("button", "review-button", label);
      button.type = "button";
      button.addEventListener("click", function () {
        index = (index + (direction ? 1 : -1) + actions.length) % actions.length;
        focusAction(actions[index]);
      });
      nav.appendChild(button);
    });
    document.body.appendChild(nav);
  }

  function focusAction(action) {
    if (!action) return;
    if (action.target === "changed-or-removed") {
      const orphan = document.getElementById("review-changed-or-removed");
      if (orphan) {
        orphan.scrollIntoView({ behavior: "smooth", block: "center" });
        orphan.focus({ preventScroll: true });
      }
      return;
    }
    const target = document.querySelector(
      '[data-help-block-id="' + CSS.escape(action.blockId || action.target) + '"]'
    );
    if (target) {
      target.scrollIntoView({ behavior: "smooth", block: "center" });
      target.focus({ preventScroll: true });
    }
  }

  function restoreReviewLinks() {
    document.querySelectorAll("[data-review-original-href]").forEach(function (link) {
      link.setAttribute("href", link.dataset.reviewOriginalHref);
      delete link.dataset.reviewOriginalHref;
    });
  }

  function renderAttentionHierarchy() {
    document.querySelectorAll(
      ".review-alert-badge:not(.review-global-count),#review-changed-or-removed,.review-change-nav"
    ).forEach(function (node) { node.remove(); });
    restoreReviewLinks();
    if (!state.rollup) return;
    if (state.toggleBadge) {
      const globalValue = Core.badgeValue(state.rollup.total);
      state.toggleBadge.textContent = globalValue.text;
      state.toggleBadge.setAttribute("aria-label", globalValue.label + ". Open affected Help hubs.");
      state.toggleBadge.hidden = state.rollup.total < 1 || !state.enabled;
    }
    announceCount();

    if (state.composition === "index") {
      document.querySelectorAll(".hub-tile").forEach(function (link) {
        const hubId = new URL(link.href, location.href).searchParams.get("id");
        const bucket = state.rollup.hubs[hubId];
        if (!bucket || !bucket.count) return;
        link.dataset.reviewOriginalHref = link.getAttribute("href");
        link.href = reviewUrl(link.href, { attention: 1 });
        link.appendChild(alertBadge(
          bucket.count,
          Core.badgeValue(bucket.count).label + " in " +
            ((state.pack.hubs || []).find(function (hub) { return hub.id === hubId; }) || {}).title
        ));
      });
      return;
    }

    if (/^hub:|^article:/.test(state.composition)) {
      document.querySelectorAll('a[href*="atom.html?id="]').forEach(function (link) {
        const atomId = new URL(link.href, location.href).searchParams.get("id");
        const bucket = state.rollup.atoms[atomId];
        if (!bucket || !bucket.count) return;
        const first = bucket.actions[0];
        link.dataset.reviewOriginalHref = link.getAttribute("href");
        link.href = reviewUrl(link.href, {
          focus: first.target,
          issue: first.issueNumber || "",
          compare: first.issueNumber ? 1 : "",
        });
        link.appendChild(alertBadge(
          bucket.count,
          Core.badgeValue(bucket.count).label + " in this topic"
        ));
      });
      return;
    }

    if (state.composition.indexOf("atom:") === 0) {
      const atomId = state.composition.slice(5);
      const atomBucket = state.rollup.atoms[atomId];
      const orphanBucket = state.rollup.orphans[atomId];
      if (orphanBucket && orphanBucket.count) {
        const destination = el("button", "review-changed-or-removed", "");
        destination.id = "review-changed-or-removed";
        destination.type = "button";
        destination.tabIndex = -1;
        destination.appendChild(el("strong", "", "Changed or removed"));
        destination.appendChild(alertBadge(
          orphanBucket.count,
          Core.badgeValue(orphanBucket.count).label + " with a removed anchor"
        ));
        destination.addEventListener("click", function () {
          const threadAction = orphanBucket.actions.find(function (action) {
            return action.issueNumber;
          });
          if (threadAction) openDrawer(threadAction.issueNumber);
          else openDrawer();
        });
        const main = document.getElementById("main");
        if (main) main.insertBefore(destination, main.firstChild);
      }
      markAnchors();
      addAttentionNavigation(atomBucket ? atomBucket.actions : []);
    }
  }

  function applyDeepLink() {
    const params = new URLSearchParams(location.search);
    const issue = Number(params.get("issue"));
    const focus = params.get("focus");
    if (issue && params.get("compare") === "1") {
      openComparison(issue).catch(showError);
      return;
    }
    if (issue) {
      openDrawer(issue);
      return;
    }
    if (focus) {
      const action = (state.rollup && state.rollup.actions || []).find(function (item) {
        return item.atomId === state.composition.slice(5) && item.target === focus;
      });
      focusAction(action || { target: focus, blockId: focus });
    }
  }

  function bindReviewRoot(root) {
    if (!root || !Core.privateReviewActive(state.session, state.enabled)) return;
    root.querySelectorAll("[data-help-block-id]").forEach(function (block) {
      if (block.closest(".review-comparison-before")) return;
      if (block.closest(".review-comparison") &&
          block.dataset.reviewComparisonSide !== "after") return;
      if (block.dataset.helpReviewControl === "1") return;
      block.dataset.helpReviewControl = "1";
      const mediaIdentity = block.dataset.helpMediaIdentity || "";
      const isMedia = Boolean(mediaIdentity) ||
        block.classList.contains("diagram-wrap") ||
        block.classList.contains("concept-icon");
      if (!isMedia) return;
      const label = block.getAttribute("aria-label") ||
        (mediaIdentity ? mediaIdentity.replace(/^[^:]+:/, "") : "this media");
      const button = el("button", "review-block-comment review-media-comment", "Comment");
      button.type = "button";
      button.tabIndex = 0;
      button.setAttribute("aria-label", "Comment on " + label);
      button.addEventListener("click", function () { openComposer(block, null); });
      (block.namespaceURI === "http://www.w3.org/2000/svg"
        ? block.parentElement
        : block
      ).appendChild(button);
    });
  }

  function addBlockControls() {
    const main = document.getElementById("main");
    if (main) bindReviewRoot(main);
  }

  function selectionToolbar() {
    let toolbar = document.querySelector(".review-selection-toolbar");
    if (!toolbar) {
      toolbar = el("div", "review-selection-toolbar");
      toolbar.hidden = true;
      toolbar.addEventListener("pointerdown", function () {
        toolbar.dataset.interacting = "1";
        setTimeout(function () { delete toolbar.dataset.interacting; }, 0);
      });
      document.body.appendChild(toolbar);
    }
    if (state.selectionBound) return;
    state.selectionBound = true;
    document.addEventListener("selectionchange", function () {
      if (!state.enabled) return;
      const selection = getSelection();
      const origin = selection && selection.anchorNode &&
        (selection.anchorNode.nodeType === Node.ELEMENT_NODE
          ? selection.anchorNode
          : selection.anchorNode.parentElement);
      const block = origin && origin.closest("[data-help-block-id]");
      const trusted = block &&
        block.dataset.helpReviewControl === "1" &&
        !block.closest(".review-comparison-before");
      const snapshot = trusted && (
        block.dataset.reviewSnapshot ||
        Core.normalize(block.textContent)
      );
      const anchor = trusted && Core.captureQuote(selection.toString(), snapshot);
      if (!anchor && toolbar.dataset.interacting === "1") return;
      toolbar.textContent = "";
      toolbar.hidden = !anchor;
      if (!anchor) return;
      ["Fix this", "Discuss this"].forEach(function (label, index) {
        const button = el("button", "review-button", label);
        button.type = "button";
        button.addEventListener("click", function () {
          openComposer(block, Object.assign(anchor, {
            type: index ? "discuss-this" : "fix-this",
          }));
          toolbar.hidden = true;
        });
        toolbar.appendChild(button);
      });
      const range = selection.getRangeAt(0).getBoundingClientRect();
      toolbar.style.position = "fixed";
      toolbar.style.left = Math.max(8, Math.min(innerWidth - 220, range.left)) + "px";
      toolbar.style.top = Math.max(8, Math.min(innerHeight - 56, range.bottom + 8)) + "px";
    });
  }

  function openComposer(block, selected) {
    const dialog = el("dialog", "review-composer");
    const form = el("form");
    form.method = "dialog";
    form.appendChild(el("h2", "", "Add Help comment"));
    const select = el("select");
    [
      ["fix-this", "Fix this"],
      ["discuss-this", "Discuss this"],
    ].forEach(function (entry) {
      const option = el("option", "", entry[1]);
      option.value = entry[0];
      select.appendChild(option);
    });
    select.value = (selected && selected.type) || "fix-this";
    form.appendChild(select);
    const textarea = el("textarea");
    textarea.required = true;
    textarea.rows = 5;
    textarea.placeholder = "What should change, or what should we discuss?";
    form.appendChild(textarea);
    const actions = el("div", "review-actions");
    const cancel = el("button", "review-button", "Cancel");
    cancel.type = "button";
    cancel.addEventListener("click", function () { dialog.close(); });
    const submit = el("button", "review-button review-primary", "Create thread");
    submit.type = "submit";
    actions.append(cancel, submit);
    form.appendChild(actions);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      submit.disabled = true;
      const mediaIdentity = block.dataset.helpMediaIdentity || "";
      const snapshot = block.dataset.reviewSnapshot ||
        Core.normalize(block.textContent) || mediaIdentity;
      const quote = selected && selected.quote ? selected.quote : snapshot;
      const comparisonAfter = block.dataset.reviewComparisonSide === "after" &&
        state.comparison;
      const payload = comparisonAfter ? {
        parentIssueNumber: state.comparison.manifest.issueNumber,
        comparisonSide: "after",
        atomId: state.comparison.manifest.atomId,
        blockId: block.dataset.helpBlockId,
        quote,
        prefix: (selected && selected.prefix) || "",
        suffix: (selected && selected.suffix) || "",
        mediaIdentity,
        originalSnapshot: snapshot,
        type: select.value,
        comment: textarea.value,
      } : {
        compositionId: state.composition,
        atomId: state.composition.indexOf("atom:") === 0 ? state.composition.slice(5) : null,
        blockId: block.dataset.helpBlockId,
        quote,
        prefix: (selected && selected.prefix) || "",
        suffix: (selected && selected.suffix) || "",
        packVersion: state.pack.version,
        contentHash: block.dataset.helpContentHash || "",
        mediaIdentity,
        originalSnapshot: snapshot,
        atomSnapshot: currentAtomSnapshot(),
        type: select.value,
        comment: textarea.value,
        pageUrl: location.href,
      };
      api("create-thread", { method: "POST", body: payload })
        .then(function (created) {
          if (comparisonAfter && created.thread) {
            state.pendingThreads = state.pendingThreads.filter(function (thread) {
              return thread.number !== created.thread.number;
            });
            state.pendingThreads.push(created.thread);
          }
          dialog.close();
          dialog.remove();
          if (!comparisonAfter) return refresh();
          return refresh().then(function () {
            return openComparison(comparisonAfter.manifest.issueNumber);
          });
        })
        .catch(function (error) { submit.disabled = false; showError(error); });
    });
    dialog.appendChild(form);
    document.body.appendChild(dialog);
    dialog.addEventListener("close", function () { dialog.remove(); }, { once: true });
    dialog.showModal();
    textarea.focus();
  }

  function addReviewActions() {
    const main = document.getElementById("main");
    if (!main || state.composition.indexOf("atom:") !== 0) return;
    const bar = el("div", "review-atom-actions");
    const reviewed = el("button", "review-button review-primary", "Mark reviewed");
    reviewed.type = "button";
    reviewed.addEventListener("click", function () {
      api("mark-reviewed", {
        method: "POST",
        body: {
          atomId: state.composition.slice(5),
          packVersion: state.pack.version,
          contentHash: (state.pack.atoms.find(function (a) {
            return a.id === state.composition.slice(5);
          }) || {}).contentHash || "",
          blocks: currentBlocks(),
          atomSnapshot: currentAtomSnapshot(),
        },
      }).then(refresh).catch(showError);
    });
    const comments = el("button", "review-button", "Open comments");
    comments.type = "button";
    comments.addEventListener("click", function () { openDrawer(); });
    bar.append(reviewed, comments);
    main.appendChild(bar);
  }

  function newContentList(hubId) {
    const buckets = Object.values((state.rollup && state.rollup.newContent) || {})
      .filter(function (bucket) {
        return !hubId || (bucket.hubs || []).includes(hubId);
      });
    if (!buckets.length) return null;
    const section = el("section", "review-new-content");
    section.appendChild(el("h2", "", "New content awaiting review"));
    const list = el("ul", "review-dashboard-list");
    buckets.forEach(function (bucket) {
      const action = bucket.actions[0];
      const item = el("li");
      const link = el("a", "", bucket.title);
      link.href = Core.comparisonUrl(
        "atom.html?id=" + encodeURIComponent(action.atomId),
        action.issueNumber
      );
      item.appendChild(link);
      item.appendChild(el(
        "span",
        "review-status",
        "Ready for your review · " + bucket.count +
          (bucket.count === 1 ? " action" : " actions")
      ));
      list.appendChild(item);
    });
    section.appendChild(list);
    return section;
  }

  function renderDashboard(data) {
    if (state.composition !== "index" || document.querySelector(".review-dashboard")) return;
    const comments = new Map();
    (data.threads || data.comments || []).forEach(function (item) {
      const existing = comments.get(item.atomId) || { open: 0, ready: 0, readyThread: null };
      existing.open += 1;
      if (item.ready) {
        existing.ready += 1;
        if (!existing.readyThread) existing.readyThread = item;
      }
      comments.set(item.atomId, existing);
    });
    const rows = (state.pack.atoms || []).map(function (atom) {
      const baseline = (data.baselines || {})[atom.id];
      const discussion = comments.get(atom.id);
      let status = "Not reviewed";
      if (baseline && baseline.contentHash === atom.contentHash) status = "Reviewed";
      if (baseline && baseline.contentHash !== atom.contentHash) status = "Changed since review";
      if (discussion && discussion.open) status = "Open comments";
      if (discussion && discussion.ready) status = "Ready for your review";
      return { atom, status, discussion };
    });
    const panel = el("section", "review-dashboard");
    panel.appendChild(el("h2", "", "Review dashboard"));
    const newContent = newContentList("");
    if (newContent) panel.appendChild(newContent);
    const filter = el("select", "review-dashboard-filter");
    const all = el("option", "", "All hubs");
    all.value = "";
    filter.appendChild(all);
    (state.pack.hubs || []).forEach(function (hub) {
      const option = el("option", "", hub.title);
      option.value = hub.id;
      filter.appendChild(option);
    });
    panel.appendChild(filter);
    const next = el("button", "review-button", "Next changed item");
    next.type = "button";
    next.addEventListener("click", function () {
      const item = rows.find(function (row) {
        return row.status === "Changed since review" &&
          (!filter.value || (row.atom.hubs || []).includes(filter.value));
      });
      if (item) location.href = "atom.html?id=" + encodeURIComponent(item.atom.id) + "&review=1";
    });
    panel.appendChild(next);
    const list = el("ul", "review-dashboard-list");
    function paint() {
      list.textContent = "";
      rows
        .filter(function (row) {
          return !filter.value || (row.atom.hubs || []).includes(filter.value);
        })
        .forEach(function (row) {
          const item = el("li");
          const link = el("a", "", row.atom.title);
          const readyThread = row.discussion && row.discussion.readyThread;
          link.href = Core.comparisonUrl(
            "atom.html?id=" + encodeURIComponent(row.atom.id),
            readyThread ? readyThread.number : "",
            readyThread ? readyThread.blockId : ""
          );
          if (!readyThread) {
            link.href = "atom.html?id=" + encodeURIComponent(row.atom.id) + "&review=1";
          }
          item.appendChild(link);
          item.appendChild(el("span", "review-status", row.status));
          list.appendChild(item);
        });
    }
    filter.addEventListener("change", paint);
    paint();
    panel.appendChild(list);
    const target = document.getElementById("hubs") || document.querySelector(".help-shell");
    target.parentNode.insertBefore(panel, target);
  }

  function renderRollup(data) {
    if (!/^hub:|^article:/.test(state.composition)) return;
    const comments = new Map();
    (data.threads || data.comments || []).forEach(function (item) {
      const existing = comments.get(item.atomId) || { open: 0, ready: 0 };
      existing.open += 1;
      if (item.ready) existing.ready += 1;
      comments.set(item.atomId, existing);
    });
    const links = Array.from(document.querySelectorAll('a[href*="atom.html?id="]'));
    const counts = {};
    links.forEach(function (link) {
      const atomId = new URL(link.href, location.href).searchParams.get("id");
      const atom = (state.pack.atoms || []).find(function (item) { return item.id === atomId; });
      if (!atom) return;
      const baseline = (data.baselines || {})[atomId];
      const thread = comments.get(atomId);
      let status = "Not reviewed";
      if (baseline && baseline.contentHash === atom.contentHash) status = "Reviewed";
      if (baseline && baseline.contentHash !== atom.contentHash) status = "Changed since review";
      if (thread && thread.open) status = "Open comments";
      if (thread && thread.ready) status = "Ready for your review";
      counts[status] = (counts[status] || 0) + 1;
      link.appendChild(el("span", "review-status", status));
    });
    const summary = el(
      "div",
      "review-rollup",
      Object.keys(counts).map(function (key) { return key + ": " + counts[key]; }).join(" · ")
    );
    const main = document.getElementById("main");
    if (main) {
      main.insertBefore(summary, main.firstChild);
      const hubId = state.composition.indexOf("hub:") === 0
        ? state.composition.slice(4)
        : "";
      const newContent = newContentList(hubId);
      if (newContent) {
        const topics = main.querySelector(".atom-list");
        if (topics) topics.insertAdjacentElement("afterend", newContent);
        else main.appendChild(newContent);
      }
    }
  }

  async function refresh(focusId, focusReply) {
    const values = await Promise.all([
      api("item", {
        headers: { "X-Help-Composition": state.composition },
      }),
      api("dashboard"),
    ]);
    const value = values[0];
    state.dashboard = values[1];
    state.threads = value.threads || [];
    state.baseline = value.baseline || null;
    state.rollup = Core.actionableHierarchy(state.pack, state.dashboard);
    markChanges();
    renderAttentionHierarchy();
    renderDashboard(state.dashboard);
    renderRollup(state.dashboard);
    if (state.drawer && state.drawer.classList.contains("is-open")) {
      renderDrawer(focusId || state.activeThread);
      if (focusReply) {
        const reply = state.drawer.querySelector(
          '[data-issue="' + String(focusId) + '"] .review-reply-composer textarea'
        );
        if (reply) reply.focus();
      }
    }
    if (!state.deepLinkApplied) {
      state.deepLinkApplied = true;
      applyDeepLink();
    }
  }

  function deactivate() {
    document.documentElement.classList.remove("review-mode");
    closeDrawer();
    closeComparison();
    document.querySelectorAll(
      ".review-block-comment,.review-anchor-marker,.review-change-banner,.review-change-nav,.review-diff,.review-atom-actions,.review-dashboard,.review-rollup,.review-new-content"
    ).forEach(function (node) { node.remove(); });
    document.querySelectorAll(".review-alert-badge:not(.review-global-count),#review-changed-or-removed")
      .forEach(function (node) { node.remove(); });
    restoreReviewLinks();
    if (state.toggleBadge) state.toggleBadge.hidden = true;
    if (state.liveRegion) state.liveRegion.textContent = "";
    document.querySelectorAll("[data-help-review-control]").forEach(function (node) {
      delete node.dataset.helpReviewControl;
    });
    document.querySelectorAll(".review-changed").forEach(function (node) {
      node.classList.remove("review-changed");
    });
  }

  function activate() {
    if (!Core.privateReviewActive(state.session, state.enabled)) return;
    document.documentElement.classList.add("review-mode");
    createDrawer();
    addBlockControls();
    addReviewActions();
    selectionToolbar();
    refresh().catch(showError);
  }

  function showError(error) {
    const notice = el("div", "review-error", error.message || String(error));
    notice.setAttribute("role", "alert");
    document.body.appendChild(notice);
    setTimeout(function () { notice.remove(); }, 8000);
  }

  async function boot(event) {
    state.pack = event && event.detail && event.detail.pack
      ? event.detail.pack : await window.HelpApp.loadPack();
    state.composition = compositionIdentity();
    try {
      state.session = await api("session");
    } catch (error) {
      if (new URLSearchParams(location.search).has("review")) showError(error);
      return;
    }
    if (!state.session.authenticated) {
      loginPrompt();
      return;
    }
    state.enabled = sessionStorage.getItem("helpReviewEnabled") !== "false";
    createToggle();
    if (state.enabled) activate();
  }

  document.addEventListener("help:mounted", boot, { once: true });
  document.addEventListener("keydown", function (event) {
    if (event.key === "Escape" && state.comparison) {
      closeComparison();
      return;
    }
    if (event.key === "Escape" && state.drawer && state.drawer.classList.contains("is-open")) {
      closeDrawer();
    }
  });
})();
