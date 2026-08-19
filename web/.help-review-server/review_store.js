"use strict";

const crypto = require("node:crypto");
const Workflow = require("./review_workflow");

const REPO = "carlheinmostert/myclick-help";
const LABELS = {
  review: "help-review",
  fix: "help-review:fix-this",
  discuss: "help-review:discuss-this",
  replace: "help-review:replace-this",
  ready: "help-review:ready",
  awaitingCarl: "help-review:awaiting-carl",
  awaitingAgent: "help-review:awaiting-agent",
  system: "help-review:system",
};
const ANNOTATION_TYPES = ["fix-this", "discuss-this", "replace-this"];
const WORKFLOW_ISSUE_TITLE = "[Help review] Workflow requests";
const WORKFLOW_EVENT = "help-review-workflow";
const ID = /^[a-z0-9][a-z0-9:-]{0,127}$/;
const BLOCK_ID = /^b-[a-f0-9]{12}$/;
const HASH = /^[a-f0-9]{64}$/;
const BODY_START = "<!-- myclick-help-review:v1\n";
const BODY_END = "\n-->";
const COMPARISON_START = "<!-- myclick-help-review-comparison:v1\n";
const COMPARISON_END = "\n-->";
const ALLOWED_HUB_IDS = new Set([
  "getting-oriented",
  "photographing",
  "looking-after-people",
  "running-a-click",
  "receiving-streams",
  "school",
]);
const ALLOWED_ARTICLE_IDS = new Set([
  "getting-started",
  "school-walkthrough",
]);

function cleanString(value, max, required) {
  const text = String(value == null ? "" : value).replace(/\u0000/g, "").trim();
  if (required && !text) throw new Error("required field is empty");
  if (text.length > max) throw new Error("field exceeds " + max + " characters");
  return text;
}

function validateAnnotation(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new Error("annotation must be an object");
  }
  const compositionId = cleanString(input.compositionId, 128, true);
  const atomId = input.atomId ? cleanString(input.atomId, 128, false) : null;
  const blockId = cleanString(input.blockId, 64, true);
  const type = input.type || "fix-this";
  if (!ID.test(compositionId)) throw new Error("invalid compositionId");
  if (atomId && !ID.test(atomId)) throw new Error("invalid atomId");
  if (!BLOCK_ID.test(blockId)) throw new Error("invalid blockId");
  if (!ANNOTATION_TYPES.includes(type)) throw new Error("invalid annotation type");
  const contentHash = cleanString(input.contentHash, 64, true);
  if (!HASH.test(contentHash)) throw new Error("invalid contentHash");
  const replacement = type === "replace-this"
    ? cleanString(input.replacement, 4000, true)
    : cleanString(input.replacement, 4000, false);
  if (type === "replace-this") {
    if (cleanString(input.mediaIdentity, 256, false)) {
      throw new Error("Replace this only works on text selections");
    }
    if (!cleanString(input.quote, 4000, true)) {
      throw new Error("Replace this requires a selected quote");
    }
  }
  const comment = type === "replace-this" && !cleanString(input.comment, 8000, false)
    ? "Replaced in place.\n\n**Before:** " +
      cleanString(input.quote, 4000, true) +
      "\n\n**After:** " +
      replacement
    : cleanString(input.comment, 8000, true);
  const annotation = {
    schemaVersion: 1,
    compositionId,
    atomId,
    blockId,
    quote: cleanString(input.quote, 4000, false),
    prefix: cleanString(input.prefix, 256, false),
    suffix: cleanString(input.suffix, 256, false),
    mediaIdentity: cleanString(input.mediaIdentity, 256, false),
    packVersion: cleanString(input.packVersion, 32, true),
    contentHash,
    originalSnapshot: cleanString(input.originalSnapshot, 16000, true),
    type,
    comment,
    pageUrl: cleanString(input.pageUrl, 2048, false),
  };
  if (replacement) annotation.replacement = replacement;
  if (atomId && input.atomSnapshot) {
    annotation.atomSnapshot = validateAtomSnapshot(input.atomSnapshot, atomId);
  }
  return annotation;
}

function comparisonChildAnnotation(input, comparison) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new Error("comparison annotation must be an object");
  }
  if (input.comparisonSide !== "after") {
    throw new Error("only the trusted After comparison can receive new comments");
  }
  const parentIssueNumber = Number(input.parentIssueNumber);
  if (
    !Number.isInteger(parentIssueNumber) ||
    parentIssueNumber < 1 ||
    parentIssueNumber !== comparison.issueNumber
  ) throw new Error("comparison parent issue does not match");
  const atomId = cleanString(input.atomId, 128, true);
  if (atomId !== comparison.atomId) throw new Error("comparison atom does not match");
  const blockId = cleanString(input.blockId, 64, true);
  const after = comparison.after.atom;
  let target = (after.blocks || []).find((block) => block.id === blockId);
  let mediaIdentity = cleanString(input.mediaIdentity, 256, false);
  const diagrams = diagramSnapshotsFor(after);
  const matchedDiagram = diagrams.find((diagram) => diagram.reviewBlockId === blockId);
  if (!target && matchedDiagram) {
    const expectedMedia = "diagram:" + matchedDiagram.id;
    if (mediaIdentity && mediaIdentity !== expectedMedia) {
      throw new Error("media identity does not match durable After snapshot");
    }
    mediaIdentity = expectedMedia;
    target = {
      id: blockId,
      contentHash: matchedDiagram.contentHash,
      snapshot: matchedDiagram.alt || matchedDiagram.id,
    };
  }
  if (!target) throw new Error("block is not present in the durable After snapshot");
  if (mediaIdentity) {
    if (mediaIdentity.startsWith("diagram:")) {
      const diagram = diagrams.find((item) => "diagram:" + item.id === mediaIdentity);
      if (!diagram || blockId !== diagram.reviewBlockId) {
        throw new Error("media identity is not present in the durable After snapshot");
      }
    } else {
      const match = /^concept-icon:([a-z0-9][a-z0-9:-]{0,127})$/.exec(mediaIdentity);
      const iconId = match && match[1];
      const escaped = iconId && iconId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      if (!iconId || !(new RegExp(
        "data-icon-id=[\"']" + escaped + "[\"']"
      )).test(after.bodyHtml || "")) {
        throw new Error("media identity is not present in the durable After snapshot");
      }
    }
  }
  const snapshot = cleanString(target.snapshot || mediaIdentity, 16000, true);
  const quote = cleanString(input.quote, 4000, false) || snapshot;
  const normalizedSnapshot = snapshot.replace(/\s+/g, " ").trim();
  const normalizedQuote = quote.replace(/\s+/g, " ").trim();
  const offset = normalizedSnapshot.indexOf(normalizedQuote);
  if (offset < 0) {
    throw new Error("selected quote is not present in the durable After block");
  }
  const prefix = cleanString(input.prefix, 256, false);
  const suffix = cleanString(input.suffix, 256, false);
  const normalizedPrefix = prefix.replace(/\s+/g, " ").trim();
  const normalizedSuffix = suffix.replace(/\s+/g, " ").trim();
  if (normalizedPrefix &&
      !normalizedSnapshot.slice(0, Math.max(0, offset)).trimEnd().endsWith(normalizedPrefix)) {
    throw new Error("selected prefix does not match the durable After block");
  }
  if (normalizedSuffix &&
      !normalizedSnapshot.slice(offset + normalizedQuote.length).trimStart().startsWith(normalizedSuffix)) {
    throw new Error("selected suffix does not match the durable After block");
  }
  const annotation = validateAnnotation({
    compositionId: "atom:" + atomId,
    atomId,
    blockId,
    quote,
    prefix,
    suffix,
    mediaIdentity,
    packVersion: "preview-pr-" + comparison.pullRequest.number,
    contentHash: target.contentHash,
    originalSnapshot: snapshot,
    atomSnapshot: after,
    type: input.type,
    comment: input.comment,
    pageUrl: "",
  });
  annotation.reviewContext = {
    kind: "comparison-after",
    parentIssueNumber,
    batchId: comparison.batchId,
    pullRequest: comparison.pullRequest,
    preview: comparison.preview,
    commits: comparison.commits,
  };
  return annotation;
}

