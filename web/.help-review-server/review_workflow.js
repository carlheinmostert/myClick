"use strict";

/**
 * Pure Review Mode Build / Publish / Fix-it enablement and request shapes.
 * No GitHub I/O — safe for unit tests and shared by API + client helpers.
 */

const ACTIVE_BUILD = new Set(["queued", "building"]);
const ACTIVE_PUBLISH = new Set(["queued", "publishing"]);
const ACTIVE_DISCUSS = new Set(["queued", "building"]);

const BUILD_TIMING =
  "Usually ~10–15 minutes — refresh when Ready appears. Not a five-minute guarantee.";
const PUBLISH_TIMING = "Usually ~3–8 minutes after Publish starts.";
const DISCUSS_TIMING =
  "Discuss replies are queued for the agent separately from Build — usually sooner than a full Build.";

function isFixThread(thread) {
  return thread && thread.annotation && thread.annotation.type === "fix-this";
}

function isDiscussThread(thread) {
  return thread && thread.annotation && thread.annotation.type === "discuss-this";
}

function threadAtomId(thread) {
  return thread && thread.annotation && thread.annotation.atomId
    ? String(thread.annotation.atomId)
    : "";
}

function openFixAwaitingAgent(threads, atomId) {
  return (threads || []).filter(function (thread) {
    return (
      thread.state === "open" &&
      isFixThread(thread) &&
      threadAtomId(thread) === atomId &&
      thread.awaitingAgent === true &&
      thread.awaitingCarl !== true
    );
  });
}

function openDiscussAwaitingAgent(threads, atomId) {
  return (threads || []).filter(function (thread) {
    return (
      thread.state === "open" &&
      isDiscussThread(thread) &&
      threadAtomId(thread) === atomId &&
      thread.awaitingAgent === true &&
      thread.awaitingCarl !== true
    );
  });
}

function comparisonPull(thread) {
  const pull = thread && thread.comparison && thread.comparison.pullRequest;
  if (!pull || !Number.isInteger(Number(pull.number)) || Number(pull.number) < 1) {
    return null;
  }
  return {
    number: Number(pull.number),
    url: String(pull.url || ""),
  };
}

function threadsForPull(threads, atomId, pullNumber) {
  return (threads || []).filter(function (thread) {
    if (threadAtomId(thread) !== atomId || !isFixThread(thread)) return false;
    const pull = comparisonPull(thread);
    return pull && pull.number === pullNumber;
  });
}

function publishableBatches(threads, atomId) {
  const closedWithPull = (threads || []).filter(function (thread) {
    return (
      thread.state === "closed" &&
      isFixThread(thread) &&
      threadAtomId(thread) === atomId &&
      comparisonPull(thread)
    );
  });
  const seen = new Set();
  const batches = [];
  closedWithPull.forEach(function (thread) {
    const pull = comparisonPull(thread);
    if (!pull || seen.has(pull.number)) return;
    seen.add(pull.number);
    const batch = threadsForPull(threads, atomId, pull.number);
    const allClosed = batch.length > 0 && batch.every(function (item) {
      return item.state === "closed";
    });
    if (allClosed) {
      batches.push({
        pullRequest: pull,
        issueNumbers: batch.map(function (item) { return item.number; }),
      });
    }
  });
  return batches;
}

function latestRequest(requests, predicate) {
  const matches = (requests || []).filter(predicate);
  if (!matches.length) return null;
  return matches.slice().sort(function (left, right) {
    return String(right.updatedAt || right.requestedAt || "")
      .localeCompare(String(left.updatedAt || left.requestedAt || ""));
  })[0];
}

function activeBuildRequest(requests, atomId) {
  return latestRequest(requests, function (request) {
    return (
      request.kind === "build" &&
      request.atomId === atomId &&
      ACTIVE_BUILD.has(request.status)
    );
  });
}

function activePublishRequest(requests, atomId) {
  return latestRequest(requests, function (request) {
    return (
      request.kind === "publish" &&
      request.atomId === atomId &&
      ACTIVE_PUBLISH.has(request.status)
    );
  });
}

