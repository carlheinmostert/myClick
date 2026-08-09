// THE DASHBOARD. The page opens with this, not with a table: what the Organisation
// owns, how much of it is handed out, and what its Flow situation is.
//
// Two things here are non-negotiable and both are pinned below.
//
//   1. THE COMMIT BUTTON IS A REQUEST. There is no payment rail for an
//      Organisation and no invoice behind the press, so nothing may read as a
//      purchase.
//   2. A STEPPER CANNOT ASK FOR FEWER SEATS THAN ARE HANDED OUT, and the prepaid
//      pack cannot go down at all.

import { test } from "node:test";
import assert from "node:assert/strict";
import { renderDashboard, pendingTargets, packStatement } from "../../web/console/views.js";
import { DASH, NOW } from "./fixtures.mjs";

const render = (dash, pending) => renderDashboard(dash, pending, { nowMs: NOW });

// The stepper for one field, sliced out so a test can talk about its own buttons
// rather than about every button on the page.
function stepperFor(html, field) {
  const marker = `data-field="${field}"`;
  const first = html.indexOf(marker);
  assert.notEqual(first, -1, `no stepper for ${field}`);
  const open = html.lastIndexOf(`<div class="stepper">`, first);
  const close = html.indexOf("</div>", html.indexOf(`data-delta`, first));
  return html.slice(open, close + 6);
}

const downButton = (html, field) =>
  stepperFor(html, field).match(new RegExp(`<button[^>]*data-delta="-\\d+"[^>]*>`, "i"));

// ---------------------------------------------------------------------------
// The commit control
// ---------------------------------------------------------------------------

test("the commit control asks, it does not buy", () => {
  const html = render(DASH, { photographer: 11, streaming: 40, topupGb: 0 });
  assert.ok(html.includes("Request these changes"));
  assert.ok(html.includes(`data-act="request-seats"`));
  for (const word of [/\bbuy\b/i, /\bpurchase/i, /\bcheckout\b/i, /\bpay\b/i]) {
    assert.ok(!word.test(html), `the dashboard uses ${word}`);
  }
});

test("the basket says in words that nothing is charged", () => {
  const html = render(DASH, { photographer: 11, streaming: 40, topupGb: 0 });
  assert.match(html, /Nothing is charged/);
  assert.match(html, /no payment rail/i);
});

test("with nothing pending the button is there but cannot be pressed", () => {
  // Present rather than hidden, so an administrator can see what the screen is for
  // before they have chosen anything.
  const html = render(DASH, { photographer: 8, streaming: 40, topupGb: 0 });
  assert.match(html, /Nothing to request yet/);
  assert.match(html, /data-act="request-seats"[^>]* disabled/);
});

test("with something pending the button is live and the basket lists exactly what changed", () => {
  const html = render(DASH, { photographer: 11, streaming: 38, topupGb: 200 });
  assert.match(html, /3 more photographer seats: 8 becomes 11/);
  assert.match(html, /2 fewer streaming seats: 40 becomes 38/);
  assert.match(html, /200 GB added to the prepaid Flow pack: 500 becomes 700/);
  assert.ok(!/data-act="request-seats"[^>]* disabled/.test(html));
});

test("a change of one seat is singular", () => {
  const html = render(DASH, { photographer: 9, streaming: 40, topupGb: 0 });
  assert.match(html, /1 more photographer seat: 8 becomes 9/);
  assert.ok(!html.includes("1 more photographer seats"));
});

test("only what actually changed is in the basket", () => {
  const html = render(DASH, { photographer: 8, streaming: 41, topupGb: 0 });
  assert.ok(!html.includes("photographer seat: "), "an unchanged count reached the basket");
  assert.match(html, /1 more streaming seat: 40 becomes 41/);
});

// ---------------------------------------------------------------------------
// The floors
// ---------------------------------------------------------------------------

test("the down stepper is disabled once the target is down to the seats handed out", () => {
  // 3 photographer seats are handed out, so 3 is the floor: taking a fourth away
  // would be asking to strip a seat off somebody.
  const atFloor = render(DASH, { photographer: 3, streaming: 40, topupGb: 0 });
  assert.match(downButton(atFloor, "photographer")[0], / disabled/);

  const aboveFloor = render(DASH, { photographer: 4, streaming: 40, topupGb: 0 });
  assert.ok(!/ disabled/.test(downButton(aboveFloor, "photographer")[0]));
});