function validateBaseline(input) {
  const atomId = cleanString(input && input.atomId, 128, true);
  if (!ID.test(atomId)) throw new Error("invalid atomId");
  const hash = cleanString(input.contentHash, 64, true);
  if (!HASH.test(hash)) throw new Error("invalid contentHash");
  if (!Array.isArray(input.blocks) || input.blocks.length > 300) {
    throw new Error("blocks must be an array of at most 300 items");
  }
  const baseline = {
    atomId,
    packVersion: cleanString(input.packVersion, 32, true),
    contentHash: hash,
    reviewedAt: new Date().toISOString(),
    blocks: input.blocks.map((block) => {
      const id = cleanString(block.id, 64, true);
      const blockHash = cleanString(block.contentHash, 64, true);
      if (!BLOCK_ID.test(id) || !HASH.test(blockHash)) throw new Error("invalid baseline block");
      return {
        id,
        contentHash: blockHash,
        snapshot: cleanString(block.snapshot, 16000, true),
      };
    }),
  };
  if (input.atomSnapshot) baseline.atomSnapshot = validateAtomSnapshot(input.atomSnapshot, atomId);
  return baseline;
}

function validateAtomSnapshot(input, expectedId) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new Error("full atom snapshot is required");
  }
  const id = cleanString(input.id, 128, true);
  if (!ID.test(id) || (expectedId && id !== expectedId)) throw new Error("invalid atom snapshot id");
  const contentHash = cleanString(input.contentHash, 64, true);
  if (!HASH.test(contentHash)) throw new Error("invalid atom snapshot hash");
  if (!Array.isArray(input.blocks) || input.blocks.length > 300) {
    throw new Error("atom snapshot blocks must be an array");
  }
  const atom = {
    id,
    title: cleanString(input.title, 512, true),
    summary: cleanString(input.summary, 4000, false),
    hubs: Array.isArray(input.hubs)
      ? input.hubs.map((hub) => cleanString(hub, 128, true)).filter((hub) => ID.test(hub))
      : [],
    bodyHtml: cleanString(input.bodyHtml, 120000, false),
    contentHash,
    blocks: input.blocks.map((block) => {
      const blockId = cleanString(block.id, 64, true);
      const blockHash = cleanString(block.contentHash, 64, true);
      if (!BLOCK_ID.test(blockId) || !HASH.test(blockHash)) {
        throw new Error("invalid atom snapshot block");
      }
      return {
        id: blockId,
        tag: cleanString(block.tag, 16, false),
        contentHash: blockHash,
        snapshot: cleanString(block.snapshot, 16000, false),
      };
    }),
  };
  if (Array.isArray(input.articles)) {
    atom.articles = input.articles
      .map((articleId) => cleanString(articleId, 128, true))
      .filter((articleId) => ID.test(articleId));
  }
  const rawDiagrams = Array.isArray(input.diagramSnapshots)
    ? input.diagramSnapshots
    : input.diagramSnapshot
      ? [input.diagramSnapshot]
      : [];
  if (rawDiagrams.length) {
    if (rawDiagrams.length > 20) throw new Error("too many diagram snapshots");
    atom.diagramSnapshots = rawDiagrams.map(validateDiagramSnapshot);
  }
  return atom;
}

function validateDiagramSnapshot(diagram) {
  if (!diagram || typeof diagram !== "object" || Array.isArray(diagram)) {
    throw new Error("invalid diagram snapshot");
  }
  const clean = {
    id: cleanString(diagram.id, 128, true),
    alt: cleanString(diagram.alt, 4000, false),
    svg: cleanString(diagram.svg, 120000, true),
    reviewBlockId: cleanString(diagram.reviewBlockId, 64, true),
    contentHash: cleanString(diagram.contentHash, 64, true),
    hotspots: Array.isArray(diagram.hotspots) ? diagram.hotspots.slice(0, 100) : [],
  };
  if (!ID.test(clean.id) || !BLOCK_ID.test(clean.reviewBlockId) || !HASH.test(clean.contentHash)) {
    throw new Error("invalid diagram snapshot");
  }
  return clean;
}

function diagramSnapshotsFor(atom) {
  if (!atom || typeof atom !== "object") return [];
  if (Array.isArray(atom.diagramSnapshots) && atom.diagramSnapshots.length) {
    return atom.diagramSnapshots;
  }
  return atom.diagramSnapshot ? [atom.diagramSnapshot] : [];
}

function isParsedComparisonMetadataComment(body) {
  return Boolean(parseComparisonMetadata(body));
}

function visibleReviewComments(comments) {
  return (comments || []).filter(function (comment) {
    return !isParsedComparisonMetadataComment(comment && comment.body);
  });
}

function reviewTargetMetadata(input, expectedId, allowedHubIds, allowedArticleIds) {
  const allowed = allowedHubIds instanceof Set ? allowedHubIds : ALLOWED_HUB_IDS;
  const allowedArticles = allowedArticleIds instanceof Set
    ? allowedArticleIds
    : ALLOWED_ARTICLE_IDS;
  const rawHubs = input && input.hubs;
  if (
    !Array.isArray(rawHubs) ||
    !rawHubs.length ||
    rawHubs.some((hubId) => {
      const clean = cleanString(hubId, 128, true);
      return !ID.test(clean) || clean !== hubId || !allowed.has(clean);
    })
  ) throw new Error("review target must name only current Help hubs");
  const atom = validateAtomSnapshot(input, expectedId);
  const hubs = Array.from(new Set(atom.hubs));
  const rawArticles = Array.isArray(input && input.articles) ? input.articles : [];
  if (rawArticles.some((articleId) => {
    const clean = cleanString(articleId, 128, true);
    return !ID.test(clean) || clean !== articleId || !allowedArticles.has(clean);
  })) throw new Error("review target must name only current Help reading paths");
  const articles = Array.from(new Set(rawArticles));
  return {
    id: atom.id,
    title: atom.title,
    hubs,
    articles,
  };
}

