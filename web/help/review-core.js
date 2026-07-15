(function (root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  root.HelpReviewCore = api;
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  function normalize(value) {
    return String(value || "").replace(/\s+/g, " ").trim();
  }

  function safeText(value) {
    return String(value || "")
      .replace(/\u0000/g, "")
      .replace(/\r\n?/g, "\n");
  }

  function limitedMarkdown(value) {
    const text = safeText(value);
    const urlPattern = /https?:\/\/[^\s<>"']+/g;
    const segments = [];
    let offset = 0;
    let match;
    while ((match = urlPattern.exec(text))) {
      if (match.index > offset) {
        segments.push({ type: "text", value: text.slice(offset, match.index) });
      }
      let url = match[0];
      let suffix = "";
      while (/[),.;!?]$/.test(url)) {
        suffix = url.slice(-1) + suffix;
        url = url.slice(0, -1);
      }
      segments.push({ type: "link", value: url });
      if (suffix) segments.push({ type: "text", value: suffix });
      offset = match.index + match[0].length;
    }
    if (offset < text.length) segments.push({ type: "text", value: text.slice(offset) });
    return segments;
  }

  function captureQuote(selectedText, snapshot) {
    const quote = normalize(selectedText);
    const text = normalize(snapshot);
    if (!quote || !text) return null;
    const offset = text.indexOf(quote);
    if (offset < 0) return null;
    return {
      quote,
      prefix: text.slice(Math.max(0, offset - 48), offset),
      suffix: text.slice(offset + quote.length, offset + quote.length + 48),
    };
  }

  function captureSelection(selection, block) {
    return captureQuote(
      selection && selection.toString(),
      block && block.textContent
    );
  }

  function resolveAnchor(anchor, blocks) {
    const candidates = Array.from(blocks || []);
    let block = candidates.find(
      (item) => item.getAttribute("data-help-block-id") === anchor.blockId
    );
    if (block && (!anchor.quote || normalize(block.textContent).includes(anchor.quote))) {
      return { block, strategy: "stable-id" };
    }
    if (anchor.quote) {
      block = candidates.find((item) => {
        const text = normalize(item.textContent);
        if (!text.includes(anchor.quote)) return false;
        return (!anchor.prefix || text.includes(anchor.prefix)) &&
          (!anchor.suffix || text.includes(anchor.suffix));
      });
      if (block) return { block, strategy: "quote-context" };
      block = candidates.find((item) => normalize(item.textContent).includes(anchor.quote));
      if (block) return { block, strategy: "quote" };
    }
    return null;
  }

  function collectBlockTextNodes(block) {
    const textNodes = [];
    if (!block) return textNodes;
    const doc = block.ownerDocument || document;
    const NodeFilterRef = (doc.defaultView && doc.defaultView.NodeFilter) || NodeFilter;
    const walker = doc.createTreeWalker(block, NodeFilterRef.SHOW_TEXT, {
      acceptNode: function (node) {
        const parent = node.parentElement;
        if (!parent) return NodeFilterRef.FILTER_REJECT;
        if (parent.closest(
          "mark.review-quote-highlight,.review-block-comment,.review-comment-preview,.review-composer-source"
        )) {
          return NodeFilterRef.FILTER_REJECT;
        }
        return NodeFilterRef.FILTER_ACCEPT;
      },
    });
    let node;
    while ((node = walker.nextNode())) {
      if (node.textContent) textNodes.push(node);
    }
    return textNodes;
  }

  function locateQuoteOffsets(block, quote, prefix, suffix) {
    const textNodes = collectBlockTextNodes(block);
    if (!textNodes.length) return null;
    const raw = textNodes.map(function (entry) { return entry.textContent || ""; }).join("");
    const needle = normalize(quote || "");
    if (!needle) return null;

    let start = raw.indexOf(String(quote || ""));
    let length = String(quote || "").length;
    if (start < 0) {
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
        normalizedChars.push(ch);
        rawIndexForNormalized.push(i);
        started = true;
      }
      const normalized = normalizedChars.join("");
      let hit = normalized.indexOf(needle);
      const hits = [];
      while (hit >= 0) {
        hits.push(hit);
        hit = normalized.indexOf(needle, hit + 1);
      }
      if (!hits.length) return null;
      const normPrefix = normalize(prefix || "");
      const normSuffix = normalize(suffix || "");
      const matched = hits.filter(function (offset) {
        const before = normalized.slice(0, offset).replace(/\s+$/, "");
        const after = normalized.slice(offset + needle.length).replace(/^\s+/, "");
        return (!normPrefix || before.endsWith(normPrefix)) &&
          (!normSuffix || after.startsWith(normSuffix));
      });
      if (matched.length !== 1) return null;
      start = rawIndexForNormalized[matched[0]];
      const endRaw = rawIndexForNormalized[matched[0] + needle.length - 1];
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
    return { startNode, startOffset, endNode, endOffset };
  }

  function cleanEmptyGlossaryWrappers(block) {
    if (!block) return;
    Array.from(block.querySelectorAll(".glossary-term")).forEach(function (node) {
      if (!(node.textContent || "").trim()) node.remove();
    });
    block.normalize();
  }

  function replaceQuoteInBlock(block, quote, replacement, prefix, suffix) {
    const located = locateQuoteOffsets(block, quote, prefix, suffix);
    if (!located) {
      throw new Error("selected quote was not found in this block (hash may have drifted)");
    }
    const next = String(replacement == null ? "" : replacement);
    if (!next) throw new Error("replacement text is required");
    if (normalize(quote) === normalize(next)) {
      throw new Error("replacement is identical to the selected text");
    }

    const doc = block.ownerDocument || document;
    const range = doc.createRange();
    range.setStart(located.startNode, located.startOffset);
    range.setEnd(located.endNode, located.endOffset);

    // Prefer editing inside an intact glossary term when the whole selection lives there.
    const startEl = located.startNode.parentElement;
    const endEl = located.endNode.parentElement;
    const glossary = startEl && startEl.closest(".glossary-term");
    if (
      glossary &&
      glossary === (endEl && endEl.closest(".glossary-term")) &&
      glossary.contains(located.startNode) &&
      glossary.contains(located.endNode)
    ) {
      range.deleteContents();
      range.insertNode(doc.createTextNode(next));
      cleanEmptyGlossaryWrappers(block);
      return block;
    }

    range.deleteContents();
    range.insertNode(doc.createTextNode(next));
    cleanEmptyGlossaryWrappers(block);
    return block;
  }

  function tokens(value) {
    return String(value || "").match(/\s+|[\p{L}\p{N}_]+|[^\s\p{L}\p{N}_]/gu) || [];
  }

  function diffWords(before, after) {
    const left = tokens(before);
    const right = tokens(after);
    const rows = Array.from({ length: left.length + 1 }, () =>
      Array(right.length + 1).fill(0)
    );
    for (let i = left.length - 1; i >= 0; i -= 1) {
      for (let j = right.length - 1; j >= 0; j -= 1) {
        rows[i][j] =
          left[i] === right[j]
            ? rows[i + 1][j + 1] + 1
            : Math.max(rows[i + 1][j], rows[i][j + 1]);
      }
    }
    const result = [];
    let i = 0;
    let j = 0;
    while (i < left.length || j < right.length) {
      if (i < left.length && j < right.length && left[i] === right[j]) {
        result.push({ type: "same", value: left[i++] });
        j += 1;
      } else if (j < right.length && (i === left.length || rows[i][j + 1] >= rows[i + 1][j])) {
        result.push({ type: "insert", value: right[j++] });
      } else {
        result.push({ type: "delete", value: left[i++] });
      }
    }
    return result;
  }

  function changedBlocks(baseline, current) {
    const oldById = new Map((baseline || []).map((block) => [block.id, block]));
    const nowById = new Map((current || []).map((block) => [block.id, block]));
    return {
      changed: (current || []).filter((block) => {
        const old = oldById.get(block.id);
        return !old || old.contentHash !== block.contentHash;
      }),
      removed: (baseline || []).filter((block) => !nowById.has(block.id)),
    };
  }

  function alignAtomBlocks(before, after) {
    const left = Array.from(before || []);
    const right = Array.from(after || []);
    const leftHashes = new Map();
    const rightHashes = new Map();
    left.forEach(function (item) {
      const hash = String(item.contentHash || "");
      if (hash) leftHashes.set(hash, (leftHashes.get(hash) || 0) + 1);
    });
    right.forEach(function (item) {
      const hash = String(item.contentHash || "");
      if (hash) rightHashes.set(hash, (rightHashes.get(hash) || 0) + 1);
    });
    function identity(item, other, ownHashes, otherHashes) {
      if (other.some(function (candidate) { return candidate.id === item.id; })) {
        return "id:" + item.id;
      }
      const hash = String(item.contentHash || "");
      if (hash && ownHashes.get(hash) === 1 && otherHashes.get(hash) === 1) {
        return "hash:" + hash;
      }
      return "unmatched:" + item.id;
    }
    const leftKeys = left.map(function (item) {
      return identity(item, right, leftHashes, rightHashes);
    });
    const rightKeys = right.map(function (item) {
      return identity(item, left, rightHashes, leftHashes);
    });
    const table = Array.from({ length: left.length + 1 }, function () {
      return Array(right.length + 1).fill(0);
    });
    for (let i = left.length - 1; i >= 0; i -= 1) {
      for (let j = right.length - 1; j >= 0; j -= 1) {
        table[i][j] = leftKeys[i] === rightKeys[j]
          ? table[i + 1][j + 1] + 1
          : Math.max(table[i + 1][j], table[i][j + 1]);
      }
    }
    const matches = [];
    let i = 0;
    let j = 0;
    while (i < left.length && j < right.length) {
      if (leftKeys[i] === rightKeys[j]) {
        matches.push([i, j]);
        i += 1;
        j += 1;
      } else if (table[i + 1][j] >= table[i][j + 1]) {
        i += 1;
      } else {
        j += 1;
      }
    }
    const rows = [];
    let leftAt = 0;
    let rightAt = 0;
    matches.concat([[left.length, right.length]]).forEach(function (match) {
      while (leftAt < match[0]) {
        rows.push({ before: left[leftAt++], after: null, status: "deleted", strategy: "none" });
      }
      while (rightAt < match[1]) {
        rows.push({ before: null, after: right[rightAt++], status: "added", strategy: "none" });
      }
      if (leftAt < left.length && rightAt < right.length) {
        const beforeBlock = left[leftAt++];
        const afterBlock = right[rightAt++];
        const same = beforeBlock.contentHash === afterBlock.contentHash;
        rows.push({
          before: beforeBlock,
          after: afterBlock,
          status: same ? "aligned" : "changed",
          strategy: beforeBlock.id === afterBlock.id ? "stable-id" : "content-hash",
        });
      }
    });
    return rows;
  }

  function comparisonLayout(width, mode, mobileSide) {
    const selected = ["side-by-side", "inline", "updated-only"].includes(mode)
      ? mode : "side-by-side";
    const narrow = Number(width) < 760;
    if (selected === "updated-only") {
      return { mode: selected, narrow, showBefore: false, showAfter: true };
    }
    if (selected === "inline") {
      return { mode: selected, narrow, showBefore: true, showAfter: true };
    }
    if (narrow) {
      const before = mobileSide !== "after";
      return { mode: selected, narrow, showBefore: before, showAfter: !before };
    }
    return { mode: selected, narrow, showBefore: true, showAfter: true };
  }

  function synchronizeScroll(before, after) {
    let locked = false;
    function bind(source, target) {
      return function () {
        if (locked) return;
        locked = true;
        const sourceRange = Math.max(1, source.scrollHeight - source.clientHeight);
        const targetRange = Math.max(0, target.scrollHeight - target.clientHeight);
        target.scrollTop = (source.scrollTop / sourceRange) * targetRange;
        queueMicrotask(function () { locked = false; });
      };
    }
    const fromBefore = bind(before, after);
    const fromAfter = bind(after, before);
    before.addEventListener("scroll", fromBefore);
    after.addEventListener("scroll", fromAfter);
    return {
      destroy: function () {
        before.removeEventListener("scroll", fromBefore);
        after.removeEventListener("scroll", fromAfter);
      },
    };
  }

  // Lands on the normal atom reading view with Review Mode intent.
  // Comparison overlay is opt-in via an explicit Show changes control.
  function comparisonUrl(href, issueNumber, focus) {
    const url = new URL(href, "https://help.local/");
    url.searchParams.set("review", "1");
    url.searchParams.set("issue", String(issueNumber));
    if (focus) url.searchParams.set("focus", focus);
    return url.pathname.replace(/^\//, "") + url.search + url.hash;
  }

  function badgeValue(count) {
    const value = Math.max(0, Number(count) || 0);
    return {
      text: value > 99 ? "99+" : String(value),
      label: value + (value === 1
        ? " review action waiting on you"
        : " review actions waiting on you"),
    };
  }

  function privateReviewActive(session, enabled) {
    return Boolean(session && session.authenticated && enabled);
  }

  function atomBlocks(pack, atom) {
    const blocks = (atom && atom.blocks ? atom.blocks : []).slice();
    if (atom && atom.diagram) {
      const diagram = (pack.diagrams || []).find((item) => item.id === atom.diagram);
      if (diagram && diagram.reviewBlockId) {
        blocks.push({
          id: diagram.reviewBlockId,
          contentHash: diagram.contentHash || "",
        });
      }
    }
    return blocks;
  }

  function actionBucket(target, key) {
    if (!target[key]) target[key] = { count: 0, actions: [] };
    return target[key];
  }

  function actionableHierarchy(pack, dashboard) {
    const atoms = new Map((pack.atoms || []).map((atom) => [atom.id, atom]));
    const hubs = new Map((pack.hubs || []).map((hub) => [hub.id, hub]));
    const baselines = (dashboard && dashboard.baselines) || {};
    const threads = (dashboard && (dashboard.threads || dashboard.comments)) || [];
    const actionsById = new Map();
    const actionableThreadBlocks = new Set();

    threads.forEach((thread) => {
      const annotation = thread.annotation || {};
      const atomId = annotation.atomId || thread.atomId;
      const blockId = annotation.blockId || thread.blockId;
      const open = !thread.state || thread.state === "open";
      const awaitingCarl = thread.awaitingCarl === true || thread.ready === true;
      if (!open || !awaitingCarl || !atomId) return;
      const targetAtom = thread.targetAtom;
      const isNewContent = !atoms.has(atomId) &&
        targetAtom &&
        targetAtom.id === atomId &&
        Array.isArray(targetAtom.hubs) &&
        targetAtom.hubs.length > 0;
      if (!atoms.has(atomId) && !isNewContent) return;
      if (isNewContent) {
        const baseline = baselines[atomId];
        const packAtom = atoms.get(atomId);
        // Carl marked this After version reviewed — do not keep Needs review
        // solely from the parent Ready / new-content thread.
        if (
          baseline &&
          baseline.contentHash &&
          (
            (packAtom && packAtom.contentHash === baseline.contentHash) ||
            (targetAtom && targetAtom.contentHash === baseline.contentHash) ||
            !packAtom
          )
        ) {
          return;
        }
        actionsById.set("thread:" + thread.number + ":awaiting-carl", {
          id: "thread:" + thread.number + ":awaiting-carl",
          kind: "new-content",
          atomId,
          blockId: null,
          issueNumber: thread.number,
          target: "new-content",
          targetAtom,
        });
        return;
      }
      const currentIds = new Set(atomBlocks(pack, atoms.get(atomId)).map((item) => item.id));
      const orphaned = !blockId || !currentIds.has(blockId);
      const action = {
        id: "thread:" + thread.number + ":awaiting-carl",
        kind: annotation.type === "discuss-this" ? "discussion" : "thread",
        atomId,
        blockId: orphaned ? null : blockId,
        issueNumber: thread.number,
        target: orphaned ? "changed-or-removed" : blockId,
      };
      actionsById.set(action.id, action);
      if (blockId) actionableThreadBlocks.add(atomId + ":" + blockId);
    });

    Object.keys(baselines).forEach((atomId) => {
      const atom = atoms.get(atomId);
      const baseline = baselines[atomId];
      if (!atom || !baseline || !Array.isArray(baseline.blocks)) return;
      const current = atomBlocks(pack, atom);
      const oldById = new Map(baseline.blocks.map((item) => [item.id, item]));
      const nowById = new Map(current.map((item) => [item.id, item]));
      current.forEach((block) => {
        const old = oldById.get(block.id);
        if (old && old.contentHash === block.contentHash) return;
        if (actionableThreadBlocks.has(atomId + ":" + block.id)) return;
        const oldHash = old ? old.contentHash : "none";
        const action = {
          id: ["changed", atomId, block.id, oldHash, block.contentHash].join(":"),
          kind: "changed-block",
          atomId,
          blockId: block.id,
          target: block.id,
        };
        actionsById.set(action.id, action);
      });
      baseline.blocks.forEach((block) => {
        if (nowById.has(block.id)) return;
        if (actionableThreadBlocks.has(atomId + ":" + block.id)) return;
        const action = {
          id: ["orphan", atomId, block.id, block.contentHash, "removed"].join(":"),
          kind: "orphan",
          atomId,
          blockId: null,
          removedBlockId: block.id,
          target: "changed-or-removed",
        };
        actionsById.set(action.id, action);
      });
    });

    const articles = new Map((pack.articles || []).map((article) => [article.id, article]));
    const result = {
      total: actionsById.size,
      actions: Array.from(actionsById.values()),
      hubs: {},
      articles: {},
      atoms: {},
      blocks: {},
      orphans: {},
      newContent: {},
    };
    result.actions.forEach((action) => {
      const atom = atoms.get(action.atomId) || action.targetAtom;
      if (!atom) return;
      const atomBucket = actionBucket(result.atoms, action.atomId);
      atomBucket.count += 1;
      atomBucket.actions.push(action);
      if (action.kind === "new-content") {
        const newBucket = actionBucket(result.newContent, action.atomId);
        newBucket.count += 1;
        newBucket.actions.push(action);
        newBucket.title = atom.title;
        newBucket.hubs = (atom.hubs || []).slice();
        newBucket.articles = (atom.articles || []).slice();
      } else if (action.blockId) {
        if (!result.blocks[action.atomId]) result.blocks[action.atomId] = {};
        const blockBucket = actionBucket(result.blocks[action.atomId], action.blockId);
        blockBucket.count += 1;
        blockBucket.actions.push(action);
      } else {
        const orphanBucket = actionBucket(result.orphans, action.atomId);
        orphanBucket.count += 1;
        orphanBucket.actions.push(action);
      }
      const memberships = new Set(atom.hubs || []);
      hubs.forEach((hub) => {
        if ((hub.atomIds || []).includes(action.atomId)) memberships.add(hub.id);
      });
      memberships.forEach((hubId) => {
        const hubBucket = actionBucket(result.hubs, hubId);
        hubBucket.count += 1;
        hubBucket.actions.push(action);
      });
      const articleMemberships = new Set(atom.articles || []);
      articles.forEach((article) => {
        if ((article.atomIds || []).includes(action.atomId)) {
          articleMemberships.add(article.id);
        }
      });
      articleMemberships.forEach((articleId) => {
        const articleBucket = actionBucket(result.articles, articleId);
        articleBucket.count += 1;
        articleBucket.actions.push(action);
      });
    });
    return result;
  }

  const LIFECYCLE_STATUSES = {
    approved: "approved",
    requireReview: "require-review",
    inReview: "in-review",
  };

  const LIFECYCLE_TURNS = {
    yourTurn: "your-turn",
    waitingForAgent: "waiting-for-agent",
  };

  function threadAtomId(thread) {
    return (
      (thread && thread.atomId) ||
      (thread && thread.annotation && thread.annotation.atomId) ||
      (thread && thread.targetAtom && thread.targetAtom.id) ||
      null
    );
  }

  function threadType(thread) {
    return (
      (thread && thread.annotation && thread.annotation.type) ||
      (thread && thread.type) ||
      ""
    );
  }

  function threadIsOpen(thread) {
    return Boolean(thread && (!thread.state || thread.state === "open"));
  }

  function isFixThread(thread) {
    const type = threadType(thread);
    return type === "fix-this" || type === "";
  }

  function isDiscussThread(thread) {
    return threadType(thread) === "discuss-this";
  }

  function migrateAtomLifecycleRecord(record) {
    if (!record || typeof record !== "object" || Array.isArray(record)) return null;
    const contentHash = record.contentHash || null;
    if (
      record.status === LIFECYCLE_STATUSES.approved ||
      record.status === LIFECYCLE_STATUSES.requireReview ||
      record.status === LIFECYCLE_STATUSES.inReview
    ) {
      return {
        status: record.status,
        turn:
          record.status === LIFECYCLE_STATUSES.inReview
            ? (
              record.turn === LIFECYCLE_TURNS.waitingForAgent
                ? LIFECYCLE_TURNS.waitingForAgent
                : LIFECYCLE_TURNS.yourTurn
            )
            : null,
        contentHash,
        packVersion: record.packVersion || null,
        blocks: Array.isArray(record.blocks) ? record.blocks : null,
        approvedAt: record.approvedAt || record.reviewedAt || null,
        reviewer: record.reviewer || null,
        legacy: false,
      };
    }
    // v1 baseline stamp → provisional Approved (resolve may demote).
    if (contentHash) {
      return {
        status: LIFECYCLE_STATUSES.approved,
        turn: null,
        contentHash,
        packVersion: record.packVersion || null,
        blocks: Array.isArray(record.blocks) ? record.blocks : null,
        approvedAt: record.reviewedAt || null,
        reviewer: record.reviewer || null,
        legacy: true,
      };
    }
    return null;
  }

  function atomThreadsFor(dashboard, atomId) {
    const threads = (dashboard && (dashboard.threads || dashboard.comments)) || [];
    return threads.filter(function (thread) {
      return threadAtomId(thread) === atomId;
    });
  }

  function openFixOrReadyBlocksApprove(threads) {
    return (threads || []).some(function (thread) {
      if (!threadIsOpen(thread)) return false;
      if (isDiscussThread(thread)) return false;
      if (threadType(thread) === "replace-this") return false;
      // Open Fix this (any turn) blocks Approve. Ready is usually Fix this awaiting Carl.
      return isFixThread(thread);
    });
  }

  function hasAwaitingCarl(threads) {
    return (threads || []).some(function (thread) {
      return threadIsOpen(thread) && (thread.awaitingCarl === true || thread.ready === true);
    });
  }

  function hasAwaitingAgent(threads) {
    return (threads || []).some(function (thread) {
      if (!threadIsOpen(thread)) return false;
      if (thread.awaitingCarl === true || thread.ready === true) return false;
      return thread.awaitingAgent === true;
    });
  }

  function hasOpenSessionThread(threads) {
    return (threads || []).some(function (thread) {
      if (!threadIsOpen(thread)) return false;
      const type = threadType(thread);
      return type === "fix-this" || type === "discuss-this" || type === "";
    });
  }

  /**
   * Resolve durable + inferred atom lifecycle for display and chrome.
   * options: { isNewContent, buildStatus }
   */
  function resolveAtomLifecycle(atomId, pack, dashboard, options) {
    const opts = options || {};
    const atoms = (pack && pack.atoms) || [];
    const atom = atoms.find(function (item) { return item.id === atomId; }) || null;
    const baselines = (dashboard && dashboard.baselines) || {};
    let record = migrateAtomLifecycleRecord(baselines[atomId]);
    const threads = atomThreadsFor(dashboard, atomId);
    const buildWaiting =
      opts.buildStatus === "queued" || opts.buildStatus === "building";
    const ready = hasAwaitingCarl(threads);
    const waitingAgent = hasAwaitingAgent(threads) || buildWaiting;
    const sessionOpen = hasOpenSessionThread(threads);
    const inPack = Boolean(atom);

    // Sensible migration: open Fix/Discuss or legacy reviewed+waiting ⇒ In review.
    if (record && record.legacy) {
      if (sessionOpen || waitingAgent || ready) {
        record = {
          status: LIFECYCLE_STATUSES.inReview,
          turn: ready
            ? LIFECYCLE_TURNS.yourTurn
            : (waitingAgent ? LIFECYCLE_TURNS.waitingForAgent : LIFECYCLE_TURNS.yourTurn),
          contentHash: record.contentHash,
          packVersion: record.packVersion,
          blocks: record.blocks,
          approvedAt: record.approvedAt,
          reviewer: record.reviewer,
          legacy: true,
        };
      } else if (atom && record.contentHash && atom.contentHash !== record.contentHash) {
        record = {
          status: LIFECYCLE_STATUSES.requireReview,
          turn: null,
          contentHash: record.contentHash,
          packVersion: record.packVersion,
          blocks: record.blocks,
          approvedAt: record.approvedAt,
          reviewer: record.reviewer,
          legacy: true,
        };
      }
    } else if (!record && sessionOpen) {
      record = {
        status: LIFECYCLE_STATUSES.inReview,
        turn: ready
          ? LIFECYCLE_TURNS.yourTurn
          : (waitingAgent ? LIFECYCLE_TURNS.waitingForAgent : LIFECYCLE_TURNS.yourTurn),
        contentHash: null,
        packVersion: null,
        blocks: null,
        approvedAt: null,
        reviewer: null,
        legacy: true,
      };
    }

    let status;
    let turn = null;

    if (record && record.status === LIFECYCLE_STATUSES.inReview) {
      status = LIFECYCLE_STATUSES.inReview;
      turn = record.turn || LIFECYCLE_TURNS.yourTurn;
      if (buildWaiting) turn = LIFECYCLE_TURNS.waitingForAgent;
      else if (turn === LIFECYCLE_TURNS.waitingForAgent && ready) {
        turn = LIFECYCLE_TURNS.yourTurn;
      }
    } else if (record && record.status === LIFECYCLE_STATUSES.approved) {
      if (atom && record.contentHash && atom.contentHash !== record.contentHash) {
        status = LIFECYCLE_STATUSES.requireReview;
      } else {
        status = LIFECYCLE_STATUSES.approved;
      }
    } else if (record && record.status === LIFECYCLE_STATUSES.requireReview) {
      status = LIFECYCLE_STATUSES.requireReview;
    } else if (opts.isNewContent || (!inPack && !record)) {
      status = LIFECYCLE_STATUSES.requireReview;
    } else if (inPack) {
      // Live pack atoms without a lifecycle record start Approved.
      status = LIFECYCLE_STATUSES.approved;
    } else {
      status = LIFECYCLE_STATUSES.requireReview;
    }

    let phase;
    if (status === LIFECYCLE_STATUSES.approved) phase = "approved";
    else if (status === LIFECYCLE_STATUSES.requireReview) phase = "require-review";
    else if (turn === LIFECYCLE_TURNS.waitingForAgent) phase = "waiting-agent";
    else phase = "your-turn";

    const approveBlocked = openFixOrReadyBlocksApprove(threads);
    return {
      atomId,
      status,
      turn,
      phase,
      contentHash: record && record.contentHash ? record.contentHash : null,
      canStartReview:
        status === LIFECYCLE_STATUSES.approved ||
        status === LIFECYCLE_STATUSES.requireReview,
      canApprove:
        status === LIFECYCLE_STATUSES.inReview && !approveBlocked,
      approveBlocked,
      approveBlockReason: approveBlocked
        ? "Resolve or delete open Fix this / Ready threads before Approve. Discuss may remain."
        : null,
    };
  }

  function lifecyclePhaseLabel(phase) {
    if (phase === "approved") return "Approved";
    if (phase === "require-review") return "Require review";
    if (phase === "waiting-agent") return "Waiting for agent";
    if (phase === "your-turn") return "Your turn";
    return "Require review";
  }

  return {
    normalize,
    safeText,
    limitedMarkdown,
    captureQuote,
    captureSelection,
    resolveAnchor,
    locateQuoteOffsets,
    replaceQuoteInBlock,
    diffWords,
    changedBlocks,
    alignAtomBlocks,
    comparisonLayout,
    synchronizeScroll,
    comparisonUrl,
    badgeValue,
    privateReviewActive,
    actionableHierarchy,
    LIFECYCLE_STATUSES,
    LIFECYCLE_TURNS,
    migrateAtomLifecycleRecord,
    resolveAtomLifecycle,
    lifecyclePhaseLabel,
    openFixOrReadyBlocksApprove,
    threadAtomId,
  };
});