test("the two types floor independently", () => {
  const html = render(DASH, { photographer: 3, streaming: 40, topupGb: 0 });
  assert.match(downButton(html, "photographer")[0], / disabled/);
  assert.ok(!/ disabled/.test(downButton(html, "streaming")[0]), "streaming was floored by photographer's count");
});

test("the target can never be shown below the floor, even if the basket held a lower number", () => {
  // A colleague assigning a seat between two presses raises the floor under a
  // target that was legal when it was chosen. Clamping up here is what stops the
  // console asking for something the database will refuse.
  const t = pendingTargets({ photographer: 1, streaming: 0, topupGb: 0 }, DASH);
  assert.equal(t.photographer, 3, "the target sank below the seats already handed out");
  assert.equal(t.streaming, 12);
});

test("a basket that was never seeded starts at what the Organisation owns", () => {
  assert.deepEqual(pendingTargets(null, DASH), { photographer: 8, streaming: 40, topupGb: 0 });
  assert.deepEqual(pendingTargets({}, DASH), { photographer: 8, streaming: 40, topupGb: 0 });
});

test("a top-up can never be negative -- the pack does not go down", () => {
  assert.equal(pendingTargets({ topupGb: -500 }, DASH).topupGb, 0);
});

test("pendingTargets survives a dashboard that could not be read, without producing NaN", () => {
  const t = pendingTargets(null, null);
  assert.deepEqual(t, { photographer: 0, streaming: 0, topupGb: 0 });
});

// ---------------------------------------------------------------------------
// The pack stepper
// ---------------------------------------------------------------------------

test("THE PACK HAS NO DOWN STEPPER AT ALL", () => {
  // A permanently disabled control on a thing that can never be reduced is
  // furniture, not information. The card says in words that a pack only goes up.
  const html = render(DASH, { photographer: 8, streaming: 40, topupGb: 100 });
  assert.equal(downButton(html, "topupGb"), null, "the pack offered a way down");
  assert.ok(stepperFor(html, "topupGb").includes(`data-delta="100"`), "the pack must still go up");
});

test("the pack card says in words that it only goes up", () => {
  const html = render(DASH, null);
  assert.match(html, /can only be topped up/);
});

test("Start again is offered once there is something to undo, and not before", () => {
  // With no down stepper on the pack, this is how a top-up added by mistake is
  // taken back out of the basket.
  assert.ok(render(DASH, { photographer: 8, streaming: 40, topupGb: 100 }).includes(`data-act="clear-basket"`));
  assert.ok(!render(DASH, { photographer: 8, streaming: 40, topupGb: 0 }).includes(`data-act="clear-basket"`));
});

// ---------------------------------------------------------------------------
// The shared pack, in words
// ---------------------------------------------------------------------------

test("a live pack leads with what is left and says how it is shared", () => {
  const s = packStatement(DASH, NOW);
  assert.match(s.headline, /380 GB left in the shared pack/);
  assert.match(s.body, /Whoever runs past their own 200 GB first draws on it first/);
  assert.match(s.body, /no per-person cap/);
});

test("NO PACK says so, rather than showing a confident zero", () => {
  const s = packStatement({ ...DASH, pack_balance_gb: 0, pack_available_gb: 0, pack_expires_at: null }, NOW);
  assert.match(s.headline, /No prepaid Flow pack/);
  assert.match(s.body, /nothing to fall back on/);
});

test("A LAPSED PACK NAMES ITS DATE rather than going blank", () => {
  // pack_expires_at is read raw off the table for exactly this: every number that
  // decides money comes through the helper that returns zero for a lapsed pack, so
  // without the raw date the screen would say "0 GB" and explain nothing.
  const s = packStatement(
    { ...DASH, pack_available_gb: 0, pack_expires_at: "2026-05-03T00:00:00Z" },
    NOW,
  );
  assert.match(s.headline, /ran out on 2026-05-03/);
  assert.match(s.body, /still have their own 200 GB each/);
});

