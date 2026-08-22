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
    drawerMode: "browse",
    previewHideTimer: null,
    composerAnchorRect: null,
    composerScrollParents: [],
    composerRedrawBound: null,
    atomActions: null,
    threadCache: Object.create(null),
    refreshGeneration: 0,
    // Atoms hydrated from private After snapshots (not in the published pack).
    newAtomIds: Object.create(null),
  };

  function timingLog(label, startedAt, extra) {
    const ms = Math.round(performance.now() - startedAt);
    const suffix = extra ? " " + extra : "";
    console.info("[help-review-timing] " + label + " " + ms + "ms" + suffix);
  }

  function cacheThreads(composition, threads) {
    if (!composition) return;
    state.threadCache[composition] = {
      threads: threads || [],
      at: Date.now(),
    };
  }

  function cachedThreads(composition) {
    const hit = composition && state.threadCache[composition];
    if (!hit) return null;
    // Session-scoped cache — reuse across atom revisits in this tab.
    return hit.threads;
  }

  function applyThreads(threads, options) {
    const incoming = threads || [];
    const seen = Object.create(null);
    incoming.forEach(function (thread) {
      if (thread && thread.number != null) seen[Number(thread.number)] = true;
    });
    // Keep optimistic creates the GitHub list has not echoed yet so marks
    // and Browse-all stay correct without waiting on a full refetch.
    const preserved = (state.threads || []).filter(function (thread) {
      return thread &&
        thread._optimistic &&
        thread.number != null &&
        !seen[Number(thread.number)];
    });
    state.threads = incoming.map(function (thread) {
      if (!thread || typeof thread !== "object") return thread;
      const copy = Object.assign({}, thread);
      delete copy._optimistic;
      return copy;
    }).concat(preserved);
    cacheThreads(state.composition, state.threads);
    if (!options || options.paintMarks !== false) {
      markAnchors();
    }
  }

  function upsertLocalThread(thread) {
    if (!thread || thread.number == null) return null;
    const local = Object.assign({}, thread, {
      _optimistic: true,
      commentsLoaded: thread.commentsLoaded !== false,
      comments: Array.isArray(thread.comments) ? thread.comments : [],
    });
    state.threads = (state.threads || []).filter(function (entry) {
      return Number(entry.number) !== Number(local.number);
    });
    state.threads.unshift(local);
    cacheThreads(state.composition, state.threads);

    if (state.dashboard) {
      const summary = {
        number: local.number,
        state: local.state,
        awaitingCarl: local.awaitingCarl,
        awaitingAgent: local.awaitingAgent,
        annotation: local.annotation,
      };
      state.dashboard.threads = (state.dashboard.threads || []).filter(function (entry) {
        return Number(entry.number) !== Number(local.number);
      });
      state.dashboard.threads.unshift(summary);
      state.rollup = Core.actionableHierarchy(state.pack, state.dashboard);
      renderAttentionHierarchy();
    } else {
      markAnchors();
    }
    return local;
  }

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

  // Native title (hover) + aria-description (assistive tech) for review controls.
  function setControlHint(node, hint) {
    if (!node || !hint) return node;
    node.setAttribute("title", hint);
    node.setAttribute("aria-description", hint);
    return node;
  }

  const HINTS = {
    reviewToggleOn:
      "Turn Review Mode off and hide review tools. Your reading view stays.",
    reviewToggleOff:
      "Turn Review Mode on so you can mark topics reviewed, leave comments, and compare changes.",
    reviewCountBadge:
      "Open the list of Help hubs that still need your review attention.",
    startLocalReview: "Sign in locally so you can use Help Review Mode.",
    signInGithub: "Sign in with GitHub so you can use Help Review Mode.",
    drawerRefresh: "Reload review conversations from GitHub.",
    drawerClose: "Close the review conversations panel.",
    sendReply: "Post your reply to this review conversation.",
    resolveThread:
      "Accept this Ready fix. Removes the on-page mark and attention badge. Publishing the Help change stays a separate step.",
    deleteThread:
      "Delete this conversation. Removes the on-page mark and attention badge. GitHub keeps the history.",
    viewOnGithub: "Open this conversation on GitHub in a new tab.",
    compareFullAtom: "Open the full before-and-after comparison for this topic.",
    openUpdatedAtom: "Open the updated Help topic.",
    updatedOnly: "Show only the updated version, like normal reading.",
    sideBySide: "Show the published and updated versions next to each other.",
    inlineDiff: "Show published and updated text mixed together with changes marked.",
    mobileBefore: "Show the published (Before) side on this narrow screen.",
    mobileAfter: "Show the updated (After) side on this narrow screen.",
    syncScrolling: "Keep both panes scrolling together in side-by-side view.",
    highlightChanges: "Turn change markings on or off in the Updated-only view.",
    previousChange: "Jump to the previous changed block in this comparison.",
    nextChange: "Jump to the next changed block in this comparison.",
    returnToAtom: "Close the comparison and go back to the normal topic view.",
    mediaComment: "Leave a review comment on this diagram or media.",
    fixThis: "Start a fix request for the selected text so it can be updated.",
    discussThis: "Start a discussion about the selected text, without asking for a fix yet.",
    replaceThis: "Replace the selected text immediately in Help. Creates a closed audit issue; does not queue Build.",
    composerCancel: "Close this comment box without posting.",
    createThread: "Post this as a new review conversation on GitHub.",
    applyReplace: "Apply this replacement to the topic text now.",
    markReviewed: "Approve this topic’s review session for the current content.",
    startReview: "Open a review session on this topic. Does not change other topics.",
    approveAtom:
      "Mark this topic Approved. Blocked while open Fix this or Ready remain; Discuss may remain.",
    browseAll:
      "List every review conversation on this topic. Secondary — prefer the marked text.",
    openThread: "Open this conversation alone in the side panel.",
    showChanges: "Open a comparison of the published topic against the proposed update.",
    build:
      "Handle open Fix this comments on this topic: draft a Help PR + preview so you can Show changes. Does not publish live. Usually ~10–15 minutes — refresh when Ready appears.",
    cancelBuild:
      "Cancel the queued or in-progress Build for this topic and take the turn back. Open Fix this threads stay In review.",
    publish:
      "Ship Approved-but-unpublished Help batches to live Help. Lives on home while Review Mode is on. Usually ~3–8 minutes.",
    fixItNow:
      "Turn this discussion into a Fix this request, using the conversation as the brief for the next Build.",
    newContentLink: "Open this new Help topic so you can review it.",
    markReviewedWaiting:
      "Approve is blocked while Fix this or Ready work is still open.",
    reviewedEye: "Approved — this topic’s review session is complete for the current content.",
    notReviewedEye: "Require review — new or changed since last approval.",
    needsReviewEye: "Require review — this topic needs a review session.",
    waitingAgentEye: "In review · Waiting for agent — Build or Fix this is with the agent.",
    yourTurnEye: "In review · Your turn — continue Fix / Discuss / Replace, or Approve when clean.",
    approvedEye: "Approved — steady state for this topic.",
    requireReviewEye: "Require review — start a session or leave a Fix / Discuss / Replace.",
  };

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
    const key = String(svgText || "");
    if (!key) return null;
    if (!sanitizeComparisonSvg.cache) sanitizeComparisonSvg.cache = new Map();
    if (sanitizeComparisonSvg.cache.has(key)) {
      return sanitizeComparisonSvg.cache.get(key).cloneNode(true);
    }
    let svg = null;
    if (window.HelpApp && window.HelpApp._test && window.HelpApp._test.sanitizeSvgMarkup) {
      svg = window.HelpApp._test.sanitizeSvgMarkup(svgText);
    } else {
      const template = document.createElement("template");
      template.innerHTML = key.trim();
      svg = template.content.querySelector("svg");
      if (svg) {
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
      }
    }
    if (svg && typeof svg.cloneNode === "function") {
      sanitizeComparisonSvg.cache.set(key, svg.cloneNode(true));
    }
    return svg;
  }

  function renderDurableDiagram(diagram, options) {
    if (window.HelpApp && typeof window.HelpApp.renderDiagramSnapshot === "function") {
      return window.HelpApp.renderDiagramSnapshot(diagram, options);
    }
    if (!diagram || !diagram.id) return document.createDocumentFragment();
    const figure = el("figure", "diagram-figure");
    figure.setAttribute("role", "group");
    figure.setAttribute("aria-label", diagram.alt || diagram.id);
    figure.dataset.helpBlockId = diagram.reviewBlockId || "";
    figure.dataset.helpContentHash = diagram.contentHash || "";
    figure.dataset.helpMediaIdentity = "diagram:" + diagram.id;
    const wrap = el("div", "diagram-wrap");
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
    const captionText = diagram.alt ||
      "Interactive diagram — tap a region for a related topic.";
    figure.dataset.reviewSnapshot = Core.normalize(captionText);
    const caption = document.createElement("figcaption");
    caption.className = "diagram-caption";
    caption.setAttribute("data-help-media-caption", "1");
    caption.textContent = captionText;
    figure.appendChild(wrap);
    figure.appendChild(caption);
    return figure;
  }

  function loginPrompt() {
    if (!new URLSearchParams(location.search).has("review")) return;
    const box = el("aside", "review-login");
    box.setAttribute("aria-label", "Help Review Mode");
    box.appendChild(el("strong", "", "Help Review Mode"));
    box.appendChild(el("p", "", "Sign in as an approved myclick-help collaborator."));
    const local = location.hostname === "localhost" || location.hostname === "127.0.0.1";
    const link = el("a", "review-button", local ? "Start local review" : "Sign in with GitHub");
    link.href = API + "?action=login&returnTo=" + encodeURIComponent(location.href);
    setControlHint(link, local ? HINTS.startLocalReview : HINTS.signInGithub);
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
      setControlHint(
        button,
        state.enabled ? HINTS.reviewToggleOn : HINTS.reviewToggleOff
      );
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
    setControlHint(countLink, HINTS.reviewCountBadge);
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

  function annotationTypeLabel(type) {
    if (type === "discuss-this") return "Discuss this";
    if (type === "replace-this") return "Replace this";
    return "Fix this";
  }

  function annotationTypeKey(type) {
    if (type === "discuss-this") return "discuss";
    if (type === "replace-this") return "replace";
    return "fix";
  }

  function createDrawer() {
    if (state.drawer) return;
    const drawer = el("aside", "review-drawer");
    drawer.id = "help-review-drawer";
    drawer.setAttribute("aria-label", "Review conversations");
    drawer.setAttribute("aria-hidden", "true");
    drawer.tabIndex = -1;
    const head = el("div", "review-drawer-head");
    const titles = el("div", "review-drawer-titles");
    titles.appendChild(el("h2", "", "Review"));
    titles.appendChild(el("p", "review-drawer-sub", ""));
    head.appendChild(titles);
    const headActions = el("div", "review-actions");
    const reload = el("button", "review-icon-button", "Refresh");
    reload.type = "button";
    setControlHint(reload, HINTS.drawerRefresh);
    reload.addEventListener("click", function () {
      reload.disabled = true;
      reload.textContent = "Refreshing…";
      refresh(state.activeThread)
        .catch(showError)
        .finally(function () {
          reload.disabled = false;
          reload.textContent = "Refresh";
          setControlHint(reload, HINTS.drawerRefresh);
        });
    });
    headActions.appendChild(reload);
    const close = el("button", "review-icon-button", "Close");
    close.type = "button";
    setControlHint(close, HINTS.drawerClose);
    close.addEventListener("click", closeDrawer);
    headActions.appendChild(close);
    head.appendChild(headActions);
    drawer.appendChild(head);
    drawer.appendChild(el("div", "review-drawer-body"));
    document.body.appendChild(drawer);
    state.drawer = drawer;
  }

  function syncReviewRailOpen() {
    const drawerOpen = Boolean(state.drawer && state.drawer.classList.contains("is-open"));
    const composerOpen = document.body.classList.contains("review-composer-open");
    document.body.classList.toggle("review-rail-open", drawerOpen || composerOpen);
  }

  function openDrawer(threadId) {
    createDrawer();
    closePreview();
    closeComposer();
    state.lastFocus = document.activeElement;
    state.drawer.classList.add("is-open");
    state.drawer.setAttribute("aria-hidden", "false");
    syncReviewRailOpen();
    if (threadId) {
      state.drawerMode = "scoped";
      state.activeThread = threadId;
    } else {
      state.drawerMode = "browse";
      state.activeThread = null;
    }
    renderDrawer(threadId);
    state.drawer.focus();
    enrichDrawerThreads(threadId).catch(showError);
  }

  function threadNeedsComments(thread) {
    return Boolean(thread && thread.commentsLoaded === false);
  }

  async function enrichDrawerThreads(scopedId) {
    const started = performance.now();
    let targets = state.threads || [];
    if (scopedId) {
      targets = targets.filter(function (thread) {
        return Number(thread.number) === Number(scopedId);
      });
    } else {
      // Browse-all: hydrate open threads first so timelines fill in quickly.
      targets = targets.filter(function (thread) {
        return thread && thread.state === "open";
      });
    }
    const pending = targets.filter(threadNeedsComments);
    if (!pending.length) return;
    await Promise.all(pending.map(function (thread) {
      return api("thread", { query: { issue: thread.number } }).then(function (result) {
        if (!result || !result.thread) return;
        const index = state.threads.findIndex(function (entry) {
          return Number(entry.number) === Number(result.thread.number);
        });
        if (index >= 0) state.threads[index] = result.thread;
        else state.threads.push(result.thread);
      });
    }));
    cacheThreads(state.composition, state.threads);
    timingLog("enrichDrawerThreads", started, "count=" + pending.length);
    if (state.drawer && state.drawer.classList.contains("is-open")) {
      renderDrawer(scopedId || null);
    }
  }

  function closeDrawer() {
    if (!state.drawer) return;
    state.drawer.classList.remove("is-open");
    state.drawer.setAttribute("aria-hidden", "true");
    state.drawerMode = "browse";
    state.activeThread = null;
    syncReviewRailOpen();
    document.querySelectorAll("mark.review-quote-highlight.is-open").forEach(function (node) {
      node.classList.remove("is-open");
    });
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
    setControlHint(submit, HINTS.sendReply);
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

  // Close the GitHub issue and drop local mark/attention chrome.
  // Used by Delete (discard) and Resolve (accept Ready fix) — same backend.
  function deleteThread(thread, control) {
    if (!thread || !control) return;
    control.disabled = true;
    const wasScoped = state.drawerMode === "scoped";
    const closedNumber = thread.number;
    api("close-thread", { method: "POST", body: { issueNumber: closedNumber } })
      .then(function () {
        // Drop locally right away so the mark/attention chrome cannot linger
        // while GitHub list endpoints catch up.
        state.threads = (state.threads || []).filter(function (entry) {
          return Number(entry.number) !== Number(closedNumber);
        });
        closePreview();
        markAnchors();
        if (state.comparison) return openComparison(closedNumber);
        if (wasScoped) closeDrawer();
        else if (state.drawer && state.drawer.classList.contains("is-open")) {
          renderDrawer(null);
        }
        return refresh(wasScoped ? null : closedNumber, false);
      })
      .catch(function (error) {
        control.disabled = false;
        showError(error);
      });
  }

  function threadCard(thread) {
    const card = el("article", "review-thread");
    card.dataset.issue = String(thread.number);
    const type = annotationTypeLabel(thread.annotation && thread.annotation.type);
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
          setControlHint(updated, HINTS.openUpdatedAtom);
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
        setControlHint(compare, HINTS.compareFullAtom);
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
      setControlHint(link, HINTS.viewOnGithub);
      actions.appendChild(link);
    }
    if (
      thread.state === "open" &&
      thread.annotation &&
      thread.annotation.type === "discuss-this"
    ) {
      const promote = el("button", "review-button review-primary", "Fix it now");
      promote.type = "button";
      setControlHint(promote, HINTS.fixItNow);
      promote.addEventListener("click", function () {
        promote.disabled = true;
        api("promote-thread", {
          method: "POST",
          body: { issueNumber: thread.number },
        })
          .then(function () {
            return refresh(thread.number, false);
          })
          .catch(function (error) {
            promote.disabled = false;
            showError(error);
          });
      });
      actions.appendChild(promote);
    }
    if (thread.state === "open") {
      const ready = thread.stateLabel === "Ready for your review";
      const del = el("button", "review-button", "Delete");
      del.type = "button";
      setControlHint(del, HINTS.deleteThread);
      del.addEventListener("click", function () {
        deleteThread(thread, del);
      });
      actions.appendChild(del);
      if (ready) {
        const resolve = el("button", "review-button", "Resolve thread");
        resolve.type = "button";
        setControlHint(resolve, HINTS.resolveThread);
        resolve.addEventListener("click", function () {
          deleteThread(thread, resolve);
        });
        actions.appendChild(resolve);
      }
    }
    if (thread.state === "open") card.appendChild(replyComposer(thread, timeline));
    card.appendChild(actions);
    return card;
  }

  function renderDrawer(focusId) {
    const body = state.drawer.querySelector(".review-drawer-body");
    body.textContent = "";
    const title = state.drawer.querySelector(".review-drawer-head h2");
    const subtitle = state.drawer.querySelector(".review-drawer-sub");
    const nodes = document.querySelectorAll("[data-help-block-id]");
    const scopedId = state.drawerMode === "scoped"
      ? (focusId || state.activeThread)
      : null;
    let threads = state.threads.slice();
    if (scopedId) {
      threads = threads.filter(function (thread) {
        return Number(thread.number) === Number(scopedId);
      });
      state.activeThread = Number(scopedId);
      const scoped = threads[0];
      const type = annotationTypeLabel(scoped && scoped.annotation && scoped.annotation.type);
      if (title) title.textContent = type + " · #" + scopedId;
      if (subtitle) {
        subtitle.textContent = "This issue only — not every comment on the topic";
      }
      state.drawer.setAttribute("aria-label", "Review conversation #" + scopedId);
    } else {
      state.activeThread = null;
      if (title) title.textContent = "All conversations";
      if (subtitle) {
        subtitle.textContent = "Every review thread on this topic";
      }
      state.drawer.setAttribute("aria-label", "All review conversations");
    }
    const anchored = [];
    const orphaned = [];
    threads.forEach(function (thread) {
      if (Core.resolveAnchor(thread.annotation, nodes)) anchored.push(thread);
      else orphaned.push(thread);
    });
    if (!threads.length) {
      body.appendChild(el(
        "p",
        "",
        scopedId
          ? "That conversation is no longer available."
          : "No review conversations on this item."
      ));
    }
    anchored.forEach(function (thread) { body.appendChild(threadCard(thread)); });
    if (orphaned.length) {
      body.appendChild(el("h3", "", "Changed or removed"));
      orphaned.forEach(function (thread) { body.appendChild(threadCard(thread)); });
    }
    if (scopedId) {
      const target = body.querySelector('[data-issue="' + String(scopedId) + '"]');
      if (target) target.scrollIntoView({ block: "nearest" });
    }
  }

  function clearQuoteHighlights() {
    document.querySelectorAll("mark.review-quote-highlight").forEach(function (mark) {
      const parent = mark.parentNode;
      if (!parent) return;
      while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
      parent.removeChild(mark);
      parent.normalize();
    });
    document.querySelectorAll(".review-media-has-comment").forEach(function (node) {
      node.classList.remove("review-media-has-comment");
      delete node.dataset.issue;
      delete node.dataset.reviewType;
      node.removeAttribute("tabindex");
    });
  }

  function highlightQuote(block, quote, issueNumber, type) {
    const needle = Core.normalize(quote || "");
    if (!block || !needle) return null;
    const textNodes = [];
    const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        const parent = node.parentElement;
        if (!parent) return NodeFilter.FILTER_REJECT;
        if (parent.closest(
          "mark.review-quote-highlight,.review-block-comment,.review-comment-preview,.review-composer-source"
        )) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    let node;
    while ((node = walker.nextNode())) {
      if (node.textContent) textNodes.push(node);
    }
    if (!textNodes.length) return null;

    const raw = textNodes.map(function (entry) { return entry.textContent || ""; }).join("");
    const rawNeedle = String(quote || "");
    let start = rawNeedle ? raw.indexOf(rawNeedle) : -1;
    let length = rawNeedle.length;
    if (start < 0 && rawNeedle) {
      start = raw.toLowerCase().indexOf(rawNeedle.toLowerCase());
    }
    if (start < 0) {
      // Quotes are stored normalized; map a normalized hit back onto raw offsets
      // so glossary/icon splits still highlight only the selected words.
      const normalizedChars = [];
      const rawIndexForNormalized = [];
      let pendingSpace = false;
      let started = false;
      for (let i = 0; i < raw.length; i += 1) {
        const ch = raw.charAt(i);
        if (/\s/.test(ch)) {
          if (started) pendingSpace = true;
          continue;
        }
        if (pendingSpace) {
          normalizedChars.push(" ");
          rawIndexForNormalized.push(i);
          pendingSpace = false;
        }
        normalizedChars.push(ch.toLowerCase());
        rawIndexForNormalized.push(i);
        started = true;
      }
      const normalized = normalizedChars.join("");
      const needleStart = normalized.indexOf(needle.toLowerCase());
      if (needleStart < 0) return null;
      start = rawIndexForNormalized[needleStart];
      const needleEnd = needleStart + needle.length - 1;
      const endRaw = rawIndexForNormalized[needleEnd];
      length = endRaw - start + 1;
    }
    if (start < 0 || length < 1) return null;

    let seen = 0;
    let startNode = null;
    let startOffset = 0;
    let endNode = null;
    let endOffset = 0;
    for (let i = 0; i < textNodes.length; i += 1) {
      const entry = textNodes[i];
      const entryLength = (entry.textContent || "").length;
      if (!startNode && start < seen + entryLength) {
        startNode = entry;
        startOffset = start - seen;
      }
      if (startNode && start + length <= seen + entryLength) {
        endNode = entry;
        endOffset = start + length - seen;
        break;
      }
      seen += entryLength;
    }
    if (!startNode || !endNode) return null;

    const mark = el("mark", "review-quote-highlight");
    mark.dataset.issue = String(issueNumber);
    mark.dataset.reviewType = annotationTypeKey(type);
    try {
      const range = document.createRange();
      range.setStart(startNode, startOffset);
      range.setEnd(endNode, endOffset);
      // extractContents works across element boundaries; surroundContents often does not.
      mark.appendChild(range.extractContents());
      range.insertNode(mark);
      return mark;
    } catch (error) {
      return null;
    }
  }

  function markerHostFor(block) {
    if (!block) return null;
    return block.namespaceURI === "http://www.w3.org/2000/svg"
      ? block.parentElement
      : block;
  }

  function oneLineSummary(thread) {
    const raw = (thread && thread.annotation && thread.annotation.comment) || "";
    const compact = Core.normalize(raw);
    if (!compact) return "Open conversation";
    return compact.length > 110 ? compact.slice(0, 107) + "…" : compact;
  }

  function ensurePreviewCard() {
    let card = document.querySelector(".review-comment-preview");
    if (card) return card;
    card = el("div", "review-comment-preview");
    card.setAttribute("role", "dialog");
    card.setAttribute("aria-label", "Comment preview");
    card.hidden = true;
    card.addEventListener("mouseenter", function () {
      clearTimeout(state.previewHideTimer);
    });
    card.addEventListener("mouseleave", hidePreviewSoon);
    document.body.appendChild(card);
    return card;
  }

  function positionNear(node, rect, preferBelow) {
    if (!node || !rect) return;
    const pad = 8;
    const width = node.offsetWidth || 328;
    const height = node.offsetHeight || 140;
    let left = rect.left;
    let top = preferBelow ? rect.bottom + 8 : rect.top - 8 - height;
    left = Math.max(pad, Math.min(left, innerWidth - width - pad));
    top = Math.max(pad, Math.min(top, innerHeight - Math.min(height, 80) - pad));
    node.style.position = "fixed";
    node.style.left = left + "px";
    node.style.top = top + "px";
  }

  function closePreview() {
    clearTimeout(state.previewHideTimer);
    const card = document.querySelector(".review-comment-preview");
    if (card) card.hidden = true;
    document.querySelectorAll(
      "mark.review-quote-highlight.is-open,.review-media-has-comment.is-open"
    ).forEach(function (node) {
      node.classList.remove("is-open");
    });
  }

  function hidePreviewSoon() {
    clearTimeout(state.previewHideTimer);
    state.previewHideTimer = setTimeout(function () {
      const card = document.querySelector(".review-comment-preview");
      if (card && card.matches(":hover")) return;
      closePreview();
    }, 180);
  }

  function showPreviewForThread(thread, anchor) {
    if (!thread || !anchor) return;
    clearTimeout(state.previewHideTimer);
    const card = ensurePreviewCard();
    const typeKey = annotationTypeKey(thread.annotation && thread.annotation.type);
    const typeLabel = annotationTypeLabel(thread.annotation && thread.annotation.type);
    card.textContent = "";
    const type = el("span", "review-preview-type " + typeKey, typeLabel);
    card.appendChild(type);
    card.appendChild(el(
      "blockquote",
      "review-preview-quote",
      thread.annotation.quote || thread.annotation.mediaIdentity || "Whole block"
    ));
    card.appendChild(el("p", "review-preview-summary", oneLineSummary(thread)));
    const metaBits = [
      authorLabel(thread.author),
      formatTime(thread.createdAt),
      "#" + thread.number,
    ].filter(Boolean);
    card.appendChild(el("p", "review-preview-meta", metaBits.join(" · ")));
    const row = el("div", "review-preview-row");
    const del = el("button", "review-button", "Delete");
    del.type = "button";
    setControlHint(del, HINTS.deleteThread);
    del.addEventListener("click", function () {
      deleteThread(thread, del);
    });
    const open = el("button", "review-button review-primary", "Open thread");
    open.type = "button";
    setControlHint(open, HINTS.openThread);
    open.addEventListener("click", function () {
      openDrawer(thread.number);
    });
    row.append(del, open);
    card.appendChild(row);
    document.querySelectorAll(
      "mark.review-quote-highlight.is-open,.review-media-has-comment.is-open"
    ).forEach(function (node) {
      node.classList.remove("is-open");
    });
    anchor.classList.add("is-open");
    card.hidden = false;
    requestAnimationFrame(function () {
      positionNear(card, anchor.getBoundingClientRect(), true);
    });
  }

  function wireCommentAnchor(anchor, thread) {
    if (!anchor || !thread) return;
    if (anchor._reviewPreviewAbort) anchor._reviewPreviewAbort.abort();
    const ac = new AbortController();
    anchor._reviewPreviewAbort = ac;
    const signal = ac.signal;
    if (!anchor.hasAttribute("tabindex")) anchor.tabIndex = 0;
    const quoteLabel = Core.normalize(
      (thread.annotation && (thread.annotation.quote || thread.annotation.mediaIdentity)) ||
      "this block"
    );
    const type = annotationTypeLabel(thread.annotation && thread.annotation.type).replace(/ this$/, "");
    anchor.setAttribute(
      "aria-label",
      type + " comment on \u201c" + quoteLabel + "\u201d"
    );
    setControlHint(
      anchor,
      type + " · " + quoteLabel + ". Click to open this thread."
    );
    anchor.addEventListener("mouseenter", function () {
      showPreviewForThread(thread, anchor);
    }, { signal: signal });
    anchor.addEventListener("mouseleave", hidePreviewSoon, { signal: signal });
    anchor.addEventListener("focus", function () {
      showPreviewForThread(thread, anchor);
    }, { signal: signal });
    anchor.addEventListener("click", function (event) {
      // Real links inside a mark keep navigation; otherwise click opens the thread.
      if (event.target && event.target.closest && event.target.closest("a[href]")) {
        return;
      }
      event.preventDefault();
      event.stopPropagation();
      closePreview();
      openDrawer(thread.number);
    }, { signal: signal });
    anchor.addEventListener("keydown", function (event) {
      if (event.key !== "Enter" && event.key !== " ") return;
      event.preventDefault();
      openDrawer(thread.number);
    }, { signal: signal });
  }

  // Sticky in-context marks for every open comment on this atom.
  // Primary path: click the mark (or Enter/Space) → scoped drawer for that issue.
  // Hover/focus still shows a summary preview with Open thread as a secondary path.
  // No #N pins — issue number lives in the preview meta only.
  // Text comments highlight the quote span only — never box the whole paragraph.
  function markAnchors() {
    closePreview();
    clearQuoteHighlights();
    if (state.composition.indexOf("atom:") !== 0) return;
    const atomId = state.composition.slice(5);
    const nodes = document.querySelectorAll("[data-help-block-id]");
    const openThreads = (state.threads || []).filter(function (thread) {
      return thread &&
        thread.state === "open" &&
        thread.annotation &&
        thread.annotation.atomId === atomId;
    });
    openThreads.forEach(function (thread) {
      const annotation = thread.annotation;
      const resolved = Core.resolveAnchor(annotation, nodes);
      if (!resolved || !resolved.block) return;
      const block = resolved.block;
      if (!block.hasAttribute("tabindex")) block.tabIndex = -1;
      const highlight = highlightQuote(
        block,
        annotation.quote,
        thread.number,
        annotation.type
      );
      if (highlight) {
        wireCommentAnchor(highlight, thread);
        return;
      }
      // Diagrams / media may have no text quote — outline the media host only.
      // Never apply this chrome to ordinary text paragraphs.
      if (!block.dataset.helpMediaIdentity && !annotation.mediaIdentity) return;
      const host = markerHostFor(block);
      if (!host) return;
      host.classList.add("review-media-has-comment");
      host.dataset.issue = String(thread.number);
      host.dataset.reviewType = annotationTypeKey(annotation.type);
      wireCommentAnchor(host, thread);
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
      diagramSlot.querySelectorAll("[data-help-media-identity^='diagram:']").forEach(function (host) {
        const diagram = diagrams.find(function (item) {
          return "diagram:" + item.id === host.dataset.helpMediaIdentity;
        });
        if (!diagram) return;
        setTrustedReviewTarget(host, {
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
      diagramHost.querySelectorAll("[data-help-media-identity^='diagram:']").forEach(function (hostNode) {
        const diagram = afterDiagrams.find(function (item) {
          return "diagram:" + item.id === hostNode.dataset.helpMediaIdentity;
        });
        if (!diagram) return;
        setTrustedReviewTarget(hostNode, {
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
    const previousHighlight = state.comparison && state.comparison.highlightChanges;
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
    overlay.dataset.mode = "updated-only";
    overlay.dataset.highlightChanges = "false";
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
      ["updated-only", "Updated only", HINTS.updatedOnly],
      ["side-by-side", "Side by side", HINTS.sideBySide],
      ["inline", "Inline diff", HINTS.inlineDiff],
    ];
    const content = el("div", "review-comparison-content");
    const panes = el("div", "review-comparison-panes");
    const inline = el("div", "review-comparison-inline-host");
    content.append(panes, inline);
    let beforePane = null;
    let afterPane = null;
    let inlineBuilt = false;

    function markThreadTargets(root) {
      if (!root) return;
      comparisonThreads.forEach(function (thread) {
        root.querySelectorAll(
          '[data-review-comparison-side="after"][data-help-block-id="' +
            CSS.escape(thread.annotation.blockId || "") + '"]'
        ).forEach(function (node) { node.classList.add("has-review-thread"); });
      });
    }

    function ensureAfterPane() {
      if (afterPane) return afterPane;
      afterPane = comparisonPane(
        "After",
        after,
        rows,
        issueNumber,
        manifest.before.source
      );
      panes.appendChild(afterPane);
      bindReviewRoot(afterPane);
      markThreadTargets(afterPane);
      return afterPane;
    }

    function ensureBeforePane() {
      if (beforePane) return beforePane;
      beforePane = comparisonPane(
        "Before",
        before,
        rows,
        issueNumber,
        manifest.before.source
      );
      if (afterPane) panes.insertBefore(beforePane, afterPane);
      else panes.appendChild(beforePane);
      return beforePane;
    }

    function ensureInline() {
      if (inlineBuilt) return;
      renderInlineComparison(inline, before, after, rows);
      bindReviewRoot(inline);
      markThreadTargets(inline);
      inlineBuilt = true;
    }

    const params = new URLSearchParams(location.search);
    const rememberedMode = previousMode ||
      params.get("compareMode") ||
      sessionStorage.getItem("helpReviewComparisonMode") ||
      "updated-only";
    const rememberedSync = previousSync == null
      ? sessionStorage.getItem("helpReviewComparisonSync") !== "false"
      : previousSync;
    const rememberedHighlight = previousHighlight == null
      ? sessionStorage.getItem("helpReviewComparisonHighlight") === "true"
      : previousHighlight;
    function updateChangeNavigation() {
      const highlightOn = overlay.dataset.highlightChanges === "true";
      const readingClean = overlay.dataset.mode === "updated-only" && !highlightOn;
      controls.querySelectorAll("[data-change-navigation]").forEach(function (button) {
        button.hidden = isNewAtom || !changes.length || readingClean;
      });
    }
    function applyHighlight(enabled) {
      overlay.dataset.highlightChanges = enabled ? "true" : "false";
      if (state.comparison) state.comparison.highlightChanges = enabled;
      sessionStorage.setItem("helpReviewComparisonHighlight", String(enabled));
      highlight.checked = enabled;
      updateChangeNavigation();
    }
    function applyMode(mode, mobileSide) {
      const layout = Core.comparisonLayout(innerWidth, mode, mobileSide || "before");
      if (layout.mode === "inline") ensureInline();
      else if (layout.mode === "side-by-side") {
        ensureBeforePane();
        ensureAfterPane();
      } else {
        ensureAfterPane();
      }
      overlay.dataset.mode = layout.mode;
      overlay.dataset.mobileSide = mobileSide || "before";
      state.comparison.mode = layout.mode;
      if (beforePane) beforePane.hidden = !layout.showBefore;
      if (afterPane) afterPane.hidden = !layout.showAfter;
      panes.hidden = layout.mode === "inline";
      inline.hidden = layout.mode !== "inline";
      syncLabel.hidden = layout.mode !== "side-by-side";
      sync.disabled = layout.mode !== "side-by-side";
      highlightLabel.hidden = layout.mode !== "updated-only";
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
      updateChangeNavigation();
      const url = new URL(location.href);
      url.searchParams.set("review", "1");
      url.searchParams.set("compare", "1");
      url.searchParams.set("issue", String(issueNumber));
      url.searchParams.set("compareMode", layout.mode);
      history.replaceState(null, "", url.pathname + url.search + url.hash);
      if (layout.mode === "side-by-side") {
        requestAnimationFrame(function () { alignComparisonPanes(overlay, rows); });
      }
    }
    modes.forEach(function (entry) {
      const button = el("button", "review-button", entry[1]);
      button.type = "button";
      button.dataset.compareMode = entry[0];
      setControlHint(button, entry[2]);
      button.addEventListener("click", function () {
        applyMode(entry[0], overlay.dataset.mobileSide);
      });
      controls.appendChild(button);
    });
    ["before", "after"].forEach(function (side) {
      const button = el("button", "review-button review-mobile-side", side === "before" ? "Before" : "After");
      button.type = "button";
      button.dataset.mobileSide = side;
      setControlHint(button, side === "before" ? HINTS.mobileBefore : HINTS.mobileAfter);
      button.addEventListener("click", function () {
        applyMode("side-by-side", side);
      });
      controls.appendChild(button);
    });
    const syncLabel = el("label", "review-sync-toggle");
    const sync = document.createElement("input");
    sync.type = "checkbox";
    sync.checked = rememberedSync;
    setControlHint(sync, HINTS.syncScrolling);
    syncLabel.append(sync, document.createTextNode(" Sync scrolling"));
    controls.appendChild(syncLabel);
    const highlightLabel = el("label", "review-highlight-toggle");
    const highlight = document.createElement("input");
    highlight.type = "checkbox";
    highlight.checked = rememberedHighlight;
    highlight.setAttribute("aria-label", "Highlight changes");
    setControlHint(highlight, HINTS.highlightChanges);
    highlightLabel.append(highlight, document.createTextNode(" Highlight changes"));
    controls.appendChild(highlightLabel);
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
        setControlHint(button, direction ? HINTS.nextChange : HINTS.previousChange);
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
    setControlHint(close, HINTS.returnToAtom);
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
      "Approve remains on the published atom. Resolving this thread does not merge or publish the PR."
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
      highlightChanges: rememberedHighlight,
    };
    function setSync() {
      if (state.comparison.scrollSync) state.comparison.scrollSync.destroy();
      state.comparison.scrollSync = sync.checked &&
        overlay.dataset.mode === "side-by-side" &&
        beforePane &&
        afterPane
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
    highlight.addEventListener("change", function () {
      applyHighlight(highlight.checked);
    });
    applyHighlight(rememberedHighlight);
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

  function focusAction(action) {
    if (!action) return;
    // Orphan / "changed-or-removed" dump chrome was removed — Browse all covers
    // threads whose anchors no longer resolve. Skip those targets here.
    if (action.target === "changed-or-removed") return;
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

  function eyeStatus(phase) {
    const resolved = typeof phase === "boolean"
      ? (phase ? "approved" : "require-review")
      : phase;
    const wrap = el("span", "review-eye-status");
    wrap.dataset.phase = resolved;
    wrap.dataset.reviewed = resolved === "approved" || resolved === "reviewed" ? "true" : "false";
    const labels = {
      approved: "Approved",
      reviewed: "Approved",
      "require-review": "Require review",
      "needs-review": "Require review",
      "not-reviewed": "Require review",
      "your-turn": "Your turn",
      "waiting-agent": "Waiting for agent",
    };
    const hints = {
      approved: HINTS.approvedEye,
      reviewed: HINTS.approvedEye,
      "require-review": HINTS.requireReviewEye,
      "needs-review": HINTS.requireReviewEye,
      "not-reviewed": HINTS.requireReviewEye,
      "your-turn": HINTS.yourTurnEye,
      "waiting-agent": HINTS.waitingAgentEye,
    };
    wrap.setAttribute("aria-label", labels[resolved] || labels["require-review"]);
    setControlHint(wrap, hints[resolved] || HINTS.requireReviewEye);
    if (resolved === "waiting-agent") {
      wrap.innerHTML =
        '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M12 2a10 10 0 1 0 10 10A10 10 0 0 0 12 2zm1 10.6 3.5 2-.9 1.5L11 13.2V7h2z"/></svg>';
    } else if (resolved === "approved" || resolved === "reviewed") {
      wrap.innerHTML =
        '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M12 5c-5 0-9.3 3.1-11 7 1.7 3.9 6 7 11 7s9.3-3.1 11-7c-1.7-3.9-6-7-11-7zm0 12a5 5 0 1 1 0-10 5 5 0 0 1 0 10zm0-2.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5z"/></svg>';
    } else if (resolved === "your-turn") {
      wrap.innerHTML =
        '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M12 2a10 10 0 1 0 10 10A10 10 0 0 0 12 2zm-1 5h2v6h-2zm0 8h2v2h-2z"/></svg>';
    } else if (resolved === "require-review" || resolved === "needs-review" || resolved === "not-reviewed") {
      wrap.innerHTML =
        '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M12 5c-5 0-9.3 3.1-11 7 1.7 3.9 6 7 11 7 1.5 0 2.9-.3 4.2-.7l-1.7-1.7A5 5 0 0 1 7.8 9.3L6.1 7.6C7.2 6.2 9.4 5 12 5zm9.9 15.5-1.4 1.4-3.2-3.2A12.6 12.6 0 0 1 12 19c-5 0-9.3-3.1-11-7a13.5 13.5 0 0 1 4.7-5.3L2.1 3.5 3.5 2.1l18.4 18.4zM12 7a5 5 0 0 1 4.9 6.1l-1.6-1.6A2.5 2.5 0 0 0 12.5 8.7L12 7z"/></svg>';
    } else {
      wrap.innerHTML =
        '<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M12 5c-5 0-9.3 3.1-11 7 1.7 3.9 6 7 11 7 1.5 0 2.9-.3 4.2-.7l-1.7-1.7A5 5 0 0 1 7.8 9.3L6.1 7.6C7.2 6.2 9.4 5 12 5zm9.9 15.5-1.4 1.4-3.2-3.2A12.6 12.6 0 0 1 12 19c-5 0-9.3-3.1-11-7a13.5 13.5 0 0 1 4.7-5.3L2.1 3.5 3.5 2.1l18.4 18.4zM12 7a5 5 0 0 1 4.9 6.1l-1.6-1.6A2.5 2.5 0 0 0 12.5 8.7L12 7z"/></svg>';
    }
    return wrap;
  }

  function atomLifecycle(atomId, options) {
    const build = state.atomActions && state.atomActions.build;
    const buildStatus =
      currentAtomId() === atomId && build ? build.status : null;
    const isNewContent = Boolean(
      (state.rollup && state.rollup.newContent && state.rollup.newContent[atomId]) ||
      (state.newAtomIds && state.newAtomIds[atomId])
    );
    return Core.resolveAtomLifecycle(atomId, state.pack, state.dashboard, Object.assign({
      buildStatus: buildStatus,
      isNewContent: isNewContent,
    }, options || {}));
  }

  function atomIsReviewed(atomId) {
    return atomLifecycle(atomId).status === "approved";
  }

  function atomHasAwaitingAgent(atomId) {
    return atomLifecycle(atomId).phase === "waiting-agent";
  }

  function atomReviewPhase(atomId) {
    return atomLifecycle(atomId).phase;
  }

  function applyLifecycleLocally(atomId, lifecycle) {
    if (!atomId || !lifecycle) return;
    if (!state.dashboard) state.dashboard = { baselines: {}, threads: [] };
    if (!state.dashboard.baselines) state.dashboard.baselines = {};
    const previous = state.dashboard.baselines[atomId] || {};
    state.dashboard.baselines[atomId] = Object.assign({}, previous, lifecycle, {
      atomId: atomId,
    });
    state.rollup = Core.actionableHierarchy(state.pack, state.dashboard);
  }

  function clearOverlayChrome() {
    document.querySelectorAll(
      ".review-alert-badge:not(.review-global-count),#review-changed-or-removed,.review-change-nav,.review-new-content,.review-new-content-item,.review-eye-status,.review-atom-status"
    ).forEach(function (node) { node.remove(); });
    restoreReviewLinks();
  }

  function primaryHubForArticle(article) {
    const counts = {};
    (article.atomIds || []).forEach(function (id) {
      const atom = (state.pack.atoms || []).find(function (item) {
        return item.id === id;
      });
      ((atom && atom.hubs) || []).forEach(function (hubId) {
        counts[hubId] = (counts[hubId] || 0) + 1;
      });
    });
    return Object.keys(counts).sort(function (a, b) {
      return counts[b] - counts[a];
    })[0] || null;
  }

  function inferredArticlesForHubs(hubIds) {
    const hubs = new Set(hubIds || []);
    if (!hubs.size) return [];
    return ((state.pack && state.pack.articles) || [])
      .filter(function (article) {
        const primary = primaryHubForArticle(article);
        return primary && hubs.has(primary);
      })
      .map(function (article) { return article.id; });
  }

  function bucketArticleIds(bucket) {
    if ((bucket.articles || []).length) return bucket.articles.slice();
    return inferredArticlesForHubs(bucket.hubs || []);
  }

  function previewNavBuckets() {
    const buckets = [];
    const seen = new Set();
    Object.values((state.rollup && state.rollup.newContent) || {}).forEach(function (bucket) {
      const action = bucket.actions && bucket.actions[0];
      if (!action) return;
      const atomId = action.atomId;
      seen.add(atomId);
      const life = atomLifecycle(atomId, { isNewContent: true });
      if (life.status === "approved" && life.phase === "approved") return;
      buckets.push(Object.assign({}, bucket, {
        articles: bucketArticleIds(bucket),
        count: life.phase === "waiting-agent" ? 0 : bucket.count,
        phase: life.phase,
      }));
    });
    ((state.dashboard && state.dashboard.threads) || []).forEach(function (thread) {
      const target = thread.targetAtom;
      if (!target || !target.id) return;
      if (!(thread.awaitingAgent || thread.awaitingCarl || thread.ready)) return;
      if (seen.has(target.id)) return;
      if ((state.pack.atoms || []).some(function (atom) { return atom.id === target.id; })) {
        return;
      }
      if (!thread.awaitingAgent) return;
      seen.add(target.id);
      const shell = {
        count: 0,
        title: target.title,
        hubs: (target.hubs || []).slice(),
        articles: (target.articles || []).slice(),
        actions: [{
          atomId: target.id,
          issueNumber: thread.number,
          kind: "waiting-presence",
          target: "new-content",
        }],
        phase: "waiting-agent",
      };
      shell.articles = bucketArticleIds(shell);
      buckets.push(shell);
    });
    return buckets;
  }

  function newContentBuckets(scope) {
    const hubId = scope && scope.hubId;
    const articleId = scope && scope.articleId;
    return previewNavBuckets().filter(function (bucket) {
      if (hubId) return (bucket.hubs || []).includes(hubId);
      if (articleId) return bucketArticleIds(bucket).includes(articleId);
      return true;
    });
  }

  function newContentList(scope) {
    const buckets = newContentBuckets(scope || {});
    if (!buckets.length) return null;
    const section = el("section", "review-new-content");
    section.appendChild(el("h2", "", "New content"));
    const list = el("ul", "review-new-content-list");
    buckets.forEach(function (bucket) {
      const action = bucket.actions[0];
      const item = el("li");
      const link = el("a", "", bucket.title);
      link.href = Core.comparisonUrl(
        "atom.html?id=" + encodeURIComponent(action.atomId),
        action.issueNumber
      );
      setControlHint(link, HINTS.newContentLink);
      item.appendChild(link);
      item.appendChild(eyeStatus(bucket.phase || "require-review"));
      if (bucket.count) {
        item.appendChild(el(
          "span",
          "review-status",
          bucket.count + " waiting"
        ));
      } else if (bucket.phase === "waiting-agent") {
        item.appendChild(el("span", "review-status", "Waiting for agent"));
      } else if (bucket.phase === "your-turn") {
        item.appendChild(el("span", "review-status", "Your turn"));
      } else if (bucket.phase === "require-review") {
        item.appendChild(el("span", "review-status", "Require review"));
      }
      list.appendChild(item);
    });
    section.appendChild(list);
    return section;
  }

  function insertOutlineNewContent(outline, bucket) {
    const action = bucket.actions[0];
    const list = outline.matches && outline.matches("ul.help-outline")
      ? outline
      : outline.querySelector("ul.help-outline") || outline;
    const existing = list.querySelector(
      'a[href*="id=' + CSS.escape(action.atomId) + '"]'
    );
    if (existing) return existing;
    const link = el("a", "review-new-content-item", bucket.title);
    const parent = list.closest(".help-shell.is-path, .help-body.is-path")
      ? { kind: "article" }
      : { kind: "hub" };
    const params = new URLSearchParams(location.search);
    let href = "atom.html?id=" + encodeURIComponent(action.atomId);
    if (params.get("article")) {
      href += "&article=" + encodeURIComponent(params.get("article"));
    } else if (params.get("hub")) {
      href += "&hub=" + encodeURIComponent(params.get("hub"));
    } else if (parent.kind === "hub" && (bucket.hubs || [])[0]) {
      href += "&hub=" + encodeURIComponent(bucket.hubs[0]);
    } else if ((bucketArticleIds(bucket) || [])[0]) {
      href += "&article=" + encodeURIComponent(bucketArticleIds(bucket)[0]);
    }
    link.href = Core.comparisonUrl(href, action.issueNumber);
    setControlHint(link, HINTS.newContentLink);
    const li = el("li");
    li.appendChild(link);
    const afterId = "first-open";
    const afterLink = list.querySelector(
      'a[href*="id=' + CSS.escape(afterId) + '"]'
    );
    if (afterLink && afterLink.closest("li")) {
      afterLink.closest("li").insertAdjacentElement("afterend", li);
    } else {
      list.appendChild(li);
    }
    return link;
  }

  function injectNewContentIntoOutline(scope) {
    const outlines = document.querySelectorAll(".help-outline");
    if (!outlines.length) return false;
    const buckets = newContentBuckets(scope || {});
    if (!buckets.length) return false;
    let injected = false;
    outlines.forEach(function (outline) {
      buckets.forEach(function (bucket) {
        insertOutlineNewContent(outline, bucket);
        injected = true;
      });
    });
    return injected;
  }

  function decorateOutlineAtom(link) {
    if (!link || link.querySelector(".review-eye-status")) return;
    const atomId = new URL(link.href, location.href).searchParams.get("id");
    if (!atomId) return;
    const isNewContent = link.classList.contains("review-new-content-item") ||
      Boolean(link.closest(".review-new-content"));
    const phase = isNewContent
      ? (function () {
        const bucket = previewNavBuckets().find(function (item) {
          return item.actions[0] && item.actions[0].atomId === atomId;
        });
        return (bucket && bucket.phase) || atomReviewPhase(atomId);
      }())
      : atomReviewPhase(atomId);
    link.appendChild(eyeStatus(phase));
    const bucket = state.rollup && state.rollup.atoms && state.rollup.atoms[atomId];
    if (!bucket || !bucket.count || link.querySelector(".review-alert-badge")) return;
    if (!isNewContent && !link.dataset.reviewOriginalHref) {
      const first = bucket.actions[0];
      link.dataset.reviewOriginalHref = link.getAttribute("href");
      link.href = reviewUrl(link.href, {
        focus: first.target,
        issue: first.issueNumber || "",
      });
    }
    link.appendChild(alertBadge(
      bucket.count,
      Core.badgeValue(bucket.count).label + " in this topic"
    ));
  }

  function decorateOutlineAtoms() {
    document.querySelectorAll(
      '.help-outline a[href*="atom.html?id="], a.review-new-content-item'
    ).forEach(decorateOutlineAtom);
  }

  function renderAtomStatusChrome() {
    if (state.composition.indexOf("atom:") !== 0 || !state.rollup) return;
    const atomId = state.composition.slice(5);
    const statusHost = document.querySelector(".review-atom-actions-primary");
    if (!statusHost) return;
    statusHost.querySelectorAll(".review-atom-status").forEach(function (node) {
      node.remove();
    });
    const phase = atomReviewPhase(atomId);
    const status = el("span", "review-atom-status");
    status.appendChild(eyeStatus(phase));
    const phaseLabel = Core.lifecyclePhaseLabel(phase);
    if (phase !== "approved") {
      status.appendChild(el("span", "review-status-label", phaseLabel));
    }
    const atomBucket = state.rollup.atoms[atomId];
    if (atomBucket && atomBucket.count) {
      status.appendChild(alertBadge(
        atomBucket.count,
        Core.badgeValue(atomBucket.count).label + " in this topic"
      ));
    }
    statusHost.insertBefore(status, statusHost.firstChild);
  }

  function renderAttentionHierarchy() {
    clearOverlayChrome();
    if (!state.rollup) return;
    if (state.toggleBadge) {
      const globalValue = Core.badgeValue(state.rollup.total);
      state.toggleBadge.textContent = globalValue.text;
      state.toggleBadge.setAttribute("aria-label", globalValue.label + ". Open affected Help hubs.");
      state.toggleBadge.hidden = state.rollup.total < 1 || !state.enabled;
    }
    announceCount();
    addHomePublishActions();

    if (state.composition === "index") {
      document.querySelectorAll(".hub-tile").forEach(function (link) {
        if (link.classList.contains("path-tile")) return;
        const hrefUrl = new URL(link.href, location.href);
        const hubId = link.dataset.hubId ||
          hrefUrl.searchParams.get("hub") ||
          hrefUrl.searchParams.get("id");
        const bucket = state.rollup.hubs[hubId];
        const waiting = previewNavBuckets().some(function (item) {
          return (item.hubs || []).includes(hubId) && item.phase === "waiting-agent";
        });
        if ((!bucket || !bucket.count) && !waiting) return;
        if (bucket && bucket.count) {
          link.dataset.reviewOriginalHref = link.getAttribute("href");
          link.href = reviewUrl(link.href, { attention: 1 });
          link.appendChild(alertBadge(
            bucket.count,
            Core.badgeValue(bucket.count).label + " in " +
              ((state.pack.hubs || []).find(function (hub) { return hub.id === hubId; }) || {}).title
          ));
        } else if (waiting) {
          link.appendChild(eyeStatus("waiting-agent"));
        }
      });
      document.querySelectorAll(".path-tile, .hub-tile[data-article-id]").forEach(function (link) {
        const hrefUrl = new URL(link.href, location.href);
        const articleId = link.dataset.articleId ||
          hrefUrl.searchParams.get("article") ||
          hrefUrl.searchParams.get("id");
        const bucket = (state.rollup.articles || {})[articleId];
        const waiting = previewNavBuckets().some(function (item) {
          return bucketArticleIds(item).includes(articleId) &&
            item.phase === "waiting-agent";
        });
        if ((!bucket || !bucket.count) && !waiting) return;
        if (bucket && bucket.count) {
          link.dataset.reviewOriginalHref = link.getAttribute("href");
          link.href = reviewUrl(link.href, { attention: 1 });
          link.appendChild(alertBadge(
            bucket.count,
            Core.badgeValue(bucket.count).label + " in this reading path"
          ));
        } else if (waiting) {
          link.appendChild(eyeStatus("waiting-agent"));
        }
      });
      if (!document.querySelector(".review-new-content")) {
        const newContent = newContentList({});
        if (newContent) {
          const hubs = document.getElementById("hubs");
          const target = hubs || document.getElementById("main") ||
            document.querySelector(".help-shell");
          if (target) {
            if (hubs) hubs.insertAdjacentElement("beforebegin", newContent);
            else target.insertBefore(newContent, target.firstChild);
          }
        }
      }
      return;
    }

    if (/^hub:|^article:/.test(state.composition)) {
      const hubId = state.composition.indexOf("hub:") === 0
        ? state.composition.slice(4)
        : "";
      const articleId = state.composition.indexOf("article:") === 0
        ? state.composition.slice(8)
        : "";
      if (!injectNewContentIntoOutline({ hubId: hubId, articleId: articleId })) {
        const newContent = newContentList({ hubId: hubId, articleId: articleId });
        if (newContent) {
          const topics = document.querySelector(".atom-list");
          const main = document.getElementById("main");
          if (topics) topics.insertAdjacentElement("afterend", newContent);
          else if (main) main.appendChild(newContent);
        }
      }
      document.querySelectorAll('a[href*="atom.html?id="]').forEach(decorateOutlineAtom);
      return;
    }

    if (state.composition.indexOf("atom:") === 0) {
      // Atom chrome: in-context quote marks + Browse all only.
      // No top "Changed or removed" dump bar / Previous–Next attention strip.
      markAnchors();
      renderAtomStatusChrome();

      // Two-panel outline: status + badge sibling atoms; keep Review drawer on the right.
      const params = new URLSearchParams(location.search);
      const hubId = params.get("hub") || "";
      const articleId = params.get("article") || "";
      if (hubId || articleId) {
        injectNewContentIntoOutline({ hubId: hubId, articleId: articleId });
        decorateOutlineAtoms();
      }
    }
  }

  function applyDeepLink() {
    const params = new URLSearchParams(location.search);
    const issue = Number(params.get("issue"));
    const focus = params.get("focus");
    // Never auto-open the comparison overlay. Land on the normal atom with
    // review chrome; comparison is opt-in via Show changes.
    if (params.get("compare") === "1") {
      const url = new URL(location.href);
      url.searchParams.delete("compare");
      url.searchParams.delete("compareMode");
      history.replaceState(null, "", url.pathname + url.search + url.hash);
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

  // Captions are HTML figcaption/p.diagram-caption (selectable). SVG whiteboard
  // labels are not reliable selection targets in browsers — keep them visual-only.
  function mediaCaptionSelector() {
    return [
      ".diagram-caption",
      "figcaption",
      ".media-caption",
      ".image-caption",
      "[data-help-media-caption]",
    ].join(",");
  }

  function reviewTargetFromOrigin(origin) {
    if (!origin || typeof origin.closest !== "function") {
      return { block: null, caption: null };
    }
    const caption = origin.closest(mediaCaptionSelector());
    if (caption) {
      let host = caption.closest("[data-help-block-id][data-help-media-identity]");
      if (!host) {
        const prev = caption.previousElementSibling;
        if (prev && prev.hasAttribute("data-help-block-id")) host = prev;
      }
      if (!host && caption.parentElement) {
        host = caption.parentElement.querySelector(
          "[data-help-block-id][data-help-media-identity]"
        );
      }
      if (!host) host = caption.closest("[data-help-block-id]");
      return { block: host, caption: caption };
    }
    const mediaHost = origin.closest(
      "[data-help-block-id][data-help-media-identity], .diagram-figure, .diagram-wrap"
    );
    if (mediaHost) {
      const host = mediaHost.closest("[data-help-block-id]") || mediaHost;
      const hostCaption = host.querySelector(mediaCaptionSelector()) ||
        (host.parentElement && host.parentElement.querySelector(mediaCaptionSelector()));
      return { block: host, caption: hostCaption };
    }
    return {
      block: origin.closest("[data-help-block-id]"),
      caption: null,
    };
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
        block.classList.contains("diagram-figure") ||
        block.classList.contains("diagram-wrap") ||
        block.classList.contains("concept-icon");
      if (!isMedia) return;
      if (!block.dataset.reviewSnapshot) {
        block.dataset.reviewSnapshot = Core.normalize(
          block.getAttribute("aria-label") || ""
        ) || mediaIdentity;
      }
      const label = block.getAttribute("aria-label") ||
        (mediaIdentity ? mediaIdentity.replace(/^[^:]+:/, "") : "this media");
      const button = el("button", "review-block-comment review-media-comment", "Comment");
      button.type = "button";
      button.tabIndex = 0;
      button.setAttribute("aria-label", "Comment on " + label);
      setControlHint(button, HINTS.mediaComment);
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
      // pointerdown on a toolbar button must not rebuild the toolbar on the
      // following mouseup — replacing the button destroys the click target
      // (caption selections often keep a live Range through the press).
      toolbar.addEventListener("pointerdown", function (event) {
        event.preventDefault();
        toolbar.dataset.interacting = "1";
      });
      toolbar.addEventListener("pointerup", function () {
        setTimeout(function () { delete toolbar.dataset.interacting; }, 0);
      });
      toolbar.addEventListener("pointercancel", function () {
        delete toolbar.dataset.interacting;
      });
      document.body.appendChild(toolbar);
    }
    if (state.selectionBound) return;
    state.selectionBound = true;

    function nodeFromEventTarget(target) {
      if (!target) return null;
      if (target.nodeType === Node.ELEMENT_NODE) return target;
      return target.parentElement || null;
    }

    function refreshToolbar(event) {
      if (!state.enabled) {
        toolbar.hidden = true;
        toolbar.textContent = "";
        return;
      }
      // Keep existing buttons mounted for the full press→click sequence.
      if (toolbar.dataset.interacting === "1") return;
      const selection = getSelection();
      let origin = selection && selection.anchorNode &&
        (selection.anchorNode.nodeType === Node.ELEMENT_NODE
          ? selection.anchorNode
          : selection.anchorNode.parentElement);
      // mouseup on SVG <text> can leave a useless/empty Selection in WebKit —
      // fall back to the event target so picture-label drags still resolve.
      if (event && event.type === "mouseup") {
        const eventOrigin = nodeFromEventTarget(event.target);
        if (
          eventOrigin &&
          typeof eventOrigin.closest === "function" &&
          eventOrigin.closest(".review-selection-toolbar")
        ) {
          return;
        }
        const eventTarget = reviewTargetFromOrigin(eventOrigin);
        const selectionTarget = reviewTargetFromOrigin(origin);
        if (eventTarget.block && (
          !selectionTarget.block ||
          eventTarget.caption ||
          (eventOrigin && eventOrigin.closest && (
            eventOrigin.closest("text") ||
            (eventOrigin.namespaceURI === "http://www.w3.org/2000/svg" &&
              eventOrigin.tagName === "text")
          ))
        )) {
          origin = eventOrigin || origin;
        }
      }
      const target = reviewTargetFromOrigin(origin);
      const block = target.block;
      const caption = target.caption;
      const trusted = block &&
        block.dataset.helpReviewControl === "1" &&
        !block.closest(".review-comparison-before");
      const snapshot = trusted && (
        (caption && Core.normalize(caption.textContent)) ||
        block.dataset.reviewSnapshot ||
        Core.normalize(block.textContent)
      );
      const selectedText = selection ? selection.toString() : "";
      let anchor = trusted && Core.captureQuote(selectedText, snapshot);
      // SVG whiteboard labels often select text that is not a substring of the
      // HTML caption snapshot. Fall back to the full caption so the toolbar
      // still opens for Fix/Discuss/Replace against the durable caption.
      const inMedia = Boolean(
        caption || (block && block.dataset.helpMediaIdentity)
      );
      const eventEl = event && event.type === "mouseup"
        ? nodeFromEventTarget(event.target)
        : null;
      const eventOnPictureText = Boolean(
        eventEl && (
          (eventEl.closest && eventEl.closest(
            ".diagram-caption, figcaption, [data-help-media-caption], text"
          )) ||
          (eventEl.tagName === "text" &&
            eventEl.namespaceURI === "http://www.w3.org/2000/svg")
        )
      );
      const mediaSelection = inMedia && selection && (
        !selection.isCollapsed || eventOnPictureText
      );
      if (!anchor && trusted && snapshot && mediaSelection) {
        anchor = Core.captureQuote(snapshot, snapshot);
      }
      toolbar.textContent = "";
      toolbar.hidden = !anchor;
      if (!anchor) return;
      const actions = state.comparison
        ? ["Fix this", "Discuss this"]
        : ["Fix this", "Discuss this", "Replace this"];
      actions.forEach(function (label) {
        const button = el("button", "review-button", label);
        button.type = "button";
        const type = label === "Discuss this"
          ? "discuss-this"
          : label === "Replace this"
            ? "replace-this"
            : "fix-this";
        setControlHint(
          button,
          type === "discuss-this"
            ? HINTS.discussThis
            : type === "replace-this"
              ? HINTS.replaceThis
              : HINTS.fixThis
        );
        button.addEventListener("click", function () {
          state.composerAnchorRect = toolbar.getBoundingClientRect();
          const payload = Object.assign(anchor, {
            type: type,
            captionEl: caption || null,
          });
          if (type === "replace-this") {
            openReplaceComposer(block, payload);
          } else {
            openComposer(block, payload);
          }
          toolbar.hidden = true;
        });
        toolbar.appendChild(button);
      });
      let range = { left: 8, bottom: 48 };
      if (selection && selection.rangeCount) {
        const rect = selection.getRangeAt(0).getBoundingClientRect();
        if (rect && (rect.width || rect.height || rect.bottom || rect.left)) {
          range = rect;
        } else if (caption) {
          range = caption.getBoundingClientRect();
        } else if (block) {
          range = block.getBoundingClientRect();
        }
      } else if (caption) {
        range = caption.getBoundingClientRect();
      } else if (block) {
        range = block.getBoundingClientRect();
      }
      toolbar.style.position = "fixed";
      toolbar.style.left = Math.max(8, Math.min(innerWidth - 320, range.left || 8)) + "px";
      toolbar.style.top = Math.max(8, Math.min(innerHeight - 56, (range.bottom || 40) + 8)) + "px";
      state.composerAnchorRect = range;
    }

    document.addEventListener("selectionchange", refreshToolbar);
    // Safari / some WebKit builds under-fire selectionchange for figcaption /
    // SVG text — mouseup carries the event target for picture-label drags.
    document.addEventListener("mouseup", refreshToolbar);
    document.addEventListener("keyup", refreshToolbar);
  }

  function clearComposerSourcePins() {
    document.querySelectorAll(".review-composer-source").forEach(function (node) {
      const parent = node.parentNode;
      if (!parent) return;
      while (node.firstChild) parent.insertBefore(node.firstChild, node);
      parent.removeChild(node);
      parent.normalize();
    });
  }

  function detachComposerConnector() {
    if (state.composerRedrawBound) {
      window.removeEventListener("scroll", state.composerRedrawBound, true);
      window.removeEventListener("resize", state.composerRedrawBound);
      state.composerScrollParents.forEach(function (node) {
        node.removeEventListener("scroll", state.composerRedrawBound);
      });
      state.composerRedrawBound = null;
      state.composerScrollParents = [];
    }
    document.querySelectorAll(".review-composer-connector").forEach(function (node) {
      node.remove();
    });
    clearComposerSourcePins();
  }

  function pinComposerSource(rect) {
    clearComposerSourcePins();
    const selection = getSelection();
    if (selection && selection.rangeCount) {
      try {
        const range = selection.getRangeAt(0).cloneRange();
        if (!range.collapsed) {
          const pin = el("span", "review-composer-source");
          range.surroundContents(pin);
          return pin.getBoundingClientRect();
        }
      } catch (_error) {
        // Partial-node selections cannot be wrapped; fall back to a ghost pin.
      }
    }
    if (!rect) return null;
    const ghost = el("span", "review-composer-source is-ghost");
    ghost.setAttribute("aria-hidden", "true");
    ghost.style.position = "fixed";
    ghost.style.left = rect.left + "px";
    ghost.style.top = rect.top + "px";
    ghost.style.width = Math.max(rect.width || 1, 1) + "px";
    ghost.style.height = Math.max(rect.height || 1, 1) + "px";
    document.body.appendChild(ghost);
    return rect;
  }

  function scrollParentsFor(node) {
    const parents = [];
    let current = node && node.parentElement;
    while (current && current !== document.body) {
      const style = window.getComputedStyle(current);
      if (/(auto|scroll|overlay)/.test(style.overflow + style.overflowY + style.overflowX)) {
        parents.push(current);
      }
      current = current.parentElement;
    }
    return parents;
  }

  function redrawComposerConnector() {
    const composer = document.querySelector(".review-composer");
    const pin = document.querySelector(".review-composer-source");
    let svg = document.querySelector(".review-composer-connector");
    if (!composer || !pin) {
      if (svg) svg.remove();
      return;
    }
    const from = pin.getBoundingClientRect();
    const to = composer.getBoundingClientRect();
    if (!from.width && !from.height) {
      if (svg) svg.remove();
      return;
    }
    if (!svg) {
      svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
      svg.setAttribute("class", "review-composer-connector");
      svg.setAttribute("aria-hidden", "true");
      document.body.appendChild(svg);
    }
    const x1 = from.right;
    const y1 = from.top + from.height / 2;
    const x2 = to.left;
    const y2 = Math.min(Math.max(y1, to.top + 24), to.bottom - 24);
    svg.setAttribute("viewBox", "0 0 " + innerWidth + " " + innerHeight);
    svg.setAttribute("width", String(innerWidth));
    svg.setAttribute("height", String(innerHeight));
    svg.innerHTML = "";
    const line = document.createElementNS("http://www.w3.org/2000/svg", "path");
    const midX = x1 + Math.max(24, (x2 - x1) * 0.45);
    line.setAttribute(
      "d",
      "M " + x1 + " " + y1 + " C " + midX + " " + y1 + ", " + midX + " " + y2 + ", " + x2 + " " + y2
    );
    line.setAttribute("class", "review-composer-connector-path");
    svg.appendChild(line);
  }

  function attachComposerConnector(block, rect) {
    detachComposerConnector();
    pinComposerSource(rect);
    redrawComposerConnector();
    state.composerRedrawBound = function () {
      const pin = document.querySelector(".review-composer-source.is-ghost");
      if (pin && state.composerAnchorRect) {
        // Ghost pins are viewport-fixed snapshots; drop them on scroll.
        pin.remove();
        const svg = document.querySelector(".review-composer-connector");
        if (svg) svg.remove();
        return;
      }
      redrawComposerConnector();
    };
    state.composerScrollParents = scrollParentsFor(block);
    window.addEventListener("scroll", state.composerRedrawBound, true);
    window.addEventListener("resize", state.composerRedrawBound);
    state.composerScrollParents.forEach(function (node) {
      node.addEventListener("scroll", state.composerRedrawBound);
    });
  }

  function closeComposer() {
    detachComposerConnector();
    document.querySelectorAll(".review-composer").forEach(function (node) {
      node.remove();
    });
    document.body.classList.remove("review-composer-open");
    syncReviewRailOpen();
  }

  function dismissComposer() {
    state.composerAnchorRect = null;
    closeComposer();
    const toolbar = document.querySelector(".review-selection-toolbar");
    if (toolbar) toolbar.hidden = true;
    const selection = getSelection();
    if (selection && selection.removeAllRanges) selection.removeAllRanges();
  }

  function openReplaceComposer(block, selected) {
    const anchorRect = state.composerAnchorRect;
    closeComposer();
    closePreview();
    if (state.drawer && state.drawer.classList.contains("is-open")) {
      state.drawer.classList.remove("is-open");
      state.drawer.setAttribute("aria-hidden", "true");
      state.drawerMode = "browse";
      state.activeThread = null;
    }
    const quote = (selected && selected.quote) || "";
    if (!quote) {
      showError(new Error("Select the text to replace first."));
      return;
    }
    const pop = el("aside", "review-composer review-replace-composer");
    pop.setAttribute("role", "dialog");
    pop.setAttribute("aria-label", "Replace this");
    pop.setAttribute("aria-modal", "false");
    const form = el("form");
    const head = el("div", "review-composer-head");
    head.appendChild(el("h2", "", "Replace this"));
    form.appendChild(head);
    form.appendChild(el("p", "review-composer-hint", "Updates the topic text immediately. Audit only — does not queue Build."));
    const originalLabel = el("label", "", "Original");
    const original = el("div", "review-composer-quote review-replace-original", quote);
    original.setAttribute("aria-readonly", "true");
    form.append(originalLabel, original);
    const bodyLabel = el("label", "", "Replacement");
    bodyLabel.htmlFor = "review-replace-body";
    const textarea = el("textarea");
    textarea.id = "review-replace-body";
    textarea.required = true;
    textarea.rows = 5;
    textarea.value = quote;
    textarea.placeholder = "New wording";
    form.append(bodyLabel, textarea);
    const actions = el("div", "review-actions review-composer-actions");
    const cancel = el("button", "review-button", "Cancel");
    cancel.type = "button";
    setControlHint(cancel, HINTS.composerCancel);
    cancel.addEventListener("click", function () {
      dismissComposer();
    });
    const submit = el("button", "review-button review-primary", "Replace");
    submit.type = "submit";
    setControlHint(submit, HINTS.applyReplace);
    actions.append(cancel, submit);
    form.appendChild(actions);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      const replacement = textarea.value.replace(/\u0000/g, "").trim();
      if (!replacement) {
        showError(new Error("Replacement text is required."));
        return;
      }
      submit.disabled = true;
      const originalLabelText = submit.textContent;
      submit.textContent = "Replacing…";
      const contentHashBefore = block.dataset.helpContentHash || "";
      const editTarget = (selected && selected.captionEl) || block;
      const snapshotBefore = (selected && selected.captionEl
        ? Core.normalize(selected.captionEl.textContent)
        : null) ||
        block.dataset.reviewSnapshot ||
        Core.normalize(block.textContent);
      const atomSnapBefore = currentAtomSnapshot();
      // Unpin the selection highlight before editing — pinned source wrappers
      // are excluded from quote walks and would make the replace miss.
      detachComposerConnector();
      let optimisticOk = false;
      try {
        Core.replaceQuoteInBlock(
          editTarget,
          quote,
          replacement,
          (selected && selected.prefix) || "",
          (selected && selected.suffix) || ""
        );
        optimisticOk = true;
        const nextSnapshot = selected && selected.captionEl
          ? Core.normalize(selected.captionEl.textContent)
          : Core.normalize(editTarget.textContent);
        block.dataset.reviewSnapshot = nextSnapshot;
        if (selected && selected.captionEl) {
          block.setAttribute("aria-label", nextSnapshot);
        }
      } catch (error) {
        submit.disabled = false;
        submit.textContent = originalLabelText;
        showError(error);
        return;
      }
      const payload = {
        compositionId: state.composition,
        atomId: state.composition.indexOf("atom:") === 0 ? state.composition.slice(5) : null,
        blockId: block.dataset.helpBlockId,
        quote,
        prefix: (selected && selected.prefix) || "",
        suffix: (selected && selected.suffix) || "",
        packVersion: state.pack.version,
        contentHash: contentHashBefore,
        // Replace this stays text-selection only — never send mediaIdentity.
        mediaIdentity: "",
        originalSnapshot: snapshotBefore,
        atomSnapshot: atomSnapBefore,
        type: "replace-this",
        replacement,
        comment: "",
        pageUrl: location.href,
      };
      api("replace-text", { method: "POST", body: payload })
        .then(function (result) {
          if (result && result.block && result.block.contentHash) {
            block.dataset.helpContentHash = result.block.contentHash;
          } else if (result && result.atom && Array.isArray(result.atom.blocks)) {
            const match = result.atom.blocks.find(function (entry) {
              return entry.id === block.dataset.helpBlockId;
            });
            if (match && match.contentHash) {
              block.dataset.helpContentHash = match.contentHash;
            }
          }
          if (result && result.diagram && state.pack && Array.isArray(state.pack.diagrams)) {
            const diagramIndex = state.pack.diagrams.findIndex(function (item) {
              return item.id === result.diagram.id ||
                item.reviewBlockId === block.dataset.helpBlockId;
            });
            if (diagramIndex >= 0) {
              state.pack.diagrams[diagramIndex] = Object.assign(
                {},
                state.pack.diagrams[diagramIndex],
                result.diagram
              );
            }
          }
          if (result && result.atom && state.pack) {
            const index = (state.pack.atoms || []).findIndex(function (item) {
              return item.id === result.atom.id;
            });
            if (index >= 0) {
              state.pack.atoms[index] = Object.assign({}, state.pack.atoms[index], {
                contentHash: result.atom.contentHash,
                bodyHtml: result.atom.bodyHtml,
                blocks: result.atom.blocks,
                title: result.atom.title || state.pack.atoms[index].title,
                summary: result.atom.summary || state.pack.atoms[index].summary,
                hubs: result.atom.hubs || state.pack.atoms[index].hubs,
                articles: result.atom.articles || state.pack.atoms[index].articles,
              });
            } else if (result.atom.bodyHtml) {
              adoptAfterAtom(result.atom);
            }
            if (result.packVersion) state.pack.version = result.packVersion;
            // Sync DOM from server body when After-only overlay applied so
            // hashes/snapshots match what refresh will hydrate.
            if (result.afterEdit && result.atom.bodyHtml) {
              renderReviewAtomBody(
                (state.pack.atoms || []).find(function (item) {
                  return item.id === result.atom.id;
                }) || result.atom
              );
            }
          }
          if (window.HelpApp && typeof window.HelpApp.invalidatePackCache === "function") {
            window.HelpApp.invalidatePackCache();
          }
          dismissComposer();
          showToast("Replaced");
          const replaceAtomId = payload.atomId || currentAtomId();
          if (replaceAtomId) {
            applyLifecycleLocally(replaceAtomId, {
              status: "in-review",
              turn: "your-turn",
            });
            renderAttentionHierarchy();
            addReviewActions();
          }
        })
        .catch(function (error) {
          submit.disabled = false;
          submit.textContent = originalLabelText;
          if (optimisticOk) {
            try {
              Core.replaceQuoteInBlock(
                editTarget,
                replacement,
                quote,
                (selected && selected.prefix) || "",
                (selected && selected.suffix) || ""
              );
              const rolled = selected && selected.captionEl
                ? Core.normalize(selected.captionEl.textContent)
                : Core.normalize(editTarget.textContent);
              block.dataset.reviewSnapshot = rolled;
              if (selected && selected.captionEl) {
                block.setAttribute("aria-label", rolled);
              }
            } catch (_rollback) {
              // Leave optimistic text; fail loud on the API error.
            }
          }
          showError(error);
        });
    });
    pop.appendChild(form);
    document.body.appendChild(pop);
    document.body.classList.add("review-composer-open");
    syncReviewRailOpen();
    attachComposerConnector(block, anchorRect);
    textarea.focus();
    textarea.select();
  }

  function openComposer(block, selected) {
    const anchorRect = state.composerAnchorRect;
    closeComposer();
    closePreview();
    // Right rail is exclusive: compose OR thread drawer, never both.
    if (state.drawer && state.drawer.classList.contains("is-open")) {
      state.drawer.classList.remove("is-open");
      state.drawer.setAttribute("aria-hidden", "true");
      state.drawerMode = "browse";
      state.activeThread = null;
    }
    const pop = el("aside", "review-composer");
    pop.setAttribute("role", "dialog");
    pop.setAttribute("aria-label", "New comment");
    pop.setAttribute("aria-modal", "false");
    const form = el("form");
    const head = el("div", "review-composer-head");
    head.appendChild(el("h2", "", "New comment"));
    form.appendChild(head);
    const quoteChip = el(
      "div",
      "review-composer-quote",
      (selected && selected.quote) ||
        block.dataset.helpMediaIdentity ||
        Core.normalize(block.textContent).slice(0, 120) ||
        "Selected text"
    );
    form.appendChild(quoteChip);
    const typeLabel = el("label", "", "Type");
    typeLabel.htmlFor = "review-composer-type";
    const select = el("select");
    select.id = "review-composer-type";
    [
      ["fix-this", "Fix this"],
      ["discuss-this", "Discuss this"],
    ].forEach(function (entry) {
      const option = el("option", "", entry[1]);
      option.value = entry[0];
      select.appendChild(option);
    });
    select.value = (selected && selected.type) || "fix-this";
    setControlHint(
      select,
      "Choose Fix this to request an update, or Discuss this to talk it through."
    );
    form.append(typeLabel, select);
    const bodyLabel = el("label", "", "Comment");
    bodyLabel.htmlFor = "review-composer-body";
    const textarea = el("textarea");
    textarea.id = "review-composer-body";
    textarea.required = true;
    textarea.rows = 5;
    textarea.placeholder = "What should change, or what should we discuss?";
    form.append(bodyLabel, textarea);
    const actions = el("div", "review-actions review-composer-actions");
    const cancel = el("button", "review-button", "Cancel");
    cancel.type = "button";
    setControlHint(cancel, HINTS.composerCancel);
    cancel.addEventListener("click", function () {
      dismissComposer();
    });
    const submit = el("button", "review-button review-primary", "Create thread");
    submit.type = "submit";
    setControlHint(submit, HINTS.createThread);
    actions.append(cancel, submit);
    form.appendChild(actions);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      submit.disabled = true;
      const originalLabel = submit.textContent;
      submit.textContent = "Creating…";
      const mediaIdentity = block.dataset.helpMediaIdentity || "";
      const snapshot = block.dataset.reviewSnapshot ||
        Core.normalize(block.textContent) || mediaIdentity;
      const quote = selected && selected.quote ? selected.quote : snapshot;
      const comparisonAfter = block.dataset.reviewComparisonSide === "after" &&
        state.comparison;
      const threadType = select.value;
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
        type: threadType,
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
        type: threadType,
        comment: textarea.value,
        pageUrl: location.href,
      };
      // Close immediately — do not freeze the reading UI on GitHub create.
      state.composerAnchorRect = null;
      closeComposer();
      showToast(
        threadType === "discuss-this" ? "Starting discussion…" : "Creating comment…"
      );
      api("create-thread", { method: "POST", body: payload })
        .then(function (created) {
          const localThread = created.thread
            ? upsertLocalThread(created.thread)
            : null;
          const atomId = currentAtomId() ||
            (payload && payload.atomId) ||
            (state.comparison && state.comparison.manifest && state.comparison.manifest.atomId);
          if (atomId) {
            applyLifecycleLocally(atomId, {
              status: "in-review",
              turn: "your-turn",
            });
          }
          if (comparisonAfter && localThread) {
            state.pendingThreads = state.pendingThreads.filter(function (thread) {
              return Number(thread.number) !== Number(localThread.number);
            });
            state.pendingThreads.push(localThread);
          }
          showToast(
            threadType === "discuss-this" ? "Discussion started" : "Comment created"
          );
          if (!comparisonAfter) {
            // Background reconcile — keep the side panel closed.
            refresh().catch(showError);
            return;
          }
          return refresh().then(function () {
            return openComparison(comparisonAfter.manifest.issueNumber);
          });
        })
        .catch(function (error) {
          showToast(error.message || "Could not create comment", "error");
          showError(error);
        });
    });
    pop.appendChild(form);
    document.body.appendChild(pop);
    document.body.classList.add("review-composer-open");
    syncReviewRailOpen();
    const selection = getSelection();
    let rect = anchorRect;
    if (!rect && selection && selection.rangeCount) {
      rect = selection.getRangeAt(0).getBoundingClientRect();
    }
    if (!rect || (!rect.width && !rect.height)) {
      // Diagrams can pin the whole media host; text must not grow a paragraph-sized ghost.
      rect = block.dataset.helpMediaIdentity ? block.getBoundingClientRect() : null;
    }
    state.composerAnchorRect = rect;
    requestAnimationFrame(function () {
      attachComposerConnector(block, rect);
      textarea.focus();
    });
  }

  function currentAtomId() {
    return state.composition.indexOf("atom:") === 0
      ? state.composition.slice(5)
      : "";
  }

  function renderAtomWorkflowStatus(bar, actions) {
    const existing = bar.querySelector(".review-atom-workflow");
    if (existing) existing.remove();
    if (!actions) return;
    const wrap = el("div", "review-atom-workflow");
    const build = actions.build || {};
    const publish = actions.publish || {};
    if (build.statusLabel) {
      const chip = el("span", "review-workflow-chip", "Build · " + build.statusLabel);
      chip.dataset.status = build.status || "";
      wrap.appendChild(chip);
    }
    if (publish.statusLabel) {
      const chip = el("span", "review-workflow-chip", "Publish · " + publish.statusLabel);
      chip.dataset.status = publish.status || "";
      wrap.appendChild(chip);
    }
    if ((actions.discussQueued || []).length) {
      const chip = el(
        "span",
        "review-workflow-chip",
        "Discuss · Queued for agent"
      );
      chip.dataset.status = "queued";
      wrap.appendChild(chip);
    }
    if (wrap.childNodes.length) bar.appendChild(wrap);
  }

  function addReviewActions() {
    const main = document.getElementById("main");
    if (!main || state.composition.indexOf("atom:") !== 0) return;
    document.querySelectorAll(".review-atom-actions").forEach(function (node) {
      node.remove();
    });
    const atomId = state.composition.slice(5);
    const life = atomLifecycle(atomId);
    const bar = el("div", "review-atom-actions");
    const primary = el("div", "review-atom-actions-primary");

    if (life.canStartReview) {
      const start = el("button", "review-button review-primary", "Start review");
      start.type = "button";
      setControlHint(start, HINTS.startReview);
      start.addEventListener("click", function () {
        start.disabled = true;
        start.textContent = "Starting…";
        api("start-review", {
          method: "POST",
          body: {
            atomId: atomId,
            packVersion: state.pack.version,
            contentHash: (
              (state.pack.atoms || []).find(function (item) {
                return item.id === atomId;
              }) || {}
            ).contentHash || "",
          },
        }).then(function (result) {
          applyLifecycleLocally(atomId, result.lifecycle || {
            status: "in-review",
            turn: "your-turn",
          });
          renderAttentionHierarchy();
          addReviewActions();
          showToast("In review · Your turn");
          return refresh();
        }).catch(function (error) {
          start.disabled = false;
          start.textContent = "Start review";
          showError(error);
        });
      });
      primary.appendChild(start);
    }

    if (life.status === "in-review") {
      const approve = el("button", "review-button review-primary", "Approve");
      approve.type = "button";
      setControlHint(
        approve,
        life.canApprove ? HINTS.approveAtom : (life.approveBlockReason || HINTS.approveAtom)
      );
      approve.disabled = !life.canApprove;
      if (!life.canApprove && life.approveBlockReason) {
        approve.setAttribute("title", life.approveBlockReason);
      }
      approve.addEventListener("click", function () {
        if (approve.disabled) return;
        approve.disabled = true;
        approve.textContent = "Saving…";
        const contentHash = (
          (state.pack.atoms || []).find(function (item) {
            return item.id === atomId;
          }) || {}
        ).contentHash || "";
        api("approve-atom", {
          method: "POST",
          body: {
            atomId: atomId,
            packVersion: state.pack.version,
            contentHash: contentHash,
            blocks: currentBlocks(),
            atomSnapshot: currentAtomSnapshot(),
          },
        }).then(function (result) {
          const lifecycle = (result && result.lifecycle) || (result && result.baseline) || {
            status: "approved",
            turn: null,
            contentHash: contentHash,
          };
          applyLifecycleLocally(atomId, lifecycle);
          if (state.newAtomIds) delete state.newAtomIds[atomId];
          renderAttentionHierarchy();
          addReviewActions();
          showToast("Approved");
          return refresh();
        }).catch(function (error) {
          approve.disabled = false;
          approve.textContent = "Approve";
          showError(error);
        });
      });
      primary.appendChild(approve);
    }

    const buildState = (state.atomActions && state.atomActions.build) || {};
    const build = el("button", "review-button", "Build");
    build.type = "button";
    build.dataset.reviewBuild = "1";
    setControlHint(build, buildState.hint || HINTS.build);
    build.disabled = !buildState.enabled;
    if (!buildState.enabled && buildState.reason) {
      build.setAttribute("title", buildState.reason);
    }
    build.addEventListener("click", function () {
      if (build.disabled) return;
      build.disabled = true;
      build.textContent = "Queuing…";
      api("request-build", {
        method: "POST",
        body: { atomId: currentAtomId() },
      })
        .then(function (result) {
          state.atomActions = result.actions || state.atomActions;
          applyLifecycleLocally(atomId, {
            status: "in-review",
            turn: "waiting-for-agent",
          });
          return refresh();
        })
        .catch(function (error) {
          build.disabled = false;
          build.textContent = "Build";
          showError(error);
        });
    });
    const showCancelBuild =
      life.phase === "waiting-agent" ||
      buildState.cancelEnabled === true ||
      buildState.status === "queued" ||
      buildState.status === "building";
    let cancelBuild = null;
    if (showCancelBuild) {
      cancelBuild = el("button", "review-button", "Cancel Build");
      cancelBuild.type = "button";
      cancelBuild.dataset.reviewCancelBuild = "1";
      setControlHint(cancelBuild, buildState.cancelHint || HINTS.cancelBuild);
      cancelBuild.addEventListener("click", function () {
        if (cancelBuild.disabled) return;
        cancelBuild.disabled = true;
        cancelBuild.textContent = "Cancelling…";
        api("cancel-build", {
          method: "POST",
          body: { atomId: currentAtomId() },
        })
          .then(function (result) {
            state.atomActions = result.actions || state.atomActions;
            applyLifecycleLocally(
              atomId,
              result.lifecycle || {
                status: "in-review",
                turn: "your-turn",
              }
            );
            showToast("Build cancelled — your turn");
            renderAttentionHierarchy();
            addReviewActions();
            return refresh();
          })
          .catch(function (error) {
            cancelBuild.disabled = false;
            cancelBuild.textContent = "Cancel Build";
            showError(error);
          });
      });
    }
    const comments = el("button", "review-button review-secondary", "Browse all");
    comments.type = "button";
    setControlHint(comments, HINTS.browseAll);
    comments.addEventListener("click", function () { openDrawer(); });
    const showChanges = el("button", "review-button review-open-comparison", "Show changes");
    showChanges.type = "button";
    showChanges.dataset.reviewShowChanges = "1";
    setControlHint(showChanges, HINTS.showChanges);
    showChanges.addEventListener("click", function () {
      const issueNumber = comparisonIssueForCurrentAtom();
      if (!issueNumber) {
        showError(new Error("No comparison is available for this topic yet."));
        return;
      }
      openComparison(issueNumber).catch(showError);
    });
    if (cancelBuild) {
      primary.append(build, cancelBuild, comments, showChanges);
    } else {
      primary.append(build, comments, showChanges);
    }
    bar.appendChild(primary);
    renderAtomWorkflowStatus(bar, state.atomActions);
    main.appendChild(bar);
    renderAtomStatusChrome();
  }

  function addHomePublishActions() {
    if (state.composition !== "index" || !state.enabled) return;
    document.querySelectorAll(".review-home-actions").forEach(function (node) {
      node.remove();
    });
    const host = document.querySelector("main") || document.body;
    const bar = el("div", "review-home-actions");
    const publish = el("button", "review-button review-primary", "Publish");
    publish.type = "button";
    setControlHint(publish, HINTS.publish);
    publish.disabled = true;
    publish.setAttribute(
      "title",
      "No Approved-but-unpublished Help batch is ready to ship yet."
    );
    // Probe atom-actions for atoms that are Approved and may have a publishable batch.
    const candidates = [];
    Object.keys((state.dashboard && state.dashboard.baselines) || {}).forEach(function (atomId) {
      const life = atomLifecycle(atomId);
      if (life.status === "approved") candidates.push(atomId);
    });
    ((state.dashboard && state.dashboard.threads) || []).forEach(function (thread) {
      const id = Core.threadAtomId(thread);
      if (id && candidates.indexOf(id) < 0) candidates.push(id);
    });
    let publishAtomId = null;
    const enableWhenReady = function (atomId, actions) {
      if (!actions || !actions.publish || !actions.publish.enabled) return;
      if (publishAtomId) return;
      publishAtomId = atomId;
      publish.disabled = false;
      publish.removeAttribute("title");
      setControlHint(publish, actions.publish.hint || HINTS.publish);
    };
    Promise.all(candidates.slice(0, 12).map(function (atomId) {
      return api("atom-actions", { query: { atomId: atomId } }).then(function (value) {
        enableWhenReady(atomId, value.actions || value);
      }).catch(function () { /* ignore */ });
    })).then(function () {
      if (!publishAtomId) return;
      publish.disabled = false;
    });
    publish.addEventListener("click", function () {
      if (publish.disabled || !publishAtomId) return;
      if (!confirm(
        "Publish Approved-but-unpublished Help to live? Usually ~3–8 minutes."
      )) return;
      publish.disabled = true;
      publish.textContent = "Queuing…";
      api("request-publish", {
        method: "POST",
        body: { atomId: publishAtomId },
      })
        .then(function () {
          showToast("Publish queued");
          return refresh();
        })
        .catch(function (error) {
          publish.disabled = false;
          publish.textContent = "Publish";
          showError(error);
        });
    });
    bar.appendChild(publish);
    bar.appendChild(el(
      "span",
      "review-home-publish-note",
      "Ships Approved topics that are ahead of live Help."
    ));
    host.insertBefore(bar, host.firstChild);
  }

  function comparisonIssueForCurrentAtom() {
    const params = new URLSearchParams(location.search);
    const fromUrl = Number(params.get("issue"));
    if (fromUrl) return fromUrl;
    const atomId = state.composition.slice(5);
    const fromThread = (state.threads || []).find(function (thread) {
      return thread.state === "open" &&
        thread.annotation &&
        thread.annotation.atomId === atomId;
    });
    if (fromThread) return fromThread.number;
    const bucket = state.rollup && state.rollup.atoms && state.rollup.atoms[atomId];
    const action = bucket && (bucket.actions || []).find(function (item) {
      return item.issueNumber;
    });
    if (action) return action.issueNumber;
    const newBucket = state.rollup && state.rollup.newContent && state.rollup.newContent[atomId];
    const newAction = newBucket && (newBucket.actions || []).find(function (item) {
      return item.issueNumber;
    });
    return newAction ? newAction.issueNumber : null;
  }

  function packHasAtom(atomId) {
    return Boolean((state.pack.atoms || []).find(function (item) {
      return item.id === atomId;
    }));
  }

  function adoptAfterAtom(atom) {
    if (!state.pack.atoms) state.pack.atoms = [];
    if (!state.pack.diagrams) state.pack.diagrams = [];
    const clone = JSON.parse(JSON.stringify(atom));
    if (!state.newAtomIds) state.newAtomIds = Object.create(null);
    // Hydrated After-only topics stay Require review until Approve once.
    const hadBaseline = state.dashboard &&
      state.dashboard.baselines &&
      state.dashboard.baselines[clone.id] &&
      (
        state.dashboard.baselines[clone.id].status === "approved" ||
        state.dashboard.baselines[clone.id].contentHash
      );
    if (!hadBaseline) state.newAtomIds[clone.id] = true;
    const diagrams = diagramSnapshotsFor(clone);
    diagrams.forEach(function (diagram) {
      if (!state.pack.diagrams.some(function (item) { return item.id === diagram.id; })) {
        state.pack.diagrams.push(JSON.parse(JSON.stringify(diagram)));
      }
    });
    if (diagrams.length) {
      if (!clone.diagram) clone.diagram = diagrams[0].id;
      if (!Array.isArray(clone.diagrams) || !clone.diagrams.length) {
        clone.diagrams = diagrams.map(function (diagram) { return diagram.id; });
      }
    }
    const index = state.pack.atoms.findIndex(function (item) { return item.id === clone.id; });
    if (index >= 0) state.pack.atoms[index] = clone;
    else state.pack.atoms.push(clone);
  }

  function renderReviewAtomBody(atom) {
    const main = document.getElementById("main");
    if (!main) return;
    main.textContent = "";
    document.title = atom.title + " — myClick Help";
    main.appendChild(el("h1", "", atom.title));
    main.appendChild(el("p", "help-summary", atom.summary || ""));
    const meta = el("div", "meta-row");
    meta.id = "meta";
    (atom.hubs || []).forEach(function (hub) {
      meta.appendChild(el("span", "", hub));
    });
    main.appendChild(meta);
    const diagramSlot = el("div", "");
    diagramSlot.id = "diagram-slot";
    diagramSnapshotsFor(atom).forEach(function (diagram) {
      diagramSlot.appendChild(renderDurableDiagram(diagram, {
        onHotspot: function (hs) {
          location.href = "atom.html?id=" + encodeURIComponent(hs.atomId) +
            "&from=" + encodeURIComponent("atom:" + atom.id) +
            "&review=1";
        },
      }));
    });
    main.appendChild(diagramSlot);
    const prose = el("div", "help-prose");
    prose.appendChild(safeAtomFragment(atom));
    main.appendChild(prose);
    if (window.HelpApp && window.HelpApp._test &&
        typeof window.HelpApp._test.bindGlossary === "function") {
      window.HelpApp._test.bindGlossary(main);
    }
    document.querySelectorAll(".review-atom-actions").forEach(function (node) {
      node.remove();
    });
    addBlockControls();
    addReviewActions();
  }

  function isUsableAfterAtom(atom, expectedId) {
    if (!atom || !atom.id) return false;
    if (expectedId && atom.id !== expectedId) return false;
    const body = String(atom.bodyHtml || "");
    // Ready-issue bodies often keep the Before placeholder for new atoms
    // ("Not present in your reviewed version"). That is not paint-able After.
    if (!body || /Not present in your reviewed version/i.test(body)) return false;
    const blocks = Array.isArray(atom.blocks) ? atom.blocks.length : 0;
    const diagrams = diagramSnapshotsFor(atom).length;
    return body.length >= 80 || blocks > 0 || diagrams > 0;
  }

  function resolveAfterAtomForMissingPack(issueNumber) {
    // Durable comparison After is authoritative. Prefer the lean after-atom
    // endpoint (skips thread hydration) so missing-pack topics paint quickly.
    const expectedId = state.composition.indexOf("atom:") === 0
      ? state.composition.slice(5)
      : "";
    return api("after-atom", { query: { issue: issueNumber } }).then(function (result) {
      if (isUsableAfterAtom(result && result.atom, expectedId)) return result.atom;
      return null;
    }, function () {
      return null;
    }).then(function (atom) {
      if (atom) return atom;
      // Older servers / fallback: full comparison payload.
      return api("comparison", { query: { issue: issueNumber } }).then(function (full) {
        const after = full && full.comparison && full.comparison.after &&
          full.comparison.after.atom;
        if (isUsableAfterAtom(after, expectedId)) return after;
        throw new Error(
          "The After atom is unavailable for this review topic. " +
          "Re-run help-handle-comments so the durable comparison snapshot is recorded."
        );
      });
    });
  }

  async function ensureReviewAtomBody() {
    if (state.composition.indexOf("atom:") !== 0) return;
    const atomId = state.composition.slice(5);
    if (!atomId || packHasAtom(atomId)) return;
    const main = document.getElementById("main");
    if (!main) return;
    const issueNumber = comparisonIssueForCurrentAtom();
    if (!issueNumber) {
      const message =
        "This review topic is not in the local Help pack and no comparison " +
        "After snapshot is available.";
      main.textContent = "";
      const notice = el("p", "review-error", message);
      notice.setAttribute("role", "alert");
      main.appendChild(notice);
      document.querySelectorAll(".review-atom-actions").forEach(function (node) {
        node.remove();
      });
      addReviewActions();
      throw new Error(message);
    }
    try {
      const after = await resolveAfterAtomForMissingPack(issueNumber);
      if (after.id !== atomId) {
        throw new Error(
          "Comparison After atom id does not match this topic (" +
          after.id + " vs " + atomId + ")."
        );
      }
      adoptAfterAtom(after);
      renderReviewAtomBody(after);
    } catch (error) {
      const message = error && error.message
        ? error.message
        : "The After atom could not be loaded for this review topic.";
      main.textContent = "";
      const notice = el("p", "review-error", message);
      notice.setAttribute("role", "alert");
      main.appendChild(notice);
      document.querySelectorAll(".review-atom-actions").forEach(function (node) {
        node.remove();
      });
      addReviewActions();
      throw error instanceof Error ? error : new Error(message);
    }
  }

  async function refresh(focusId, focusReply) {
    const started = performance.now();
    const generation = ++state.refreshGeneration;
    const atomId = currentAtomId();
    const composition = state.composition;

    // Progressive phase 0: paint chrome shell immediately from whatever we
    // already have (session-ready). Do not wait on GitHub.
    addReviewActions();

    const cached = cachedThreads(composition);
    if (cached && cached.length && !(state.threads && state.threads.length)) {
      applyThreads(cached);
      timingLog("refresh.cacheHit", started, "threads=" + cached.length);
    }

    // Phase 2 — atom-actions + hierarchy: chrome enablement / badges.
    // Marks must not wait on phase 2 or on comparison snapshots.
    const itemPromise = api("item", {
      headers: { "X-Help-Composition": composition },
    }).then(function (value) {
      if (generation !== state.refreshGeneration) return value;
      timingLog(
        "refresh.item",
        started,
        "threads=" + ((value && value.threads) || []).length
      );
      state.baseline = value.baseline || null;
      applyThreads(value.threads || []);
      markChanges();
      return value;
    });

    const actionsPromise = atomId
      ? api("atom-actions", { query: { atomId: atomId } }).then(function (value) {
        if (generation !== state.refreshGeneration) return value;
        timingLog("refresh.atomActions", started, "");
        state.atomActions = value && value.actions ? value.actions : null;
        addReviewActions();
        return value;
      })
      : Promise.resolve(null);

    const dashboardPromise = api("dashboard").then(function (value) {
      if (generation !== state.refreshGeneration) return value;
      timingLog("refresh.dashboard", started, "");
      state.dashboard = value;
      state.rollup = Core.actionableHierarchy(state.pack, state.dashboard);
      renderAttentionHierarchy();
      return value;
    });

    // Body hydration (After snapshot) is independent of marks — never gate
    // quote highlights on comparison metadata.
    const bodyPromise = ensureReviewAtomBody().catch(function (error) {
      showError(error);
    });

    await itemPromise;
    if (generation !== state.refreshGeneration) return;

    if (state.drawer && state.drawer.classList.contains("is-open")) {
      if (state.drawerMode === "scoped") {
        renderDrawer(focusId || state.activeThread);
      } else {
        renderDrawer(null);
      }
      if (focusReply && (focusId || state.activeThread)) {
        const reply = state.drawer.querySelector(
          '[data-issue="' + String(focusId || state.activeThread) +
            '"] .review-reply-composer textarea'
        );
        if (reply) reply.focus();
      }
      enrichDrawerThreads(focusId || state.activeThread).catch(showError);
    }

    if (!state.deepLinkApplied) {
      state.deepLinkApplied = true;
      applyDeepLink();
    }

    // Let secondary chrome finish without blocking the caller on the slowest
    // of dashboard / atom-actions when item already painted marks.
    await Promise.all([actionsPromise, dashboardPromise, bodyPromise]);
    timingLog("refresh.complete", started, "generation=" + generation);
  }

  function deactivate() {
    document.documentElement.classList.remove("review-mode");
    closeDrawer();
    closeComparison();
    closePreview();
    closeComposer();
    document.querySelectorAll(
      ".review-block-comment,.review-comment-preview,.review-change-banner,.review-change-nav,.review-diff,.review-atom-actions,.review-new-content,.review-new-content-item,.review-atom-status,.review-eye-status"
    ).forEach(function (node) { node.remove(); });
    clearQuoteHighlights();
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
    const toolbar = document.querySelector(".review-selection-toolbar");
    if (toolbar) {
      toolbar.hidden = true;
      toolbar.textContent = "";
    }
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

  function showToast(message, kind) {
    document.querySelectorAll(".review-toast").forEach(function (node) {
      node.remove();
    });
    const notice = el(
      "div",
      "review-toast" + (kind === "error" ? " review-toast-error" : ""),
      message
    );
    notice.setAttribute("role", kind === "error" ? "alert" : "status");
    document.body.appendChild(notice);
    if (state.liveRegion) state.liveRegion.textContent = message;
    setTimeout(function () {
      if (notice.parentNode) notice.remove();
    }, 4200);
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
    state.enabled = readEnabledPreference();
    createToggle();
    if (state.enabled) activate();
  }

  // Unset preference defaults to off. Explicit "true"/"false" is preserved,
  // except an issue= deep link always wins: that URL is intent to enter Review
  // Mode and hydrate missing-pack After content (comparison overlay stays opt-in).
  function readEnabledPreference() {
    const params = new URLSearchParams(location.search);
    if (params.get("issue")) {
      sessionStorage.setItem("helpReviewEnabled", "true");
      return true;
    }
    const stored = sessionStorage.getItem("helpReviewEnabled");
    if (stored === "true") return true;
    if (stored === "false") return false;
    return false;
  }

  document.addEventListener("help:mounted", boot, { once: true });
  // Capture phase so page handlers that stopPropagation on bubble still dismiss.
  // Only the composer panel itself is excluded — quote pins / page body close it.
  document.addEventListener("pointerdown", function (event) {
    const composer = document.querySelector(".review-composer");
    if (!composer) return;
    const target = event.target;
    if (!(target instanceof Node)) return;
    if (composer.contains(target)) return;
    if (
      typeof target.closest === "function" &&
      target.closest(".review-selection-toolbar")
    ) {
      // Toolbar click opens/replaces the composer; let that handler run.
      return;
    }
    // Compose rail only — thread drawer stays until explicit close / Escape.
    dismissComposer();
  }, true);
  document.addEventListener("keydown", function (event) {
    if (event.key !== "Escape") return;
    if (state.comparison) {
      closeComparison();
      return;
    }
    if (document.querySelector(".review-composer")) {
      dismissComposer();
      return;
    }
    if (document.querySelector(".review-comment-preview:not([hidden])")) {
      closePreview();
      return;
    }
    if (state.drawer && state.drawer.classList.contains("is-open")) {
      closeDrawer();
    }
  });
})();