function previewUrlAllowed(value, packOnly) {
  try {
    const url = new URL(value);
    const previewHost =
      /^myclick-[a-z0-9-]+-carlheinmosterts-projects\.vercel\.app$/.test(url.hostname);
    if (
      url.protocol !== "https:" ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      (url.hostname !== "myclick.camera" && !previewHost)
    ) return false;
    if (packOnly && !/^\/help\/pack\/[a-zA-Z0-9._-]+\.json$/.test(url.pathname)) return false;
    if (!packOnly && url.pathname !== "/") return false;
    return true;
  } catch (_) {
    return false;
  }
}

function validateComparisonMetadata(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new Error("comparison metadata must be an object");
  }
  const atomId = cleanString(input.atomId, 128, true);
  const issueNumber = Number(input.issueNumber);
  const pullNumber = Number(input.pullRequest && input.pullRequest.number);
  const pullUrl = cleanString(input.pullRequest && input.pullRequest.url, 2048, true);
  const previewBase = cleanString(input.preview && input.preview.baseUrl, 2048, true);
  const previewPack = cleanString(input.preview && input.preview.packUrl, 2048, true);
  const packSha256 = cleanString(input.preview && input.preview.packSha256, 64, true);
  const baseCommit = cleanString(input.commits && input.commits.base, 40, true);
  const headCommit = cleanString(input.commits && input.commits.head, 40, true);
  if (!ID.test(atomId) || !Number.isInteger(issueNumber) || issueNumber < 1) {
    throw new Error("invalid comparison issue identity");
  }
  if (
    !Number.isInteger(pullNumber) ||
    pullNumber < 1 ||
    pullUrl !== "https://github.com/" + REPO + "/pull/" + pullNumber
  ) throw new Error("invalid comparison pull request");
  if (!previewUrlAllowed(previewBase, false) || !previewUrlAllowed(previewPack, true)) {
    throw new Error("preview URL is not allowlisted");
  }
  if (
    new URL(previewBase).origin !== new URL(previewPack).origin ||
    !HASH.test(packSha256) ||
    !/^[a-f0-9]{40}$/.test(baseCommit) ||
    !/^[a-f0-9]{40}$/.test(headCommit)
  ) throw new Error("invalid preview source identity");
  const beforeSource = cleanString(input.before && input.before.source, 32, true);
  if (!["last-reviewed", "comment-created", "not-present"].includes(beforeSource)) {
    throw new Error("invalid before snapshot source");
  }
  return {
    schemaVersion: 1,
    batchId: cleanString(input.batchId, 128, true),
    atomId,
    issueNumber,
    pullRequest: { number: pullNumber, url: pullUrl },
    preview: {
      baseUrl: previewBase.replace(/\/$/, ""),
      packUrl: previewPack,
      packSha256,
    },
    commits: { base: baseCommit, head: headCommit },
    before: {
      source: beforeSource,
      atom: validateAtomSnapshot(input.before.atom, atomId),
    },
    after: {
      atom: validateAtomSnapshot(input.after && input.after.atom, atomId),
    },
    createdAt: new Date(cleanString(input.createdAt, 64, true)).toISOString(),
  };
}

function comparisonMetadataComment(value) {
  return COMPARISON_START + JSON.stringify(validateComparisonMetadata(value)) + COMPARISON_END;
}

function parseComparisonMetadata(body) {
  const text = String(body || "");
  const start = text.indexOf(COMPARISON_START);
  if (start < 0) return null;
  const end = text.indexOf(COMPARISON_END, start + COMPARISON_START.length);
  if (end < 0) return null;
  try {
    return validateComparisonMetadata(JSON.parse(
      text.slice(start + COMPARISON_START.length, end)
    ));
  } catch (_) {
    return null;
  }
}

function selectBeforeSnapshot(baseline, annotation) {
  if (baseline && baseline.atomSnapshot) {
    return { source: "last-reviewed", atom: validateAtomSnapshot(baseline.atomSnapshot) };
  }
  if (annotation && annotation.atomSnapshot) {
    return { source: "comment-created", atom: validateAtomSnapshot(annotation.atomSnapshot) };
  }
  throw new Error(
    "No durable full atom snapshot exists for Before. Rebuild the review batch metadata."
  );
}

function issueBody(annotation) {
  const metadata = Object.assign({}, annotation);
  delete metadata.comment;
  return (
    BODY_START +
    JSON.stringify(metadata) +
    BODY_END +
    "\n\n## Reviewer note\n\n" +
    annotation.comment +
    "\n\n## Original block snapshot\n\n> " +
    annotation.originalSnapshot.replace(/\n/g, "\n> ")
  );
}

function parseIssueBody(body) {
  const start = String(body || "").indexOf(BODY_START);
  if (start < 0) return null;
  const end = body.indexOf(BODY_END, start + BODY_START.length);
  if (end < 0) return null;
  try {
    return JSON.parse(body.slice(start + BODY_START.length, end));
  } catch (_) {
    return null;
  }
}

function parseReviewerNote(body) {
  const text = String(body || "");
  const startMarker = "\n\n## Reviewer note\n\n";
  const endMarker = "\n\n## Original block snapshot\n\n";
  const start = text.indexOf(startMarker);
  if (start < 0) return "";
  const from = start + startMarker.length;
  const end = text.indexOf(endMarker, from);
  return cleanString(text.slice(from, end < 0 ? undefined : end), 8000, false);
}

function titleFor(annotation) {
  const target = annotation.atomId || annotation.compositionId;
  const quote = (annotation.quote || annotation.mediaIdentity || "whole block")
    .replace(/\s+/g, " ")
    .slice(0, 72);
  return "[Help review] " + target + ": " + quote;
}

async function github(token, path, options) {
  const response = await fetch("https://api.github.com" + path, {
    method: (options && options.method) || "GET",
    headers: {
      Accept: "application/vnd.github+json",
      Authorization: "Bearer " + token,
      "Content-Type": "application/json",
      "User-Agent": "myclick-help-review",
      "X-GitHub-Api-Version": "2022-11-28",
    },
    body: options && options.body ? JSON.stringify(options.body) : undefined,
  });
  let value = {};
  if (typeof response.text === "function") {
    const raw = await response.text();
    value = raw ? JSON.parse(raw) : {};
  } else if (typeof response.json === "function") {
    value = await response.json().catch(() => ({}));
  }
  if (!response.ok) {
    const error = new Error("GitHub API " + response.status + ": " + (value.message || "request failed"));
    error.status = response.status;
    throw error;
  }
  return value;
}

async function githubPages(token, path) {
  const output = [];
  for (let page = 1; page <= 100; page += 1) {
    const separator = path.includes("?") ? "&" : "?";
    const values = await github(token, path + separator + "per_page=100&page=" + page);
    if (!Array.isArray(values)) throw new Error("GitHub paginated response must be an array");
    output.push(...values);
    if (values.length < 100) return output;
  }
  throw new Error("GitHub conversation exceeds the supported pagination limit");
}

async function authorizeCollaborator(token) {
  const user = await github(token, "/user");
  const permission = await github(
    token,
    "/repos/" + REPO + "/collaborators/" + encodeURIComponent(user.login) + "/permission"
  );
  if (!["admin", "maintain", "write", "triage", "read"].includes(permission.permission)) {
    const error = new Error("GitHub account is not an approved myclick-help collaborator");
    error.status = 403;
    throw error;
  }
  return { login: user.login, name: user.name || user.login, avatarUrl: user.avatar_url };
}

