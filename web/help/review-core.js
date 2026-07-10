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

  function captureSelection(selection, block) {
    const quote = normalize(selection && selection.toString());
    const text = normalize(block && block.textContent);
    if (!quote || !text) return null;
    const offset = text.indexOf(quote);
    if (offset < 0) return null;
    return {
      quote,
      prefix: text.slice(Math.max(0, offset - 48), offset),
      suffix: text.slice(offset + quote.length, offset + quote.length + 48),
    };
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
      if (!open || !awaitingCarl || !atomId || !atoms.has(atomId)) return;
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

    const result = {
      total: actionsById.size,
      actions: Array.from(actionsById.values()),
      hubs: {},
      atoms: {},
      blocks: {},
      orphans: {},
    };
    result.actions.forEach((action) => {
      const atom = atoms.get(action.atomId);
      if (!atom) return;
      const atomBucket = actionBucket(result.atoms, action.atomId);
      atomBucket.count += 1;
      atomBucket.actions.push(action);
      if (action.blockId) {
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
    });
    return result;
  }

  return {
    normalize,
    safeText,
    limitedMarkdown,
    captureSelection,
    resolveAnchor,
    diffWords,
    changedBlocks,
    badgeValue,
    privateReviewActive,
    actionableHierarchy,
  };
});