function activeDiscussRequest(requests, issueNumber) {
  return latestRequest(requests, function (request) {
    return (
      request.kind === "discuss" &&
      Array.isArray(request.issueNumbers) &&
      request.issueNumbers.indexOf(issueNumber) >= 0 &&
      ACTIVE_DISCUSS.has(request.status)
    );
  });
}

function statusLabelFor(request) {
  if (!request) return null;
  if (request.status === "queued") return "Queued for agent";
  if (request.status === "building") return "Building";
  if (request.status === "publishing") return "Publishing";
  if (request.status === "ready") return "Ready";
  if (request.status === "failed") return "Failed";
  if (request.status === "cancelled") return "Cancelled";
  return request.status;
}

const CANCEL_BUILD_HINT =
  "Cancel the queued or in-progress Build for this topic and take the turn back. Open Fix this threads stay In review.";

function cancelActiveBuildRequests(requests, atomId, meta) {
  const now = (meta && meta.updatedAt) || new Date().toISOString();
  const message =
    (meta && meta.message) || "Build cancelled — your turn";
  const cancelled = [];
  const next = (requests || []).map(function (request) {
    if (
      request.kind === "build" &&
      request.atomId === atomId &&
      ACTIVE_BUILD.has(request.status)
    ) {
      const updated = Object.assign({}, request, {
        status: "cancelled",
        updatedAt: now,
        message: message,
      });
      cancelled.push(updated);
      return updated;
    }
    return request;
  });
  return { requests: next, cancelled: cancelled };
}

function buildActionState(threads, requests, atomId) {
  const eligible = openFixAwaitingAgent(threads, atomId);
  const active = activeBuildRequest(requests, atomId);
  const readyFix = (threads || []).filter(function (thread) {
    return (
      thread.state === "open" &&
      isFixThread(thread) &&
      threadAtomId(thread) === atomId &&
      thread.awaitingCarl === true
    );
  });
  let enabled = eligible.length > 0 && !active;
  let reason = null;
  if (active) {
    enabled = false;
    reason = "A Build for this topic is already " + active.status + ".";
  } else if (!eligible.length) {
    enabled = false;
    reason = readyFix.length
      ? "Open Fix this threads are Ready — use Show changes, then Publish after you resolve them."
      : "No open Fix this threads awaiting the agent on this topic.";
  }
  const displayRequest = active || (readyFix.length
    ? latestRequest(requests, function (request) {
      return request.kind === "build" && request.atomId === atomId && request.status === "ready";
    })
    : null);
  return {
    enabled,
    reason,
    status: displayRequest ? displayRequest.status : (readyFix.length ? "ready" : null),
    statusLabel: displayRequest
      ? statusLabelFor(displayRequest)
      : (readyFix.length ? "Ready" : null),
    issueNumbers: eligible.map(function (thread) { return thread.number; }),
    requestId: displayRequest ? displayRequest.id : null,
    timing: BUILD_TIMING,
    hint:
      "Handle open Fix this comments on this topic: draft a Help PR + preview so you can Show changes. Does not publish live. " +
      BUILD_TIMING,
    cancelEnabled: Boolean(active),
    cancelHint: CANCEL_BUILD_HINT,
  };
}

function publishActionState(threads, requests, atomId) {
  const batches = publishableBatches(threads, atomId);
  const active = activePublishRequest(requests, atomId);
  let enabled = batches.length > 0 && !active;
  let reason = null;
  const batch = batches[0] || null;
  if (active) {
    enabled = false;
    reason = "A Publish for this topic is already " + active.status + ".";
  } else if (!batch) {
    enabled = false;
    const openReady = (threads || []).some(function (thread) {
      return (
        thread.state === "open" &&
        isFixThread(thread) &&
        threadAtomId(thread) === atomId &&
        thread.awaitingCarl === true
      );
    });
    reason = openReady
      ? "Resolve Ready Fix this threads for this topic before Publish."
      : "No approved (closed) Fix this batch with a Help PR is ready to publish for this topic.";
  }
  return {
    enabled,
    reason,
    status: active ? active.status : null,
    statusLabel: statusLabelFor(active),
    issueNumbers: batch ? batch.issueNumbers : [],
    pullRequest: batch ? batch.pullRequest : null,
    requestId: active ? active.id : null,
    timing: PUBLISH_TIMING,
    hint:
      "Ship the approved Help batch for this topic to live Help. Only after you’ve resolved the Ready threads. " +
      PUBLISH_TIMING,
  };
}