async function ensureLabels(token) {
  const definitions = [
    [LABELS.review, "2f6f6a", "Help Review Mode conversation"],
    [LABELS.fix, "b45a2a", "Reviewer requested a content change"],
    [LABELS.discuss, "4f6d9a", "Reviewer requested discussion"],
    [LABELS.replace, "6b7280", "Immediate in-place text replacement (audit only)"],
    [LABELS.ready, "3c7a57", "Agent change or reply is ready for reviewer"],
    [LABELS.awaitingCarl, "b42318", "The next reply or review action belongs to Carl"],
    [LABELS.awaitingAgent, "4f6d9a", "The next reply or change belongs to the agent"],
    [LABELS.system, "6b7280", "Help Review Mode internal state"],
  ];
  for (const [name, color, description] of definitions) {
    try {
      await github(token, "/repos/" + REPO + "/labels", {
        method: "POST",
        body: { name, color, description },
      });
    } catch (error) {
      if (error.status !== 422) throw error;
    }
  }
}

function typeLabelFor(type) {
  if (type === "discuss-this") return LABELS.discuss;
  if (type === "replace-this") return LABELS.replace;
  return LABELS.fix;
}

async function createThread(token, annotation, requester) {
  invalidateReviewCaches();
  const value = validateAnnotation(annotation);
  await ensureLabels(token);
  const labels = [LABELS.review, typeLabelFor(value.type)];
  if (value.type !== "replace-this") labels.push(LABELS.awaitingAgent);
  const issue = await github(token, "/repos/" + REPO + "/issues", {
    method: "POST",
    body: {
      title: titleFor(value),
      body: issueBody(value),
      labels,
    },
  });
  if (value.type === "replace-this") {
    await github(token, "/repos/" + REPO + "/issues/" + issue.number, {
      method: "PATCH",
      body: { state: "closed", state_reason: "completed" },
    });
    issue.state = "closed";
  } else if (value.type === "discuss-this" && value.atomId) {
    try {
      await requestDiscussReply(token, issue.number, requester || { login: "reviewer" });
    } catch (_) {
      // Thread creation still succeeded; discuss queue is best-effort.
    }
  }
  // Fix this / Discuss this / Replace this enter In review (Your turn).
  if (value.atomId) {
    try {
      await ensureInReview(token, value.atomId, requester || { login: "reviewer" }, "your-turn");
    } catch (_) {
      // Lifecycle write is best-effort; the issue itself is durable.
    }
  }
  return issue;
}

async function replaceText(token, input, requester) {
  // Production/OAuth path: durable audit issue only. Local Review applies the
  // markdown edit + pack rebuild in scripts/local_review_server.py.
  const annotation = validateAnnotation({
    ...input,
    type: "replace-this",
  });
  if (!annotation.atomId) throw new Error("Replace this requires an atomId");
  const issue = await createThread(token, annotation, requester);
  return {
    number: issue.number,
    url: issue.html_url,
    thread: threadForCreatedIssue(issue),
    appliedLocally: false,
  };
}

async function createComparisonThread(token, input) {
  invalidateReviewCaches();
  const number = Number(input && input.parentIssueNumber);
  const issue = await requireReviewThread(token, number);
  if (issue.state !== "open" || !threadOwnership(issue).awaitingCarl) {
    const error = new Error("parent review issue is not awaiting reviewer action");
    error.status = 409;
    throw error;
  }
  const annotation = parseIssueBody(issue.body);
  const comparison = await comparisonMetadataForIssue(
    token,
    number,
    annotation.atomId
  );
  return createThread(token, comparisonChildAnnotation(input, comparison));
}

function threadOwnership(issue) {
  if (!issue || issue.state === "closed") {
    return { awaitingCarl: false, awaitingAgent: false };
  }
  const labels = new Set((issue.labels || []).map((label) =>
    typeof label === "string" ? label : label.name
  ));
  const awaitingCarl = labels.has(LABELS.awaitingCarl) || labels.has(LABELS.ready);
  return {
    awaitingCarl,
    awaitingAgent: !awaitingCarl && labels.has(LABELS.awaitingAgent),
  };
}

function stateLabel(issue) {
  if (issue.state === "closed") return "Resolved";
  const ownership = threadOwnership(issue);
  if (ownership.awaitingCarl) return "Ready for your review";
  if (ownership.awaitingAgent) return "Awaiting agent";
  return "Open conversation";
}

function authorFor(user, association) {
  const login = cleanString(user && user.login, 128, false);
  return {
    login,
    displayName: cleanString(user && user.name, 256, false) || login,
    avatarUrl: cleanString(user && user.avatar_url, 2048, false),
    association: cleanString(association, 64, false).toLowerCase(),
  };
}

function threadForCreatedIssue(issue) {
  const annotation = parseIssueBody(issue && issue.body);
  if (!annotation) throw new Error("created review issue is missing annotation metadata");
  annotation.comment = parseReviewerNote(issue.body);
  const ownership = threadOwnership(issue);
  return {
    number: issue.number,
    state: issue.state,
    stateLabel: stateLabel(issue),
    url: issue.html_url,
    author: authorFor(issue.user, issue.author_association),
    createdAt: issue.created_at,
    updatedAt: issue.updated_at,
    awaitingCarl: ownership.awaitingCarl,
    awaitingAgent: ownership.awaitingAgent,
    annotation,
    comments: [],
    commentsLoaded: true,
  };
}

const REVIEW_ISSUES_TTL_MS = 30000;
const reviewIssuesCache = new Map();

function invalidateReviewCaches() {
  reviewIssuesCache.clear();
}

function timingLog(label, startedAt, extra) {
  const ms = Math.round((Date.now() - startedAt));
  const suffix = extra ? " " + extra : "";
  // stderr only — stdout is reserved for review_workflow_cli JSON.
  console.error("[help-review-timing] " + label + " " + ms + "ms" + suffix);
}

async function listReviewIssues(token) {
  const key = String(token || "").slice(0, 16) || "anon";
  const hit = reviewIssuesCache.get(key);
  if (hit && Date.now() - hit.at < REVIEW_ISSUES_TTL_MS) {
    return hit.issues;
  }
  const started = Date.now();
  const issues = await githubPages(
    token,
    "/repos/" + REPO + "/issues?state=all&labels=" + encodeURIComponent(LABELS.review)
  );
  timingLog("listReviewIssues", started, "count=" + issues.length);
  reviewIssuesCache.set(key, { at: Date.now(), issues });
  return issues;
}

function threadSummaryFromIssue(issue) {
  const annotation = parseIssueBody(issue.body);
  if (!annotation) return null;
  annotation.comment = parseReviewerNote(issue.body);
  const ownership = threadOwnership(issue);
  return {
    number: issue.number,
    state: issue.state,
    stateLabel: stateLabel(issue),
    url: issue.html_url,
    author: authorFor(issue.user, issue.author_association),
    createdAt: issue.created_at,
    updatedAt: issue.updated_at,
    awaitingCarl: ownership.awaitingCarl,
    awaitingAgent: ownership.awaitingAgent,
    comparison: null,
    annotation,
    comments: [],
    commentsLoaded: false,
  };
}

