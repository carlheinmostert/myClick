(function (root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  root.HelpReviewCore = api;
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  function normalize(value) {
    return String(value || "").replace(/\s+/g, " ").trim();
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

  return { normalize, captureSelection, resolveAnchor, diffWords, changedBlocks };
});