function canPromoteDiscuss(thread) {
  return Boolean(
    thread &&
    thread.state === "open" &&
    isDiscussThread(thread)
  );
}

function createWorkflowRequest(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new Error("workflow request must be an object");
  }
  const kind = String(input.kind || "");
  if (!["build", "publish", "discuss"].includes(kind)) {
    throw new Error("invalid workflow kind");
  }
  const atomId = String(input.atomId || "").trim();
  if (!/^[a-z0-9][a-z0-9:-]{0,127}$/.test(atomId)) {
    throw new Error("invalid atomId");
  }
  const issueNumbers = Array.isArray(input.issueNumbers)
    ? input.issueNumbers.map(Number).filter(function (n) {
      return Number.isInteger(n) && n >= 1;
    })
    : [];
  if (kind !== "publish" && !issueNumbers.length) {
    throw new Error("workflow request needs at least one issue");
  }
  if (kind === "publish" && (!input.pullRequest || !Number(input.pullRequest.number))) {
    throw new Error("publish request needs a pull request");
  }
  const now = input.requestedAt || new Date().toISOString();
  return {
    id: String(input.id || (kind + "-" + Date.now().toString(36))),
    kind,
    status: String(input.status || "queued"),
    atomId,
    issueNumbers,
    pullRequest: input.pullRequest
      ? {
        number: Number(input.pullRequest.number),
        url: String(input.pullRequest.url || ""),
      }
      : null,
    batchId: input.batchId ? String(input.batchId) : null,
    requestedBy: String(input.requestedBy || ""),
    requestedAt: now,
    updatedAt: input.updatedAt || now,
    message: String(
      input.message ||
      (kind === "discuss"
        ? "Queued for agent discuss reply"
        : kind === "publish"
          ? "Queued for agent publish"
          : "Queued for agent")
    ),
    dispatch: input.dispatch || null,
  };
}

function parseWorkflowStore(body) {
  try {
    const value = JSON.parse(body || "");
    if (!value || value.schemaVersion !== 1 || !Array.isArray(value.requests)) {
      return { schemaVersion: 1, requests: [] };
    }
    return {
      schemaVersion: 1,
      requests: value.requests.map(createWorkflowRequest),
    };
  } catch (_) {
    return { schemaVersion: 1, requests: [] };
  }
}

function atomActionsState(threads, requests, atomId) {
  return {
    atomId,
    build: buildActionState(threads, requests, atomId),
    publish: publishActionState(threads, requests, atomId),
    discussQueued: openDiscussAwaitingAgent(threads, atomId).map(function (thread) {
      const active = activeDiscussRequest(requests, thread.number);
      return {
        issueNumber: thread.number,
        status: active ? active.status : "awaiting-agent",
        statusLabel: active ? statusLabelFor(active) : "Awaiting agent",
        timing: DISCUSS_TIMING,
      };
    }),
  };
}

module.exports = {
  BUILD_TIMING,
  PUBLISH_TIMING,
  DISCUSS_TIMING,
  CANCEL_BUILD_HINT,
  openFixAwaitingAgent,
  openDiscussAwaitingAgent,
  publishableBatches,
  buildActionState,
  publishActionState,
  canPromoteDiscuss,
  createWorkflowRequest,
  parseWorkflowStore,
  atomActionsState,
  statusLabelFor,
  activeBuildRequest,
  activePublishRequest,
  activeDiscussRequest,
  cancelActiveBuildRequests,
  comparisonPull,
};