function mapVisibleComments(comments, issueNumber) {
  const comparison = (comments || [])
    .map((comment) => parseComparisonMetadata(comment.body))
    .filter((value) => value && value.issueNumber === issueNumber)
    .pop() || null;
  return {
    comparison,
    comments: visibleReviewComments(comments)
      .map((comment) => ({
        id: comment.id,
        author: authorFor(comment.user, comment.author_association),
        body: cleanString(comment.body, 16000, false),
        createdAt: comment.created_at,
        updatedAt: comment.updated_at,
        url: comment.html_url,
      }))
      .sort((left, right) => String(left.createdAt).localeCompare(String(right.createdAt))),
  };
}

async function hydrateThreadComments(token, thread) {
  if (!thread || thread.commentsLoaded) return thread;
  const started = Date.now();
  const comments = await githubPages(
    token,
    "/repos/" + REPO + "/issues/" + thread.number + "/comments"
  );
  const mapped = mapVisibleComments(comments, thread.number);
  thread.comparison = mapped.comparison;
  thread.comments = mapped.comments;
  thread.commentsLoaded = true;
  timingLog("hydrateThreadComments", started, "issue=" + thread.number);
  return thread;
}

async function listThreadSummaries(token, compositionId) {
  if (!ID.test(compositionId)) throw new Error("invalid composition id");
  const started = Date.now();
  const issues = await listReviewIssues(token);
  const threads = issues
    .map((issue) => {
      const annotation = parseIssueBody(issue.body);
      if (!annotation || annotation.compositionId !== compositionId) return null;
      return threadSummaryFromIssue(issue);
    })
    .filter(Boolean);
  timingLog(
    "listThreadSummaries",
    started,
    "composition=" + compositionId + " count=" + threads.length
  );
  return threads;
}

async function listThreads(token, compositionId, options) {
  const summariesOnly = Boolean(options && options.summariesOnly);
  const threads = await listThreadSummaries(token, compositionId);
  if (summariesOnly) return threads;
  const started = Date.now();
  const hydrated = await Promise.all(
    threads.map((thread) => hydrateThreadComments(token, thread))
  );
  timingLog(
    "listThreads.hydrate",
    started,
    "composition=" + compositionId + " count=" + hydrated.length
  );
  return hydrated;
}

async function getThread(token, number) {
  const issue = await requireReviewThread(token, Number(number));
  const thread = threadSummaryFromIssue(issue);
  return hydrateThreadComments(token, thread);
}

async function comparisonForIssue(token, number) {
  const issue = await requireReviewThread(token, number);
  const annotation = parseIssueBody(issue.body);
  const comparison = await comparisonMetadataForIssue(token, number, annotation.atomId);
  const threads = await listThreads(token, annotation.compositionId);
  return {
    comparison,
    thread: threads.find((thread) => thread.number === number) || null,
    threads: threads.filter((thread) =>
      thread.number === number ||
      reviewContextMatches(thread.annotation.reviewContext, comparison)
    ),
  };
}

function reviewContextMatches(context, comparison) {
  if (!context || typeof context !== "object" || Array.isArray(context)) return false;
  return (
    context.kind === "comparison-after" &&
    context.parentIssueNumber === comparison.issueNumber &&
    context.batchId === comparison.batchId &&
    JSON.stringify(context.pullRequest) === JSON.stringify(comparison.pullRequest) &&
    JSON.stringify(context.preview) === JSON.stringify(comparison.preview) &&
    JSON.stringify(context.commits) === JSON.stringify(comparison.commits)
  );
}

async function comparisonMetadataForIssue(token, number, atomId) {
  const comments = await githubPages(
    token,
    "/repos/" + REPO + "/issues/" + number + "/comments"
  );
  const comparison = comments
    .map((comment) => parseComparisonMetadata(comment.body))
    .filter((value) =>
      value &&
      value.issueNumber === number &&
      value.atomId === atomId
    )
    .pop();
  if (!comparison) {
    const error = new Error(
      "This Ready-for-review thread has no durable comparison snapshot. Re-run help-handle-comments."
    );
    error.status = 409;
    throw error;
  }
  return comparison;
}

async function requireReviewThread(token, number) {
  if (!Number.isInteger(number) || number < 1) throw new Error("invalid issue number");
  const issue = await github(token, "/repos/" + REPO + "/issues/" + number);
  const labels = new Set((issue.labels || []).map((label) => label.name));
  const annotation = parseIssueBody(issue.body);
  const validSchema =
    annotation &&
    annotation.schemaVersion === 1 &&
    ID.test(String(annotation.compositionId || "")) &&
    BLOCK_ID.test(String(annotation.blockId || "")) &&
    HASH.test(String(annotation.contentHash || "")) &&
    ANNOTATION_TYPES.includes(annotation.type);
  const validType =
    annotation &&
    ((annotation.type === "fix-this" && labels.has(LABELS.fix)) ||
      (annotation.type === "discuss-this" && labels.has(LABELS.discuss)) ||
      (annotation.type === "replace-this" && labels.has(LABELS.replace)));
  if (
    !validSchema ||
    !labels.has(LABELS.review) ||
    labels.has(LABELS.system) ||
    !validType
  ) {
    const error = new Error("issue is not a Help review conversation");
    error.status = 403;
    throw error;
  }
  return issue;
}

async function replyToThread(token, number, body) {
  invalidateReviewCaches();
  const issue = await requireReviewThread(token, number);
  const content = cleanString(body, 8000, true);
  await ensureLabels(token);
  const comment = await github(token, "/repos/" + REPO + "/issues/" + number + "/comments", {
    method: "POST",
    body: { body: content },
  });
  const labels = (issue.labels || [])
    .map((label) => typeof label === "string" ? label : label.name)
    .filter((name) =>
      name !== LABELS.ready &&
      name !== LABELS.awaitingCarl &&
      name !== LABELS.awaitingAgent
    );
  labels.push(LABELS.awaitingAgent);
  await github(token, "/repos/" + REPO + "/issues/" + number, {
    method: "PATCH",
    body: { labels },
  });
  return comment;
}

async function closeThread(token, number) {
  invalidateReviewCaches();
  await requireReviewThread(token, number);
  return github(token, "/repos/" + REPO + "/issues/" + number, {
    method: "PATCH",
    body: { state: "closed", state_reason: "completed" },
  });
}

async function findBaselineIssue(token) {
  const issues = await github(
    token,
    "/repos/" + REPO + "/issues?state=all&labels=" + encodeURIComponent(LABELS.system) + "&per_page=20"
  );
  return issues.find((issue) => issue.title === "[Help review] Reviewer baselines") || null;
}

function parseBaselines(issue) {
  if (!issue) return { schemaVersion: 2, atoms: {} };
  try {
    const value = JSON.parse(issue.body || "");
    if (!value || typeof value !== "object" || !value.atoms) {
      return { schemaVersion: 2, atoms: {} };
    }
    return {
      schemaVersion: 2,
      atoms: value.atoms,
    };
  } catch (_) {
    return { schemaVersion: 2, atoms: {} };
  }
}

