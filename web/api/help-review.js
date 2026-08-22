"use strict";

const crypto = require("node:crypto");
const {
  authorizeCollaborator,
  createThread,
  createComparisonThread,
  replaceText,
  listThreadSummaries,
  listThreads,
  getThread,
  comparisonForIssue,
  threadForCreatedIssue,
  replyToThread,
  closeThread,
  getBaseline,
  dashboard,
  startReview,
  approveAtom,
  atomActions,
  requestBuild,
  cancelBuild,
  requestPublish,
  requestDiscussReply,
  promoteDiscussToFix,
  sealSession,
  openSession,
} = require("../.help-review-server/review_store");

const COOKIE = "__Host-myclick_help_review";
const STATE_COOKIE = "__Host-myclick_help_oauth";
const mutationWindows = new Map();

function send(res, status, value, headers) {
  Object.entries(headers || {}).forEach(([name, content]) => res.setHeader(name, content));
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "no-store, private");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.status(status).json(value);
}

function cookies(req) {
  return Object.fromEntries(
    String(req.headers.cookie || "")
      .split(";")
      .map((part) => part.trim().split("="))
      .filter((pair) => pair.length === 2)
      .map(([key, value]) => [key, decodeURIComponent(value)])
  );
}

function setCookie(res, name, value, maxAge) {
  const cookie = [
    name + "=" + encodeURIComponent(value),
    "Path=/",
    "HttpOnly",
    "Secure",
    "SameSite=Lax",
    "Max-Age=" + maxAge,
  ].join("; ");
  const existing = res.getHeader("Set-Cookie") || [];
  res.setHeader("Set-Cookie", Array.isArray(existing) ? existing.concat(cookie) : [existing, cookie]);
}

function returnUrl(req) {
  const proto = req.headers["x-forwarded-proto"] || "https";
  const host = req.headers["x-forwarded-host"] || req.headers.host;
  return proto + "://" + host + "/api/help-review?action=callback";
}

function safeReturnTo(value, req) {
  try {
    const expected = new URL("https://" + (req.headers["x-forwarded-host"] || req.headers.host));
    const candidate = new URL(value || "/help/", expected);
    if (candidate.host !== expected.host || !candidate.pathname.startsWith("/help")) return "/help/";
    return candidate.pathname + candidate.search + candidate.hash;
  } catch (_) {
    return "/help/";
  }
}

function body(req) {
  if (req.body && typeof req.body === "object") return req.body;
  try {
    return JSON.parse(req.body || "{}");
  } catch (_) {
    throw new Error("request body must be valid JSON");
  }
}

function rateLimit(user) {
  const now = Date.now();
  const recent = (mutationWindows.get(user) || []).filter((stamp) => now - stamp < 60000);
  if (recent.length >= 20) {
    const error = new Error("Too many review changes. Wait a minute and try again.");
    error.status = 429;
    throw error;
  }
  recent.push(now);
  mutationWindows.set(user, recent);
}

async function session(req) {
  const sealed = cookies(req)[COOKIE];
  if (!sealed) return null;
  const value = openSession(sealed, process.env.HELP_REVIEW_SESSION_SECRET);
  if (!value.exp || value.exp < Date.now() || !value.token || !value.csrf) return null;
  value.user = await authorizeCollaborator(value.token);
  return value;
}

