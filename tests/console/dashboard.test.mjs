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
  // A SEAT LINE IS AN ABSOLUTE TARGET, so "8 becomes 11" is exact and stays.
  assert.match(html, /3 more photographer seats: 8 becomes 11/);
  assert.match(html, /2 fewer streaming seats: 40 becomes 38/);
  assert.match(html, /200 GB added to the prepaid Flow pack/);
  assert.ok(!/data-act="request-seats"[^>]* disabled/.test(html));
});

test("THE PACK LINE DOES NOT PREDICT A RESULTING BALANCE, because it cannot", () => {
  // A top-up is a REQUEST an operator settles later, and a credit adds to whatever is
  // still LIVE at that moment rather than to the figure on screen now. The old line
  // read "500 becomes 700" -- arithmetic on the wrong operand, presented as a fact.
  const html = render(DASH, { photographer: 8, streaming: 40, topupGb: 200 });
  assert.ok(!/becomes 700/.test(html), "the basket predicted a balance nobody can promise");
  assert.ok(
    !/prepaid Flow pack: \d/.test(html),
    "the pack line still claims what the balance will become",
  );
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

// ---------------------------------------------------------------------------
// THE PACK CARD, WHICH TOLD A PAYING SCHOOL IT HAD BOUGHT NOTHING
// ---------------------------------------------------------------------------

test("the pack card names the money AND the headroom, and says which is which", () => {
  // It printed ONE number -- the period's opening headroom -- under the words
  // "GB bought". The two are different facts and the card now carries both.
  const html = render(DASH, null);
  assert.match(html, /500 GB on the pack, 380 GB of it still to draw/);
  assert.ok(!/GB bought/.test(html), "the card still calls a headroom figure a purchase");
});

test("the card no longer claims the pack never goes down, because it does", () => {
  // Both figures fall: the headroom as photographers draw on it, and the balance
  // itself when a credit settles it down to what was still live. What is true is
  // that nothing on this screen can ask for less.
  const html = render(DASH, null);
  assert.ok(!/never goes down/.test(html));
  assert.match(html, /no way to ask for less/);
});

// ---------------------------------------------------------------------------
// RESERVED SEATS COUNT AS OUT OF THE POOL, EVERYWHERE THIS SCREEN COUNTS (0117).
//
// A seat held for somebody who has been invited and has not arrived is spent the
// instant it is reserved. If the dashboard did not count it, an admin could ask to
// own fewer seats than are actually spoken for, and the console would send a request
// the database refuses -- while the whole point of clamping the stepper here is that
// it never does.
//
// But a held seat is NOT "handed out", and the card must not say it is: that would
// describe a person who has not arrived. get_organisation_dashboard keeps assigned
// and held as separate columns for exactly this reason, and the sentence keeps them
// as separate clauses.
// ---------------------------------------------------------------------------

const WITH_HELD = {
  ...DASH,
  photographer_seats_owned: 8,
  photographer_seats_assigned: 3,
  photographer_seats_held: 2,
  streaming_seats_owned: 40,
  streaming_seats_assigned: 12,
  streaming_seats_held: 1,
};

test("THE CARD NAMES HELD SEATS SEPARATELY, and does not call them handed out", () => {
  const html = render(WITH_HELD, null);
  assert.match(html, /3 of 8 handed out, and 2 more held for people who have not arrived yet\./);
  assert.match(html, /12 of 40 handed out, and 1 more held for somebody who has not arrived yet\./);
  // The distinction is the point: a held seat is gone from the pool but belongs to
  // nobody who is here, so it must not be folded into the handed-out figure.
  assert.ok(!/5 of 8 handed out/.test(html), "held seats were counted as handed out");
});

test("with nothing held the card reads WORD FOR WORD as it always did", () => {
  // The clause is omitted rather than rendered as "and 0 more held", so the ordinary
  // Organisation with nobody mid-invitation is not made to read about a case it is
  // not in, nor a reworded version of a sentence that was already right.
  const html = render(DASH, null);
  assert.match(html, /3 of 8 handed out\. Each one carries its own 200 GB\./);
  assert.match(html, /12 of 40 handed out\. A streaming seat receives photos/);
  assert.ok(!/held for/.test(html));
});

test("THE STEPPER FLOOR IS ASSIGNED PLUS HELD, so a reservation cannot be destroyed", () => {
  // 3 assigned + 2 held = 5 out of the pool. A target of 5 is the floor.
  const t = pendingTargets({ photographer: 4, streaming: 0, topupGb: 0 }, WITH_HELD);
  assert.equal(t.photographer, 5, "the target sank below the seats already spoken for");
  assert.equal(t.streaming, 13, "12 assigned + 1 held is the streaming floor");
});

test("the down stepper is disabled AT that floor, not one below it", () => {
  const atFloor = render(WITH_HELD, { photographer: 5, streaming: 13, topupGb: 0 });
  assert.match(downButton(atFloor, "photographer")[0], / disabled/);
  assert.match(downButton(atFloor, "streaming")[0], / disabled/);

  const above = render(WITH_HELD, { photographer: 6, streaming: 14, topupGb: 0 });
  assert.ok(!/ disabled/.test(downButton(above, "photographer")[0]));
  assert.ok(!/ disabled/.test(downButton(above, "streaming")[0]));
});

test("a held seat shows in the figure the stepper displays, not only in the floor", () => {
  // The figure, the basket sentence and the payload are the same three numbers.
  const html = render(WITH_HELD, { photographer: 4, streaming: 13, topupGb: 0 });
  assert.match(stepperFor(html, "photographer"), /<span class="figure">5<\/span>/);
});

// ---------------------------------------------------------------------------
// THE ROLLOVER CLAUSE, WHICH WAS TRUE OF A LIVE PACK AND FALSE BESIDE A LAPSED ONE
//
// "what is left rolls on into next month" was printed unconditionally. It IS true
// of a live pack -- _organisation_flow_pack_available spends the balance down across
// months rather than resetting it, so unused headroom really does carry -- and it is
// false the moment the runway lapses, where that same helper returns zero and
// nothing carries anywhere.
//
// The condition is pack_available_gb > 0 rather than a date comparison, because the
// server already returns 0 for an expired pack. Keying off the figure means the card
// and the hero cannot disagree even when the browser clock does.
// ---------------------------------------------------------------------------

const LAPSED = {
  ...DASH,
  pack_settled_balance_gb: 500,
  pack_period_opening_gb: 0,
  pack_available_gb: 0,
  pack_expires_at: "2026-05-03T00:00:00Z",
};

test("A LAPSED PACK IS NOT TOLD ITS LEFTOVERS ROLL ON -- nothing rolls on, this is the defect", () => {
  const html = render(LAPSED, null);
  // The hero directly above the card says the pack ran out. The card said 500 GB was
  // on it and that what is left rolls on into next month.
  assert.match(html, /ran out on 2026-05-03/, "the fixture is not actually a lapsed pack");
  assert.ok(
    !/rolls on/.test(html),
    "the card promises a rollover beside a hero saying the pack has lapsed",
  );
  // The true half of the sentence must survive: it is what the missing down stepper
  // is explained by.
  assert.match(html, /can only be topped up/);
});

test("a LIVE pack with headroom DOES say the leftovers roll on, because they do", () => {
  // Deleting the clause outright would have been smaller and would have lost a true,
  // non-obvious fact -- a school's first question about a prepaid pack is whether it
  // resets monthly, and it does not.
  const html = render(DASH, null);
  assert.match(html, /rolls on into next month/);
});

test("a spent but still LIVE pack is not promised a rollover either", () => {
  // available 0 with the runway still open: there is nothing left to roll on, so the
  // clause would be vacuous at best and read as a promise at worst.
  const html = render(
    { ...DASH, pack_settled_balance_gb: 500, pack_period_opening_gb: 0, pack_available_gb: 0 },
    null,
  );
  assert.ok(!/rolls on/.test(html));
});

// ---------------------------------------------------------------------------
// THE THIRD-BIGGEST NUMBER ON THE OPENING SCREEN
//
// org_consumed_gb is sum(consumed_gb) over flow_usage_period, and consumed_gb is fed
// only by _flow_debit -- "roll DELIVERED bytes into the publisher's current-period
// usage" -- whose single call site debits once per recipient per photo. ADR-0042
// section 2.3 explicitly REJECTS charging by reach at publish: "Rejected as
// dishonest... Meter actual deliveries instead."
//
// So a school publishing 5 GB to 400 parents reads up to 2000 GB under the word
// "published". The word was the whole defect.
// ---------------------------------------------------------------------------

test("THE BIG PERIOD FIGURE IS DELIVERED BYTES AND THE SCREEN SAYS DELIVERED", () => {
  const html = render(DASH, null);
  assert.match(html, /delivered between 2026-08-01 and 2026-09-01/);
  assert.ok(
    !/published between/.test(html),
    "the delivered-bytes figure is still labelled as what was published",
  );
});

test("and it names the multiplication, because one photo to many people counts many times", () => {
  // Without this a reader still divides by nothing: 620 GB reads as 620 GB of photos
  // rather than as 620 GB of deliveries.
  const html = render(DASH, null);
  assert.match(html, /One photo to ten people is ten deliveries/);
});

test("A LAPSED PACK STILL NAMES THE MONEY ON IT -- this is the defect, exactly", () => {
  // pack_period_opening_gb is ZERO for a lapsed pack, correctly and by design. When
  // that was the only pack column, a school that had paid for 500 GB read "0 GB
  // bought" directly above "Your prepaid pack ran out". The balance survives expiry
  // and is now its own column, so the sentence can be true.
  const s = packStatement(
    {
      ...DASH,
      pack_settled_balance_gb: 500,
      pack_period_opening_gb: 0,
      pack_available_gb: 0,
      pack_expires_at: "2026-05-03T00:00:00Z",
    },
    NOW,
  );
  assert.match(s.headline, /ran out on 2026-05-03/);
  assert.match(s.body, /The 500 GB on it is no longer funding/);
  assert.ok(!/\b0 GB\b/.test(s.body), "a lapsed pack reported the money on it as zero");
});

test("a fully drawn LIVE pack says how much was drawn, not zero", () => {
  // The other half of the same fault: "All 0 GB of it has been drawn."
  const s = packStatement(
    { ...DASH, pack_settled_balance_gb: 500, pack_period_opening_gb: 0, pack_available_gb: 0 },
    NOW,
  );
  assert.match(s.headline, /spent/);
  assert.match(s.body, /All 500 GB of it has been drawn/);
});

test("a live pack describes its balance as being ON the pack, not as bought", () => {
  // credit_organisation_flow_pack settles the balance down to what was still live
  // before adding a purchase, so a 500 on the row is not necessarily 500 anybody
  // paid for in one go. "On the pack" is what the column can support.
  const s = packStatement(DASH, NOW);
  assert.match(s.body, /Of 500 GB on the pack, good until 2027-01-01/);
  assert.ok(!/bought/.test(s.body));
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
  // "their own allowance", not "their own 200 GB": a photographer licence funds
  // 200 GB per calendar month in TOTAL however many accounts hold it, so a second
  // holder of a spent seat with a lapsed trial has an allowance of nothing and is
  // exactly the person this sentence is about (ADR-0055 section 2.3, corrected
  // 2026-08-12).
  assert.match(s.body, /Whoever runs past their own Flow first draws on it first/);
  assert.match(s.body, /no per-person cap/);
});

test("NO PACK says so, rather than showing a confident zero", () => {
  // No pack row at all: the balance coalesces to zero server-side and there is no
  // runway. Note this branch reads the BALANCE, not the headroom -- a real pack whose
  // headroom had run out and whose expiry was never set used to land here and be
  // described as not existing.
  const s = packStatement(
    {
      ...DASH,
      pack_settled_balance_gb: 0,
      pack_period_opening_gb: 0,
      pack_available_gb: 0,
      pack_expires_at: null,
    },
    NOW,
  );
  assert.match(s.headline, /No prepaid Flow pack/);
  assert.match(s.body, /nothing to fall back on/);
});

test("a REAL pack with no runway set is not described as no pack at all", () => {
  // expires_at is nullable -- a balance with no runway never lapses. With the branch
  // keyed on the headroom figure, such a pack drawn down to zero reported "No prepaid
  // Flow pack" to a school that had one.
  const s = packStatement(
    {
      ...DASH,
      pack_settled_balance_gb: 500,
      pack_period_opening_gb: 0,
      pack_available_gb: 0,
      pack_expires_at: null,
    },
    NOW,
  );
  assert.ok(!/No prepaid Flow pack/.test(s.headline), "a paid-for pack was reported as absent");
  assert.match(s.headline, /spent/);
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
  // The 200 GB is said of the SEAT and the pause of the PERSON. This body used to
  // read "Photographers still have their own 200 GB each", which is false of a
  // second holder of a seat already spent this month.
  assert.match(s.body, /Every photographer seat still carries 200 GB a month/);
  assert.match(s.body, /a photographer past their own Flow now pauses/);
  assert.ok(
    !/their own 200 GB each/.test(s.body),
    "a lapsed pack still tells the school every photographer has 200 GB of their own",
  );
});

test("a SPENT but live pack is a different sentence from a lapsed one", () => {
  const s = packStatement({ ...DASH, pack_available_gb: 0 }, NOW);
  assert.match(s.headline, /spent/);
  assert.ok(!/ran out on/.test(s.headline), "a spent pack was described as an expired one");
  // THE BODY WAS ASSERTED BY NOTHING UNTIL 2026-08-12. Only the headline was pinned,
  // so this sentence could be reworded or made false in silence -- found by reverting
  // it to its pre-correction wording and watching all 387 tests stay green. It is the
  // sentence a school reads at the worst moment it reads anything on this screen, and
  // it must say the 200 GB of the SEAT, not of the person: a second holder of a seat
  // already spent this month has none of their own (ADR-0055 section 2.3, corrected
  // 2026-08-12).
  assert.match(s.body, /Every photographer seat still carries 200 GB a month/);
  assert.match(s.body, /a photographer past their own Flow now pauses after the grace window/);
  assert.ok(
    !/their own 200 GB each/.test(s.body),
    "a spent pack still tells the school every photographer has 200 GB of their own",
  );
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
  assert.match(html, /Every photographer is inside their own Flow\./);
});

test("photographers over their bundle are counted, and a paused one says colleagues are not", () => {
  // With allowances private, an aggregate gauge cannot answer "who is about to run
  // out". These two numbers say how many are in trouble; the members table says
  // which.
  //
  // THE SENTENCE NAMES THE ALLOWANCE, NOT 200 GB (corrected 2026-08-12).
  // photographers_over_bundle counts rows carrying overflow_started_at -- people past
  // THE ALLOWANCE THEIR OWN ROW RECORDED. Measured on a from-zero database: a second
  // holder of a seat already spent this month, signup trial lapsed, is counted after
  // publishing ONE BYTE against an allowance of 0.00 GB. The old copy told an
  // administrator that person was "past their own 200 GB".
  const html = render({ ...DASH, photographers_over_bundle: 3, photographers_paused: 1 }, null);
  assert.match(html, /3 photographers are past their own Flow and drawing on the shared pack/);
  assert.ok(
    !/past their own 200 GB/.test(html),
    "the dashboard still claims everybody counted here had 200 GB of their own",
  );
  assert.match(html, /1 has been paused/);
  assert.match(html, /their colleagues do not/i);
});

test("one photographer over their bundle is singular", () => {
  const html = render({ ...DASH, photographers_over_bundle: 1, photographers_paused: 0 }, null);
  assert.match(html, /1 photographer is past their own Flow and drawing on the shared pack/);
});

test("THE DASHBOARD NEVER SHOWS AN ORGANISATION-WIDE FLOW ALLOWANCE", () => {
  // The sum of every photographer's bundle is not an allowance -- no photographer
  // may spend another's share of it -- and rendering it as a denominator would
  // recreate in the browser the pooled reading ADR-0055 section 2.3's amendment
  // reverses. get_organisation_dashboard deliberately does not return it.
  //
  // THIS GUARD IS BLUNT ON PURPOSE AND IT CAUGHT A REAL EDIT (2026-08-12). Correcting
  // the per-photographer copy above -- "past their own 200 GB" is false of a second
  // holder of a spent seat -- first reached for the word "allowance", and this
  // assertion went red. It cannot distinguish a per-photographer allowance from a
  // pooled one, and narrowing it so it could would trade a cheap invariant that has
  // held for a regex nobody can reason about. The copy was reworded to stay inside the
  // console's existing vocabulary instead: Flow, seats, pack.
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