async function writeBaselines(token, data, existingIssue) {
  await ensureLabels(token);
  const body = JSON.stringify(data, null, 2);
  if (existingIssue) {
    await github(token, "/repos/" + REPO + "/issues/" + existingIssue.number, {
      method: "PATCH",
      body: { body },
    });
    return existingIssue;
  }
  return github(token, "/repos/" + REPO + "/issues", {
    method: "POST",
    body: {
      title: "[Help review] Reviewer baselines",
      body,
      labels: [LABELS.system],
    },
  });
}

function lifecyclePatch(existing, patch, reviewer) {
  const next = Object.assign({}, existing || {});
  Object.keys(patch || {}).forEach((key) => {
    if (patch[key] !== undefined) next[key] = patch[key];
  });
  next.updatedAt = new Date().toISOString();
  if (reviewer && reviewer.login) next.reviewer = reviewer.login;
  if (next.status === "in-review") {
    next.turn = next.turn === "waiting-for-agent" ? "waiting-for-agent" : "your-turn";
  } else {
    next.turn = null;
  }
  return next;
}

async function upsertAtomLifecycle(token, atomId, patch, reviewer) {
  invalidateReviewCaches();
  if (!ID.test(atomId)) throw new Error("invalid atomId");
  const issue = await findBaselineIssue(token);
  const data = parseBaselines(issue);
  data.schemaVersion = 2;
  data.atoms[atomId] = lifecyclePatch(data.atoms[atomId], Object.assign({ atomId }, patch), reviewer);
  await writeBaselines(token, data, issue);
  return data.atoms[atomId];
}

async function ensureInReview(token, atomId, reviewer, turn) {
  if (!atomId || !ID.test(atomId)) return null;
  const issue = await findBaselineIssue(token);
  const data = parseBaselines(issue);
  const existing = data.atoms[atomId] || {};
  if (existing.status === "in-review") {
    // Stay in review; do not leave. Only promote turn to your-turn if unset.
    if (!existing.turn) {
      return upsertAtomLifecycle(token, atomId, {
        status: "in-review",
        turn: turn || "your-turn",
      }, reviewer);
    }
    return existing;
  }
  return upsertAtomLifecycle(token, atomId, {
    status: "in-review",
    turn: turn || "your-turn",
  }, reviewer);
}

async function startReview(token, input, reviewer) {
  const atomId = cleanString(input && input.atomId, 128, true);
  if (!ID.test(atomId)) throw new Error("invalid atomId");
  return upsertAtomLifecycle(token, atomId, {
    status: "in-review",
    turn: "your-turn",
    packVersion: input.packVersion ? cleanString(input.packVersion, 32, false) : undefined,
    contentHash: input.contentHash && HASH.test(input.contentHash) ? input.contentHash : undefined,
  }, reviewer);
}

async function approveAtom(token, input, reviewer) {
  invalidateReviewCaches();
  const baseline = validateBaseline(input);
  const compositionId = "atom:" + baseline.atomId;
  const threads = await listThreadSummaries(token, compositionId);
  const blocking = threads.filter((thread) => {
    if (thread.state === "closed") return false;
    const type = thread.annotation && thread.annotation.type;
    if (type === "discuss-this" || type === "replace-this") return false;
    return type === "fix-this" || !type;
  });
  if (blocking.length) {
    const error = new Error(
      "Resolve or delete open Fix this / Ready threads before Approve. Discuss may remain."
    );
    error.status = 409;
    throw error;
  }
  const issue = await findBaselineIssue(token);
  const data = parseBaselines(issue);
  data.schemaVersion = 2;
  data.atoms[baseline.atomId] = Object.assign({}, baseline, {
    status: "approved",
    turn: null,
    approvedAt: new Date().toISOString(),
    reviewer: reviewer.login,
    updatedAt: new Date().toISOString(),
  });
  await writeBaselines(token, data, issue);
  return data.atoms[baseline.atomId];
}

async function getBaseline(token, atomId) {
  if (!ID.test(atomId)) return null;
  return parseBaselines(await findBaselineIssue(token)).atoms[atomId] || null;
}

async function dashboard(token, allowedHubIds) {
  const started = Date.now();
  const [issues, baselineIssue] = await Promise.all([
    github(
      token,
      "/repos/" + REPO + "/issues?state=open&labels=" + encodeURIComponent(LABELS.review) + "&per_page=100"
    ),
    findBaselineIssue(token),
  ]);
  // Marks / badges only need issue body + labels. Fetch comments only when a
  // Ready thread lacks atomSnapshot (preview-only After lives in comparison).
  const threads = [];
  for (const issue of issues) {
    const annotation = parseIssueBody(issue.body);
    if (!annotation || !annotation.atomId) continue;
    const ownership = threadOwnership(issue);
    let targetAtom = null;
    if (ownership.awaitingCarl || ownership.awaitingAgent) {
      let snapshot = annotation.atomSnapshot || null;
      // Ready threads may store After only in comparison comments. Awaiting-agent
      // threads reuse the issue-body snapshot when present (no extra comment fetch).
      if (!snapshot && ownership.awaitingCarl) {
        try {
          const comments = await githubPages(
            token,
            "/repos/" + REPO + "/issues/" + issue.number + "/comments"
          );
          const comparison = comments
            .map((comment) => parseComparisonMetadata(comment.body))
            .filter((value) =>
              value &&
              value.issueNumber === issue.number &&
              value.atomId === annotation.atomId
            )
            .pop();
          snapshot = comparison ? comparison.after.atom : null;
        } catch (_) {
          snapshot = null;
        }
      }
      try {
        targetAtom = reviewTargetMetadata(
          snapshot,
          annotation.atomId,
          allowedHubIds
        );
      } catch (_) {
        targetAtom = null;
      }
    }
    threads.push({
      atomId: annotation.atomId,
      blockId: annotation.blockId,
      number: issue.number,
      state: issue.state,
      ready: ownership.awaitingCarl,
      awaitingCarl: ownership.awaitingCarl,
      awaitingAgent: ownership.awaitingAgent,
      targetAtom,
      annotation: {
        atomId: annotation.atomId,
        blockId: annotation.blockId,
        type: annotation.type,
      },
    });
  }
  timingLog("dashboard", started, "open=" + issues.length);
  return {
    baselines: parseBaselines(baselineIssue).atoms,
    threads,
  };
}

async function markReviewed(token, input, reviewer) {
  // Legacy alias — Approve in the locked lifecycle.
  return approveAtom(token, input, reviewer);
}

async function findWorkflowIssue(token) {
  const issues = await github(
    token,
    "/repos/" + REPO + "/issues?state=all&labels=" + encodeURIComponent(LABELS.system) + "&per_page=20"
  );
  return issues.find((issue) => issue.title === WORKFLOW_ISSUE_TITLE) || null;
}

async function loadWorkflowRequests(token) {
  const issue = await findWorkflowIssue(token);
  return {
    issue,
    store: Workflow.parseWorkflowStore(issue && issue.body),
  };
}

