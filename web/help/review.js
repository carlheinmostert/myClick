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
  };

  function api(action, options) {
    const init = Object.assign({ credentials: "same-origin", cache: "no-store" }, options || {});
    init.headers = Object.assign({ Accept: "application/json" }, init.headers || {});
    if (init.body && typeof init.body !== "string") {
      init.headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(init.body);
    }
    if (init.method && init.method !== "GET" && state.session && state.session.csrf) {
      init.headers["X-Help-Review-CSRF"] = state.session.csrf;
    }
    return fetch(API + "?action=" + encodeURIComponent(action), init).then(async function (res) {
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
          return refresh(thread.number, true);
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
          .then(refresh)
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
        if (threadAction) openDrawer(threadAction.issueNumber);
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

  function addBlockControls() {
    document.querySelectorAll("[data-help-block-id]").forEach(function (block) {
      if (block.dataset.helpReviewControl === "1") return;
      block.dataset.helpReviewControl = "1";
      const button = el("button", "review-block-comment", "Comment");
      button.type = "button";
      button.setAttribute("aria-label", "Comment on this block");
      button.addEventListener("click", function () { openComposer(block, null); });
      (block.namespaceURI === "http://www.w3.org/2000/svg"
        ? block.parentElement
        : block
      ).appendChild(button);
    });
  }

  function selectionToolbar() {
    let toolbar = document.querySelector(".review-selection-toolbar");
    if (!toolbar) {
      toolbar = el("div", "review-selection-toolbar");
      toolbar.hidden = true;
      document.body.appendChild(toolbar);
    }
    document.addEventListener("selectionchange", function () {
      if (!state.enabled) return;
      const selection = getSelection();
      const block = selection && selection.anchorNode &&
        selection.anchorNode.parentElement &&
        selection.anchorNode.parentElement.closest("[data-help-block-id]");
      const anchor = block && Core.captureSelection(selection, block);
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
      toolbar.style.left = Math.max(8, range.left + window.scrollX) + "px";
      toolbar.style.top = Math.max(8, range.bottom + window.scrollY + 8) + "px";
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
      const snapshot = Core.normalize(block.textContent) || mediaIdentity;
      const quote = selected && selected.quote ? selected.quote : snapshot;
      const payload = {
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
        type: select.value,
        comment: textarea.value,
        pageUrl: location.href,
      };
      api("create-thread", { method: "POST", body: payload })
        .then(function () { dialog.close(); dialog.remove(); return refresh(); })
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
        },
      }).then(refresh).catch(showError);
    });
    const comments = el("button", "review-button", "Open comments");
    comments.type = "button";
    comments.addEventListener("click", function () { openDrawer(); });
    bar.append(reviewed, comments);
    main.appendChild(bar);
  }

  async function renderDashboard() {
    if (state.composition !== "index" || document.querySelector(".review-dashboard")) return;
    const data = await api("dashboard");
    const comments = new Map();
    (data.comments || []).forEach(function (item) {
      const existing = comments.get(item.atomId) || { open: 0, ready: 0 };
      existing.open += 1;
      if (item.ready) existing.ready += 1;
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
      return { atom, status };
    });
    const panel = el("section", "review-dashboard");
    panel.appendChild(el("h2", "", "Review dashboard"));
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
          link.href = "atom.html?id=" + encodeURIComponent(row.atom.id) + "&review=1";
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

  async function renderRollup() {
    if (!/^hub:|^article:/.test(state.composition)) return;
    const data = await api("dashboard");
    const comments = new Map();
    (data.comments || []).forEach(function (item) {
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
    if (main) main.insertBefore(summary, main.firstChild);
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
    document.querySelectorAll(
      ".review-block-comment,.review-anchor-marker,.review-change-banner,.review-change-nav,.review-diff,.review-atom-actions,.review-dashboard,.review-rollup"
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
    if (event.key === "Escape" && state.drawer && state.drawer.classList.contains("is-open")) {
      closeDrawer();
    }
  });
})();
