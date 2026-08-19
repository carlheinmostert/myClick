// Server-side store for the Help review tool: the collaborator authorisation flow,
// AES-256-GCM session sealing, and the GitHub issue shapes the tool reads and writes.
// Required by ./help-review.js, which is the only entry point.
//
// THE LEADING UNDERSCORE IS LOAD-BEARING. Do not rename this file, and do not move it
// back out of api/.
//
// It used to live at web/.help-review-server/review_store.js. web/ is the Vercel deploy
// root -- scripts/deploy-console.sh runs `cd web && vercel --prod` -- so every file under
// it is uploaded, and everything outside api/ is served as a static asset. This file was
// therefore public: https://myclick.camera/.help-review-server/review_store.js answered
// 200 with 32216 bytes of this source. No secret leaked (the session secret is read from
// env at call time, never embedded), but publishing an authorisation path is free
// reconnaissance against a product whose posture is that the company holding the servers
// learns as little as possible.
//
// The fix the two help-contract leaks used -- move it out of web/ -- is not available
// here, because help-review.js requires this module at runtime and a deploy run from web/
// uploads only what is under web/. Outside that root the module would simply not exist in
// the deployment, and the function would fail with MODULE_NOT_FOUND. A .vercelignore rule
// breaks it the same way, for the same reason.
//
// So it moved INTO api/, which is the one directory under the deploy root that Vercel does
// not serve as static assets -- verified against production rather than assumed:
// /api/help-review.js returns 404 while /help/review-core.js returns 200. The underscore
// then stops Vercel turning it into a function of its own; per Vercel's "Adding utility
// files to the /api directory", files beginning with `_` are not turned into functions.
// Both properties are needed: api/ makes it unreadable, the underscore makes it not an
// endpoint. tests/console/server-code-not-web-served.test.mjs holds both.

"use strict";

const crypto = require("node:crypto");