async function saveWorkflowRequests(token, store, existing) {
  await ensureLabels(token);
  const body = JSON.stringify(store, null, 2);
  if (existing) {
    await github(token, "/repos/" + REPO + "/issues/" + existing.number, {
      method: "PATCH",
      body: { body },
    });
    return existing;
  }
  return github(token, "/repos/" + REPO + "/issues", {
    method: "POST",
    body: {
      title: WORKFLOW_ISSUE_TITLE,
      body,
      labels: [LABELS.system],
    },
  });
}

async function dispatchWorkflow(token, request) {
  const payload = {
    request_id: request.id,
    kind: request.kind,
    atom_id: request.atomId,
    issue_numbers: (request.issueNumbers || []).join(","),
    pull_number: request.pullRequest ? String(request.pullRequest.number) : "",
  };
  try {
    await github(token, "/repos/" + REPO + "/dispatches", {
      method: "POST",
      body: {
        event_type: WORKFLOW_EVENT,
        client_payload: payload,
      },
    });
    return { ok: true, eventType: WORKFLOW_EVENT, payload };
  } catch (error) {
    // Durable queue still counts; watching agents read the system issue.
    return {
      ok: false,
      eventType: WORKFLOW_EVENT,
      payload,
      error: error.message || "dispatch failed",
    };
  }
}

async function appendWorkflowRequest(token, request) {
  const loaded = await loadWorkflowRequests(token);
  loaded.store.requests.push(request);
  // Keep the durable queue bounded.
  if (loaded.store.requests.length > 200) {
    loaded.store.requests = loaded.store.requests.slice(-200);
  }
  const dispatch = await dispatchWorkflow(token, request);
  request.dispatch = dispatch;
  request.updatedAt = new Date().toISOString();
  loaded.store.requests[loaded.store.requests.length - 1] = request;
  await saveWorkflowRequests(token, loaded.store, loaded.issue);
  return request;
}

function rewriteIssueBodyType(body, nextType) {
  const annotation = parseIssueBody(body);
  if (!annotation) throw new Error("issue is missing review metadata");
  annotation.type = nextType;
  const note = parseReviewerNote(body);
  annotation.comment = note || annotation.comment || "Promoted from Discuss this.";
  const snapshotMatch = String(body || "").match(
    /\n\n## Original block snapshot\n\n([\s\S]*)$/
  );
  const snapshot = snapshotMatch
    ? snapshotMatch[1].replace(/^> ?/gm, "").trim()
    : annotation.originalSnapshot || "";
  annotation.originalSnapshot = snapshot || annotation.originalSnapshot || note || "whole block";
  return issueBody(annotation);
}

async function promoteDiscussToFix(token, issueNumber) {
  invalidateReviewCaches();
  const issue = await requireReviewThread(token, Number(issueNumber));
  const annotation = parseIssueBody(issue.body);
  if (!annotation || annotation.type !== "discuss-this") {
    const error = new Error("only an open Discuss this thread can be promoted");
    error.status = 409;
    throw error;
  }
  if (issue.state !== "open") {
    const error = new Error("resolved threads cannot be promoted");
    error.status = 409;
    throw error;
  }
  await ensureLabels(token);
  const nextBody = rewriteIssueBodyType(issue.body, "fix-this");
  const labels = (issue.labels || [])
    .map((label) => (typeof label === "string" ? label : label.name))
    .filter((name) =>
      name !== LABELS.discuss &&
      name !== LABELS.fix &&
      name !== LABELS.ready &&
      name !== LABELS.awaitingCarl &&
      name !== LABELS.awaitingAgent
    );
  labels.push(LABELS.review, LABELS.fix, LABELS.awaitingAgent);
  await github(token, "/repos/" + REPO + "/issues/" + issue.number, {
    method: "PATCH",
    body: { body: nextBody, labels },
  });
  await github(token, "/repos/" + REPO + "/issues/" + issue.number + "/comments", {
    method: "POST",
    body: {
      body:
        "Promoted from **Discuss this** to **Fix this**. Use this thread as the brief on the next Build for this topic.",
    },
  });
  return threadForCreatedIssue(await requireReviewThread(token, issue.number));
}

async function atomActions(token, atomId) {
  const cleanAtom = cleanString(atomId, 128, true);
  if (!ID.test(cleanAtom)) throw new Error("invalid atomId");
  const compositionId = "atom:" + cleanAtom;
  const started = Date.now();
  const [threads, loaded] = await Promise.all([
    listThreadSummaries(token, compositionId),
    loadWorkflowRequests(token),
  ]);
  // Build enablement needs only labels. Publish needs comparison.pullRequest —
  // hydrate comments only for closed Fix threads that could form a batch.
  const publishCandidates = threads.filter((thread) =>
    thread.state === "closed" &&
    thread.annotation &&
    thread.annotation.type === "fix-this" &&
    thread.annotation.atomId === cleanAtom
  );
  if (publishCandidates.length) {
    await Promise.all(
      publishCandidates.map((thread) => hydrateThreadComments(token, thread))
    );
  }
  timingLog(
    "atomActions",
    started,
    "atom=" + cleanAtom + " threads=" + threads.length +
      " publishHydrated=" + publishCandidates.length
  );
  return {
    actions: Workflow.atomActionsState(threads, loaded.store.requests, cleanAtom),
    requests: loaded.store.requests.filter((request) => request.atomId === cleanAtom),
  };
}

async function requestBuild(token, atomId, requester) {
  invalidateReviewCaches();
  const cleanAtom = cleanString(atomId, 128, true);
  if (!ID.test(cleanAtom)) throw new Error("invalid atomId");
  const compositionId = "atom:" + cleanAtom;
  const [threads, loaded] = await Promise.all([
    listThreadSummaries(token, compositionId),
    loadWorkflowRequests(token),
  ]);
  const state = Workflow.buildActionState(threads, loaded.store.requests, cleanAtom);
  if (!state.enabled) {
    const error = new Error(state.reason || "Build is not available for this topic");
    error.status = 409;
    throw error;
  }
  const request = Workflow.createWorkflowRequest({
    id: "build-" + crypto.randomBytes(6).toString("hex"),
    kind: "build",
    status: "queued",
    atomId: cleanAtom,
    issueNumbers: state.issueNumbers,
    requestedBy: requester && requester.login,
    message: "Queued for agent",
  });
  const saved = await appendWorkflowRequest(token, request);
  try {
    await upsertAtomLifecycle(token, cleanAtom, {
      status: "in-review",
      turn: "waiting-for-agent",
    }, requester);
  } catch (_) {
    // Build queue is durable even if lifecycle write fails.
  }
  for (const number of saved.issueNumbers) {
    await github(token, "/repos/" + REPO + "/issues/" + number + "/comments", {
      method: "POST",
      body: {
        body:
          "Build queued from Review Mode for atom `" +
          cleanAtom +
          "` (request `" +
          saved.id +
          "`). A watching agent will run atom-scoped help-handle-comments. Status: Queued for agent. " +
          Workflow.BUILD_TIMING,
      },
    }).catch(() => null);
  }
  const refreshed = await atomActions(token, cleanAtom);
  return {
    request: saved,
    actions: refreshed.actions,
  };
}