test("a SPENT but live pack is a different sentence from a lapsed one", () => {
  const s = packStatement({ ...DASH, pack_available_gb: 0 }, NOW);
  assert.match(s.headline, /spent/);
  assert.ok(!/ran out on/.test(s.headline), "a spent pack was described as an expired one");
});

test("with no clock supplied, an expiry date is not guessed at", () => {
  // Same discipline as the invitation table: expiry is decided from the arguments,
  // never from a clock the renderer reached for itself.
  const s = packStatement({ ...DASH, pack_expires_at: "2020-01-01T00:00:00Z" }, null);
  assert.ok(!/ran out on/.test(s.headline));
});

// ---------------------------------------------------------------------------
// The per-photographer Flow statement
// ---------------------------------------------------------------------------

test("with nobody over their bundle the dashboard says so plainly", () => {
  const html = render({ ...DASH, photographers_over_bundle: 0, photographers_paused: 0 }, null);
  assert.match(html, /Every photographer is inside their own 200 GB\./);
});

test("photographers over their bundle are counted, and a paused one says colleagues are not", () => {
  // With allowances private, an aggregate gauge cannot answer "who is about to run
  // out". These two numbers say how many are in trouble; the members table says
  // which.
  const html = render({ ...DASH, photographers_over_bundle: 3, photographers_paused: 1 }, null);
  assert.match(html, /3 photographers are past their own 200 GB/);
  assert.match(html, /1 has been paused/);
  assert.match(html, /their colleagues do not/i);
});

test("one photographer over their bundle is singular", () => {
  const html = render({ ...DASH, photographers_over_bundle: 1, photographers_paused: 0 }, null);
  assert.match(html, /1 photographer is past their own 200 GB/);
});

test("THE DASHBOARD NEVER SHOWS AN ORGANISATION-WIDE FLOW ALLOWANCE", () => {
  // The sum of every photographer's bundle is not an allowance -- no photographer
  // may spend another's share of it -- and rendering it as a denominator would
  // recreate in the browser the pooled reading ADR-0055 section 2.3's amendment
  // reverses. get_organisation_dashboard deliberately does not return it.
  const html = render(DASH, null);
  assert.ok(!/allowance/i.test(html), "the dashboard named an Organisation-wide allowance");
  assert.ok(!/1600 GB/.test(html), "8 seats times 200 GB was rendered as one number");
});

// ---------------------------------------------------------------------------
// A request already on the table
// ---------------------------------------------------------------------------

const WITH_REQUEST = {
  ...DASH,
  request_id: "req-1",
  request_photographer_seats: 12,
  request_streaming_seats: 40,
  request_pack_topup_gb: 300,
  request_requested_at: "2026-08-09T08:00:00Z",
};

test("an open request is shown with its date, its numbers, and a way to withdraw it", () => {
  const html = render(WITH_REQUEST, null);
  assert.match(html, /You already asked us for this on 2026-08-09/);
  assert.match(html, /12 photographer seats, 40 streaming seats/);
  assert.match(html, /300 GB added to the pack/);
  assert.ok(html.includes(`data-act="withdraw-request" data-request="req-1"`));
});

test("an open request with no top-up does not claim one", () => {
  const html = render({ ...WITH_REQUEST, request_pack_topup_gb: 0 }, null);
  assert.ok(!html.includes("added to the pack"));
});

test("with no open request there is nothing to withdraw", () => {
  assert.ok(!render(DASH, null).includes(`data-act="withdraw-request"`));
});

// ---------------------------------------------------------------------------
// Reading nothing
// ---------------------------------------------------------------------------

test("the dashboard renders without throwing when every figure is missing", () => {
  // renderDashboard is never called with null in main.js -- a failed read replaces
  // the whole region with a notice instead -- but a renderer that throws on a null
  // takes the page down with it, and the guard is one line.
  const html = renderDashboard(null, null, { nowMs: NOW });
  assert.ok(!html.includes("NaN"));
  assert.ok(!html.includes("undefined"));
  assert.match(html, /No prepaid Flow pack/);
});

test("a hostile Organisation-supplied request id cannot break out of the withdraw control", () => {
  const html = render({ ...WITH_REQUEST, request_id: `x" onclick="alert(1)` }, null);
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});