const REPO = "carlheinmostert/myclick-help";
const LABELS = {
  review: "help-review",
  fix: "help-review:fix-this",
  discuss: "help-review:discuss-this",
  ready: "help-review:ready",
  awaitingCarl: "help-review:awaiting-carl",
  awaitingAgent: "help-review:awaiting-agent",
  system: "help-review:system",
};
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
  if (!["fix-this", "discuss-this"].includes(type)) throw new Error("invalid annotation type");
  const contentHash = cleanString(input.contentHash, 64, true);
  if (!HASH.test(contentHash)) throw new Error("invalid contentHash");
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
    comment: cleanString(input.comment, 8000, true),
    pageUrl: cleanString(input.pageUrl, 2048, false),
  };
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
  if (!target && after.diagramSnapshot &&
      after.diagramSnapshot.reviewBlockId === blockId) {
    const expectedMedia = "diagram:" + after.diagramSnapshot.id;
    if (mediaIdentity && mediaIdentity !== expectedMedia) {
      throw new Error("media identity does not match durable After snapshot");
    }
    mediaIdentity = expectedMedia;
    target = {
      id: blockId,
      contentHash: after.diagramSnapshot.contentHash,
      snapshot: after.diagramSnapshot.alt || after.diagramSnapshot.id,
    };
  }
  if (!target) throw new Error("block is not present in the durable After snapshot");
  if (mediaIdentity) {
    const expectedDiagram = after.diagramSnapshot &&
      "diagram:" + after.diagramSnapshot.id;
    if (mediaIdentity.startsWith("diagram:")) {
      if (
        mediaIdentity !== expectedDiagram ||
        blockId !== after.diagramSnapshot.reviewBlockId
      ) throw new Error("media identity is not present in the durable After snapshot");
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
  if (input.diagramSnapshot) {
    const diagram = input.diagramSnapshot;
    atom.diagramSnapshot = {
      id: cleanString(diagram.id, 128, true),
      alt: cleanString(diagram.alt, 4000, false),
      svg: cleanString(diagram.svg, 120000, true),
      reviewBlockId: cleanString(diagram.reviewBlockId, 64, true),
      contentHash: cleanString(diagram.contentHash, 64, true),
      hotspots: Array.isArray(diagram.hotspots) ? diagram.hotspots.slice(0, 100) : [],
    };
    if (
      !ID.test(atom.diagramSnapshot.id) ||
      !BLOCK_ID.test(atom.diagramSnapshot.reviewBlockId) ||
      !HASH.test(atom.diagramSnapshot.contentHash)
    ) {
      throw new Error("invalid diagram snapshot");
    }
  }
  return atom;
}

function reviewTargetMetadata(input, expectedId, allowedHubIds) {
  const allowed = allowedHubIds instanceof Set ? allowedHubIds : ALLOWED_HUB_IDS;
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
  return {
    id: atom.id,
    title: atom.title,
    hubs,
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
  const value = await response.json().catch(() => ({}));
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

async function createThread(token, annotation) {
  const value = validateAnnotation(annotation);
  await ensureLabels(token);
  return github(token, "/repos/" + REPO + "/issues", {
    method: "POST",
    body: {
      title: titleFor(value),
      body: issueBody(value),
      labels: [
        LABELS.review,
        value.type === "fix-this" ? LABELS.fix : LABELS.discuss,
        LABELS.awaitingAgent,
      ],
    },
  });
}

async function createComparisonThread(token, input) {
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
  };
}

async function listThreads(token, compositionId) {
  if (!ID.test(compositionId)) throw new Error("invalid composition id");
  const issues = await githubPages(
    token,
    "/repos/" + REPO + "/issues?state=all&labels=" + encodeURIComponent(LABELS.review)
  );
  const selected = issues.filter((issue) => {
    const annotation = parseIssueBody(issue.body);
    return annotation && annotation.compositionId === compositionId;
  });
  return Promise.all(
    selected.map(async (issue) => {
      const annotation = parseIssueBody(issue.body);
      const comments = await githubPages(
        token,
        "/repos/" + REPO + "/issues/" + issue.number + "/comments"
      );
      annotation.comment = parseReviewerNote(issue.body);
      const ownership = threadOwnership(issue);
      const comparison = comments
        .map((comment) => parseComparisonMetadata(comment.body))
        .filter((value) => value && value.issueNumber === issue.number)
        .pop() || null;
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
        comparison,
        annotation,
        comments: comments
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
    })
  );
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
    ["fix-this", "discuss-this"].includes(annotation.type);
  const validType =
    annotation &&
    ((annotation.type === "fix-this" && labels.has(LABELS.fix)) ||
      (annotation.type === "discuss-this" && labels.has(LABELS.discuss)));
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
  if (!issue) return { schemaVersion: 1, atoms: {} };
  try {
    const value = JSON.parse(issue.body || "");
    return value.schemaVersion === 1 && value.atoms ? value : { schemaVersion: 1, atoms: {} };
  } catch (_) {
    return { schemaVersion: 1, atoms: {} };
  }
}

async function getBaseline(token, atomId) {
  if (!ID.test(atomId)) return null;
  return parseBaselines(await findBaselineIssue(token)).atoms[atomId] || null;
}

async function dashboard(token, allowedHubIds) {
  const [issues, baselineIssue] = await Promise.all([
    github(
      token,
      "/repos/" + REPO + "/issues?state=open&labels=" + encodeURIComponent(LABELS.review) + "&per_page=100"
    ),
    findBaselineIssue(token),
  ]);
  const threads = await Promise.all(issues.map(async (issue) => {
    const annotation = parseIssueBody(issue.body);
    if (!annotation || !annotation.atomId) return null;
    const ownership = threadOwnership(issue);
    let targetAtom = null;
    if (ownership.awaitingCarl) {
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
      try {
        targetAtom = reviewTargetMetadata(
          comparison ? comparison.after.atom : annotation.atomSnapshot,
          annotation.atomId,
          allowedHubIds
        );
      } catch (_) {
        targetAtom = null;
      }
    }
    return {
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
    };
  }));
  return {
    baselines: parseBaselines(baselineIssue).atoms,
    threads: threads.filter(Boolean),
  };
}

async function markReviewed(token, input, reviewer) {
  const baseline = validateBaseline(input);
  await ensureLabels(token);
  const issue = await findBaselineIssue(token);
  const data = parseBaselines(issue);
  data.atoms[baseline.atomId] = Object.assign({}, baseline, { reviewer: reviewer.login });
  if (issue) {
    await github(token, "/repos/" + REPO + "/issues/" + issue.number, {
      method: "PATCH",
      body: { body: JSON.stringify(data, null, 2) },
    });
  } else {
    await github(token, "/repos/" + REPO + "/issues", {
      method: "POST",
      body: {
        title: "[Help review] Reviewer baselines",
        body: JSON.stringify(data, null, 2),
        labels: [LABELS.system],
      },
    });
  }
  return data.atoms[baseline.atomId];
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
  validateAnnotation,
  comparisonChildAnnotation,
  validateBaseline,
  validateAtomSnapshot,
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
  listThreads,
  comparisonForIssue,
  reviewContextMatches,
  requireReviewThread,
  replyToThread,
  closeThread,
  getBaseline,
  dashboard,
  markReviewed,
  sealSession,
  openSession,
};