async function cancelBuild(token, atomId, requester) {
  invalidateReviewCaches();
  const cleanAtom = cleanString(atomId, 128, true);
  if (!ID.test(cleanAtom)) throw new Error("invalid atomId");
  const loaded = await loadWorkflowRequests(token);
  const result = Workflow.cancelActiveBuildRequests(
    loaded.store.requests,
    cleanAtom,
    {
      message: "Build cancelled — your turn",
      updatedAt: new Date().toISOString(),
    }
  );
  if (result.cancelled.length) {
    loaded.store.requests = result.requests;
    await saveWorkflowRequests(token, loaded.store, loaded.issue);
    const commented = new Set();
    for (const request of result.cancelled) {
      for (const number of request.issueNumbers || []) {
        if (commented.has(number)) continue;
        commented.add(number);
        await github(token, "/repos/" + REPO + "/issues/" + number + "/comments", {
          method: "POST",
          body: {
            body:
              "Build cancelled from Review Mode for atom `" +
              cleanAtom +
              "` (request `" +
              request.id +
              "`). Status: Cancelled. Turn returns to the reviewer; open Fix this threads stay.",
          },
        }).catch(() => null);
      }
    }
  }
  let lifecycle = null;
  try {
    lifecycle = await upsertAtomLifecycle(token, cleanAtom, {
      status: "in-review",
      turn: "your-turn",
    }, requester);
  } catch (_) {
    // Cancelled queue still stands if lifecycle write fails.
  }
  const refreshed = await atomActions(token, cleanAtom);
  return {
    cancelled: result.cancelled,
    lifecycle: lifecycle || {
      status: "in-review",
      turn: "your-turn",
      atomId: cleanAtom,
    },
    actions: refreshed.actions,
  };
}

async function requestPublish(token, atomId, requester) {
  invalidateReviewCaches();
  const cleanAtom = cleanString(atomId, 128, true);
  if (!ID.test(cleanAtom)) throw new Error("invalid atomId");
  const compositionId = "atom:" + cleanAtom;
  const [threads, loaded] = await Promise.all([
    listThreadSummaries(token, compositionId),
    loadWorkflowRequests(token),
  ]);
  const publishCandidates = threads.filter((thread) =>
    thread.state === "closed" &&
    thread.annotation &&
    thread.annotation.type === "fix-this" &&
    thread.annotation.atomId === cleanAtom
  );
  if (publishCandidates.length) {
    await Promise.all(
      publishCandidates.map((thread) => hydrateThreadComments(token, thread))
    );
  }
  const state = Workflow.publishActionState(threads, loaded.store.requests, cleanAtom);
  if (!state.enabled || !state.pullRequest) {
    const error = new Error(state.reason || "Publish is not available for this topic");
    error.status = 409;
    throw error;
  }
  const request = Workflow.createWorkflowRequest({
    id: "publish-" + crypto.randomBytes(6).toString("hex"),
    kind: "publish",
    status: "queued",
    atomId: cleanAtom,
    issueNumbers: state.issueNumbers,
    pullRequest: state.pullRequest,
    requestedBy: requester && requester.login,
    message: "Queued for agent publish",
  });
  const saved = await appendWorkflowRequest(token, request);
  const refreshed = await atomActions(token, cleanAtom);
  return {
    request: saved,
    actions: refreshed.actions,
  };
}

async function requestDiscussReply(token, issueNumber, requester) {
  const issue = await requireReviewThread(token, Number(issueNumber));
  const annotation = parseIssueBody(issue.body);
  if (!annotation || annotation.type !== "discuss-this" || issue.state !== "open") {
    const error = new Error("only open Discuss this threads can queue a reply");
    error.status = 409;
    throw error;
  }
  const atomId = annotation.atomId;
  if (!atomId || !ID.test(atomId)) throw new Error("discuss thread is missing atomId");
  const loaded = await loadWorkflowRequests(token);
  if (Workflow.activeDiscussRequest(loaded.store.requests, issue.number)) {
    const error = new Error("A discuss reply for this thread is already queued.");
    error.status = 409;
    throw error;
  }
  const request = Workflow.createWorkflowRequest({
    id: "discuss-" + crypto.randomBytes(6).toString("hex"),
    kind: "discuss",
    status: "queued",
    atomId,
    issueNumbers: [issue.number],
    requestedBy: requester && requester.login,
    message: "Queued for agent discuss reply",
  });
  const saved = await appendWorkflowRequest(token, request);
  await github(token, "/repos/" + REPO + "/issues/" + issue.number + "/comments", {
    method: "POST",
    body: {
      body:
        "Discuss reply queued from Review Mode (request `" +
        saved.id +
        "`). " +
        Workflow.DISCUSS_TIMING,
    },
  }).catch(() => null);
  return { request: saved };
}

function sessionKey(secret) {
  if (!secret || secret.length < 32) throw new Error("HELP_REVIEW_SESSION_SECRET must be at least 32 characters");
  return crypto.createHash("sha256").update(secret).digest();
}

function sealSession(value, secret) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", sessionKey(secret), iv);
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(value), "utf8"), cipher.final()]);
  return [iv, cipher.getAuthTag(), encrypted].map((part) => part.toString("base64url")).join(".");
}

function openSession(value, secret) {
  const parts = String(value || "").split(".");
  if (parts.length !== 3) throw new Error("invalid session");
  const [iv, tag, encrypted] = parts.map((part) => Buffer.from(part, "base64url"));
  const decipher = crypto.createDecipheriv("aes-256-gcm", sessionKey(secret), iv);
  decipher.setAuthTag(tag);
  return JSON.parse(Buffer.concat([decipher.update(encrypted), decipher.final()]).toString("utf8"));
}

module.exports = {
  REPO,
  LABELS,
  WORKFLOW_ISSUE_TITLE,
  WORKFLOW_EVENT,
  ALLOWED_HUB_IDS,
  ALLOWED_ARTICLE_IDS,
  validateAnnotation,
  comparisonChildAnnotation,
  validateBaseline,
  validateAtomSnapshot,
  validateDiagramSnapshot,
  diagramSnapshotsFor,
  visibleReviewComments,
  reviewTargetMetadata,
  previewUrlAllowed,
  validateComparisonMetadata,
  comparisonMetadataComment,
  parseComparisonMetadata,
  selectBeforeSnapshot,
  issueBody,
  parseIssueBody,
  parseReviewerNote,
  titleFor,
  threadOwnership,
  threadForCreatedIssue,
  github,
  githubPages,
  authorizeCollaborator,
  createThread,
  createComparisonThread,
  replaceText,
  listThreadSummaries,
  listThreads,
  getThread,
  hydrateThreadComments,
  invalidateReviewCaches,
  comparisonForIssue,
  reviewContextMatches,
  requireReviewThread,
  replyToThread,
  closeThread,
  getBaseline,
  dashboard,
  markReviewed,
  startReview,
  approveAtom,
  ensureInReview,
  upsertAtomLifecycle,
  loadWorkflowRequests,
  saveWorkflowRequests,
  promoteDiscussToFix,
  atomActions,
  requestBuild,
  cancelBuild,
  requestPublish,
  requestDiscussReply,
  sealSession,
  openSession,
};