module.exports = async function handler(req, res) {
  if (process.env.HELP_REVIEW_ENABLED !== "true") {
    return send(res, 404, { error: "Help Review Mode is not enabled." });
  }
  const action = String(req.query.action || "session");
  try {
    if (action === "login") {
      if (!process.env.GITHUB_OAUTH_CLIENT_ID || !process.env.GITHUB_OAUTH_CLIENT_SECRET) {
        return send(res, 503, { error: "GitHub OAuth is not configured." });
      }
      const state = crypto.randomBytes(24).toString("base64url");
      const oauth = sealSession(
        { state, returnTo: safeReturnTo(req.query.returnTo, req), exp: Date.now() + 10 * 60 * 1000 },
        process.env.HELP_REVIEW_SESSION_SECRET
      );
      setCookie(res, STATE_COOKIE, oauth, 600);
      const target = new URL("https://github.com/login/oauth/authorize");
      target.searchParams.set("client_id", process.env.GITHUB_OAUTH_CLIENT_ID);
      target.searchParams.set("redirect_uri", returnUrl(req));
      target.searchParams.set("scope", "repo");
      target.searchParams.set("state", state);
      res.statusCode = 302;
      res.setHeader("Location", target.toString());
      return res.end();
    }

    if (action === "callback") {
      const oauth = openSession(cookies(req)[STATE_COOKIE], process.env.HELP_REVIEW_SESSION_SECRET);
      if (!oauth || oauth.exp < Date.now() || oauth.state !== req.query.state) {
        return send(res, 400, { error: "OAuth state is invalid or expired." });
      }
      const exchange = await fetch("https://github.com/login/oauth/access_token", {
        method: "POST",
        headers: { Accept: "application/json", "Content-Type": "application/json" },
        body: JSON.stringify({
          client_id: process.env.GITHUB_OAUTH_CLIENT_ID,
          client_secret: process.env.GITHUB_OAUTH_CLIENT_SECRET,
          code: req.query.code,
          redirect_uri: returnUrl(req),
        }),
      });
      const tokenResult = await exchange.json();
      if (!exchange.ok || !tokenResult.access_token) {
        return send(res, 401, { error: "GitHub sign-in did not return an access token." });
      }
      const user = await authorizeCollaborator(tokenResult.access_token);
      const csrf = crypto.randomBytes(24).toString("base64url");
      setCookie(
        res,
        COOKIE,
        sealSession(
          { token: tokenResult.access_token, csrf, user, exp: Date.now() + 8 * 60 * 60 * 1000 },
          process.env.HELP_REVIEW_SESSION_SECRET
        ),
        8 * 60 * 60
      );
      setCookie(res, STATE_COOKIE, "", 0);
      res.statusCode = 302;
      res.setHeader("Location", oauth.returnTo || "/help/");
      return res.end();
    }

    const auth = await session(req);
    if (!auth) {
      if (action === "session") return send(res, 200, { authenticated: false });
      return send(res, 401, { error: "GitHub sign-in is required." });
    }
    if (action === "session") {
      return send(res, 200, { authenticated: true, user: auth.user, csrf: auth.csrf });
    }

    if (req.method !== "GET") {
      if (req.headers["x-help-review-csrf"] !== auth.csrf) {
        return send(res, 403, { error: "CSRF check failed." });
      }
      rateLimit(auth.user.login);
    }

    if (action === "item" && req.method === "GET") {
      const composition = String(req.headers["x-help-composition"] || "");
      const atomId = composition.startsWith("atom:") ? composition.slice(5) : "";
      const detail = String(req.query.detail || "") === "1";
      const started = Date.now();
      const [threads, baseline] = await Promise.all([
        detail
          ? listThreads(auth.token, composition)
          : listThreadSummaries(auth.token, composition),
        atomId ? getBaseline(auth.token, atomId) : null,
      ]);
      console.error(
        "[help-review-timing] item " +
          Math.round(Date.now() - started) +
          "ms detail=" +
          detail +
          " threads=" +
          threads.length
      );
      return send(res, 200, { threads, baseline });
    }
    if (action === "thread" && req.method === "GET") {
      const issueNumber = Number(req.query.issue);
      return send(res, 200, { thread: await getThread(auth.token, issueNumber) });
    }
    if (action === "dashboard" && req.method === "GET") {
      return send(res, 200, await dashboard(auth.token));
    }
    if (action === "comparison" && req.method === "GET") {
      const issueNumber = Number(req.query.issue);
      return send(res, 200, await comparisonForIssue(auth.token, issueNumber));
    }
    if (action === "create-thread" && req.method === "POST") {
      const input = body(req);
      const issue = input.comparisonSide || input.parentIssueNumber
        ? await createComparisonThread(auth.token, input)
        : await createThread(auth.token, input, auth.user);
      return send(res, 201, {
        number: issue.number,
        url: issue.html_url,
        thread: threadForCreatedIssue(issue),
      });
    }
    if (action === "replace-text" && req.method === "POST") {
      return send(res, 201, await replaceText(auth.token, body(req), auth.user));
    }
    if (action === "reply-thread" && req.method === "POST") {
      const input = body(req);
      const comment = await replyToThread(
        auth.token,
        Number(input.issueNumber),
        input.comment
      );
      return send(res, 201, { id: comment.id, url: comment.html_url });
    }
    if (action === "close-thread" && req.method === "POST") {
      const input = body(req);
      await closeThread(auth.token, Number(input.issueNumber));
      return send(res, 200, { ok: true });
    }
    if (action === "mark-reviewed" && req.method === "POST") {
      const baseline = await approveAtom(auth.token, body(req), auth.user);
      return send(res, 200, { baseline, lifecycle: baseline });
    }
    if (action === "start-review" && req.method === "POST") {
      const lifecycle = await startReview(auth.token, body(req), auth.user);
      return send(res, 200, { lifecycle });
    }
    if (action === "approve-atom" && req.method === "POST") {
      const lifecycle = await approveAtom(auth.token, body(req), auth.user);
      return send(res, 200, { baseline: lifecycle, lifecycle });
    }
    if (action === "atom-actions" && req.method === "GET") {
      return send(res, 200, await atomActions(auth.token, String(req.query.atomId || "")));
    }
    if (action === "promote-thread" && req.method === "POST") {
      const input = body(req);
      const thread = await promoteDiscussToFix(auth.token, Number(input.issueNumber));
      return send(res, 200, { thread });
    }
    if (action === "request-build" && req.method === "POST") {
      const input = body(req);
      return send(res, 201, await requestBuild(auth.token, input.atomId, auth.user));
    }
    if (action === "cancel-build" && req.method === "POST") {
      const input = body(req);
      return send(res, 200, await cancelBuild(auth.token, input.atomId, auth.user));
    }
    if (action === "request-publish" && req.method === "POST") {
      const input = body(req);
      return send(res, 201, await requestPublish(auth.token, input.atomId, auth.user));
    }
    if (action === "request-discuss" && req.method === "POST") {
      const input = body(req);
      return send(res, 201, await requestDiscussReply(auth.token, Number(input.issueNumber), auth.user));
    }
    return send(res, 404, { error: "Unknown Help Review action." });
  } catch (error) {
    const status = error.status && Number.isInteger(error.status) ? error.status : 400;
    return send(res, status, { error: error.message || "Help Review request failed." });
  }
};
