// THE LICENCES PAGE. What the Organisation owns, what it costs a month, and how to
// add to it and see the new commitment before committing.
//
// THIS FILE USED TO ASSERT THE OPPOSITE COPY, and that is not collateral damage --
// it is the change. Every assertion here that once read "Request these changes" and
// "Nothing is charged until we settle with you" was correct while the button recorded
// an intention over a function that minted nothing. The page now places an ORDER that
// provisions immediately and is invoiced on terms, so the old sentences would be the
// lie the old code's own header warned about, in the other direction.
//
// Four things here are non-negotiable and all four are pinned below.
//
//   1. THE CONSOLE RENDERS AND NEVER COMPUTES. Every rand comes from the server. No
//      test multiplies a seat count by a price to check a figure, because a test that
//      did would be a second implementation of the arithmetic and would agree with a
//      wrong one.
//   2. A ROW THAT DOES NOT APPLY IS NOT RENDERED. No "Discount R0.00", no "VAT R0.00".
//   3. THE FLOOR IS LIVE AND EXPLAINS ITSELF. The minus button is never `disabled`;
//      at the floor it carries the sentence instead.
//   4. THE BUTTON WAITS FOR ITS OWN FIGURE. Nothing can be ordered until a quote for
//      what is on screen has arrived.

import { test } from "node:test";
import assert from "node:assert/strict";
import {
  renderLicences,
  renderOwnedTable,
  pendingTargets,
  packStatement,
  rands,
} from "../../web/console/views.js";
import { DASH, BILLING, BILLING_NO_DISCOUNT, QUOTE, ORDER, TOPUP, NOW } from "./fixtures.mjs";

// The page as main.js paints it. `pending` null means the basket has not been touched.
const render = (over = {}) =>
  renderLicences({
    dash: DASH,
    billing: BILLING,
    orders: null,
    topups: null,
    pending: null,
    quote: null,
    quoteState: "ready",
    nowMs: NOW,
    ...over,
  });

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
// The money block
// ---------------------------------------------------------------------------

test("the owned table shows owned, used, available, the unit price and the line", () => {
  const html = renderOwnedTable(BILLING);
  assert.match(html, /Photographer/);
  assert.match(html, /Streaming/);
  // Used is assigned PLUS held, and available is what the server said is genuinely
  // spare. Neither is worked out here.
  assert.match(html, /<td class="num">8<\/td>/);
  assert.match(html, /<td class="num">40<\/td>/);
  assert.ok(html.includes("R99.00"), "the photographer unit price is missing");
  assert.ok(html.includes("R49.00"), "the streaming unit price is missing");
  assert.ok(html.includes("R792.00"), "the photographer line total is missing");
  assert.ok(html.includes("R1 960.00"), "the streaming line total is missing");
});

test("THE FOUR FOOT LINES ARE SUBTOTAL, DISCOUNT, VAT, TOTAL -- and the total is the GROSS", () => {
  // A page that summed net prices and labelled the result the monthly commitment
  // would be understating the bill by the tax, on the one screen in the product built
  // for somebody spending money.
  const html = renderOwnedTable(BILLING);
  const order = ["Subtotal", "Discount, 10%", "VAT, 15%", "Total a month"].map((s) =>
    html.indexOf(s),
  );
  for (const [i, at] of order.entries()) {
    assert.notEqual(at, -1, `foot line ${i} is missing`);
    if (i > 0) assert.ok(at > order[i - 1], `foot line ${i} is out of order`);
  }
  assert.ok(html.includes("R2 752.00"), "the subtotal is missing");
  assert.ok(html.includes("-R275.20"), "the discount is missing or is not shown as a reduction");
  assert.ok(html.includes("R371.52"), "the tax line is missing");
  assert.ok(html.includes("R2 848.32"), "the gross total is missing");
});

test("A SCHOOL WITH NO DISCOUNT SEES NO DISCOUNT LINE, not a zero", () => {
  // A row reading "Discount R0.00" invites "how do I get one?", which is a sales
  // conversation rather than a console.
  const html = renderOwnedTable(BILLING_NO_DISCOUNT);
  assert.ok(!/Discount/.test(html), "an undiscounted school was shown a discount line");
  assert.ok(!html.includes("R0.00"), "a zero money line was rendered");
  // And the tax is computed on the plain subtotal, which is the server's job and is
  // simply printed here.
  assert.ok(html.includes("R412.80"), "the tax on the undiscounted subtotal is missing");
  assert.ok(html.includes("R3 164.80"), "the undiscounted gross total is missing");
});

test("A ZERO VAT RATE RENDERS NO TAX LINE EITHER, for the same reason", () => {
  // If myClick is not a registered VAT vendor on the day a school is first invoiced,
  // the rate is zero and the line is a question rather than information.
  const html = renderOwnedTable({
    ...BILLING_NO_DISCOUNT,
    vat_rate_percent: 0,
    monthly_vat_amount: 0,
    monthly_total_incl_vat: 2752,
  });
  assert.ok(!/VAT/.test(html), "a zero-rated school was shown a tax line");
  assert.ok(html.includes("R2 752.00"));
});

test("the discount line says where the number came from and that this console cannot change it", () => {
  const html = renderOwnedTable(BILLING);
  assert.match(html, /Agreed with myClick/);
  assert.match(html, /cannot be changed from this console/);
});

test("THE PAGE NEVER WORKS OUT A FIGURE ITSELF -- a server that sends nothing prints nothing", () => {
  // Every money column absent. A renderer that multiplied seats by the unit price
  // would happily print a total here, and it would be a total no invoice agrees with.
  const html = renderOwnedTable({
    ...BILLING,
    photographer_monthly_ex_vat: undefined,
    streaming_monthly_ex_vat: undefined,
    monthly_subtotal_ex_vat: undefined,
    monthly_total_incl_vat: undefined,
  });
  assert.ok(!/NaN/.test(html), "an absent figure rendered as NaN");
  assert.ok(!/R792/.test(html), "the renderer computed a line total the server did not send");
  assert.ok(html.includes("—"), "an absent figure did not render as an em dash");
});

test("rands formats in the shape a South African invoice uses", () => {
  assert.equal(rands(2752), "R2 752.00");
  assert.equal(rands(99), "R99.00");
  assert.equal(rands(0), "R0.00");
  assert.equal(rands(-275.2), "-R275.20");
  assert.equal(rands(1234567.5), "R1 234 567.50");
  assert.equal(rands(null), "—");
  assert.equal(rands("not money"), "—");
});

// ---------------------------------------------------------------------------
// Used, available, and the seats that are held
// ---------------------------------------------------------------------------

test("USED IS ASSIGNED PLUS HELD, and its hint names both halves", () => {
  // A seat reserved for somebody who has been invited is out of the pool exactly as
  // an assigned one is. A hint that said only "handed out" would send an
  // administrator hunting the Members page for an assignee who does not exist.
  const html = renderOwnedTable({
    ...BILLING,
    photographer_seats_assigned: 3,
    photographer_seats_held: 2,
    photographer_seats_available: 3,
  });
  assert.match(html, /<td class="num">5<span class="tip"/, "used is not assigned plus held");
  assert.match(html, /3 of 8 handed out, and 2 more held for people who have not arrived yet/);
});

test("with nothing held the hint omits the held clause", () => {
  const html = renderOwnedTable(BILLING);
  assert.match(html, /3 of 8 handed out\./);
  assert.ok(!/held for/.test(html), "a school with no reservations was told about them");
});

test("the Licence column carries the one piece of doctrine this page owes", () => {
  const html = renderOwnedTable(BILLING);
  assert.match(html, /A licence is the right to a role, never the grant of it/);
  assert.match(html, /they still ask, and the Click&#39;s admin still approves/);
});

// ---------------------------------------------------------------------------
// Add to it
// ---------------------------------------------------------------------------

test("the commit control is an order, and it says what placing one does", () => {
  const html = render({ pending: { photographer: 11, streaming: 40, topupGb: 0 }, quote: QUOTE });
  assert.ok(html.includes("Update licences"));
  assert.ok(html.includes(`data-act="place-order"`));
  assert.match(html, /Seats go live at once/);
  assert.match(html, /We invoice afterwards, payable in 30 days/);
});

test("the page uses none of the card-checkout words, because this is not one", () => {
  // A school pays on invoice through a finance office. Buy, Purchase and Checkout all
  // describe a gesture that does not happen here and a latency we do not impose.
  const html = render({ pending: { photographer: 11, streaming: 40, topupGb: 250 }, quote: QUOTE });
  for (const word of [/\bbuy\b/i, /\bpurchase/i, /\bcheckout\b/i, /\bpay now\b/i]) {
    assert.ok(!word.test(html), `the Licences page uses ${word}`);
  }
});

test("A CART ON THE SURFACE, ABSOLUTE TARGETS UNDERNEATH -- the pending line shows both", () => {
  const html = render({ pending: { photographer: 11, streaming: 38, topupGb: 0 }, quote: QUOTE });
  assert.match(html, /\+3 Photographer seats {2}\(8 to 11\)/);
  assert.match(html, /−2 Streaming seats {2}\(40 to 38\)/);
  // And the stepper's own value IS the target the server will receive.
  assert.match(stepperFor(html, "photographer"), />11</);
});

test("a change of one seat is singular", () => {
  const html = render({ pending: { photographer: 9, streaming: 40, topupGb: 0 }, quote: QUOTE });
  assert.match(html, /\+1 Photographer seat {2}\(8 to 9\)/);
  assert.ok(!html.includes("+1 Photographer seats"));
});

test("only what actually changed reaches the pending list", () => {
  const html = render({ pending: { photographer: 8, streaming: 41, topupGb: 0 }, quote: QUOTE });
  assert.ok(!/Photographer seat {2}\(/.test(html), "an unchanged count reached the pending list");
  assert.match(html, /\+1 Streaming seat {2}\(40 to 41\)/);
});

test("THE NEW TOTAL IS THE SERVER'S QUOTE AND IT IS THE GROSS", () => {
  const html = render({ pending: { photographer: 11, streaming: 40, topupGb: 250 }, quote: QUOTE });
  assert.match(html, /New total <span>R3 155\.72<\/span> a month incl\. VAT/);
  assert.match(html, /plus <span>R143\.75<\/span> once/);
  // The pack's own line carries the same gross figure, and it is the quote's.
  assert.match(html, /250 GB Flow top-up {2}· {2}R143\.75 once/);
});

test("with nothing added there is no total and the button cannot be pressed", () => {
  const html = render({ pending: { photographer: 8, streaming: 40, topupGb: 0 } });
  assert.match(html, /Nothing added yet/);
  assert.match(html, /data-act="place-order"[^>]* disabled/);
  assert.ok(!html.includes(`data-act="clear-basket"`), "Start again was offered with nothing to undo");
});

test("THE BUTTON WAITS FOR ITS OWN FIGURE -- a quote still in flight leaves it shut", () => {
  // The page's third job is to show the new commitment BEFORE committing. A button
  // that could be pressed ahead of its own figure defeats it.
  const html = render({
    pending: { photographer: 11, streaming: 40, topupGb: 0 },
    quote: null,
    quoteState: "working",
  });
  assert.match(html, /Working out the new total/);
  assert.match(html, /data-act="place-order"[^>]* disabled/);
});

test("A QUOTE THAT FAILED SAYS SO AND STILL LEAVES THE BUTTON SHUT", () => {
  // A page that offered to spend money it could not price would be worse than one
  // that offered nothing.
  const html = render({
    pending: { photographer: 11, streaming: 40, topupGb: 0 },
    quote: null,
    quoteState: "failed",
  });
  assert.match(html, /could not work out what this would cost/);
  assert.match(html, /data-act="place-order"[^>]* disabled/);
});

test("with a quote in hand for what is on screen, the button is live", () => {
  const html = render({ pending: { photographer: 11, streaming: 40, topupGb: 0 }, quote: QUOTE });
  assert.ok(!/data-act="place-order"[^>]* disabled/.test(html));
  assert.ok(html.includes(`data-act="clear-basket"`), "Start again is not offered");
});

// ---------------------------------------------------------------------------
// The floor
// ---------------------------------------------------------------------------

test("THE MINUS BUTTON IS NEVER DISABLED -- at the floor it carries the sentence instead", () => {
  // A greyed-out control tells an administrator something is wrong and refuses to say
  // what, so they press it again, then look for a setting, then write to us.
  const atFloor = render({ pending: { photographer: 3, streaming: 40, topupGb: 0 } });
  assert.ok(
    !/ disabled/.test(downButton(atFloor, "photographer")[0]),
    "the minus button went dead at the floor",
  );
  assert.match(downButton(atFloor, "photographer")[0], /data-floor="/);
});

test("the floor sentence names BOTH halves of what is out of the pool", () => {
  const html = renderLicences({
    dash: DASH,
    billing: {
      ...BILLING,
      photographer_seats_assigned: 5,
      photographer_seats_held: 2,
      photographer_seats_available: 1,
    },
    pending: { photographer: 7, streaming: 40, topupGb: 0 },
    nowMs: NOW,
  });
  assert.match(html, /7 in use: 5 handed out, 2 held for invitations/);
  assert.match(html, /Take a seat back or cancel an invitation on the Members page/);
});

test("with nothing held the floor sentence says so rather than naming a reservation", () => {
  const html = render({ pending: { photographer: 3, streaming: 40, topupGb: 0 } });
  assert.match(html, /3 seats are in use, all handed out/);
  assert.ok(!/cancel an invitation/.test(html));
});

test("AN ORGANISATION HOLDING NONE IS NOT SENT TO UNDO SOMETHING NOBODY DID", () => {
  // The other two floor sentences both say "take a seat back on the Members page",
  // which at zero would send an administrator looking for an assignee who does not
  // exist. A seat count cannot be negative, and saying so is the whole of the answer.
  const html = renderLicences({
    dash: DASH,
    billing: {
      ...BILLING,
      photographer_seats_owned: 0,
      photographer_seats_assigned: 0,
      photographer_seats_held: 0,
      photographer_seats_available: 0,
      photographer_monthly_ex_vat: 0,
    },
    pending: { photographer: 0, streaming: 40, topupGb: 0 },
    nowMs: NOW,
  });
  assert.match(html, /Nobody is holding one, and a seat count cannot go below zero/);
  assert.ok(!/0 seats are in use/.test(html), "the page reported zero seats as being in use");
  assert.ok(!/Take one back/.test(html), "the page sent an administrator to undo something nobody did");
});

test("above the floor there is no sentence to say", () => {
  const html = render({ pending: { photographer: 4, streaming: 40, topupGb: 0 } });
  assert.ok(!/data-floor="/.test(downButton(html, "photographer")[0]));
});

test("the two products floor independently", () => {
  const html = render({ pending: { photographer: 3, streaming: 40, topupGb: 0 } });
  assert.match(downButton(html, "photographer")[0], /data-floor="/);
  assert.ok(
    !/data-floor="/.test(downButton(html, "streaming")[0]),
    "streaming was floored by photographer's count",
  );
});

test("EACH FLOOR HAS ITS OWN SLOT, so two messages within four seconds cannot fight", () => {
  // There was one module-level timer for the whole console. Harmless while transients
  // lived only on member rows an administrator presses one at a time; on this page the
  // two floors are centimetres apart, and hitting the second inside four seconds
  // cleared the FIRST message's timer and left it on screen for good.
  const html = render({ pending: { photographer: 3, streaming: 12, topupGb: 0 } });
  assert.match(html, /class="floor transient" data-transient="photographer"/);
  assert.match(html, /class="floor transient" data-transient="streaming"/);
});

// ---------------------------------------------------------------------------
// The target can never be shown below the floor
// ---------------------------------------------------------------------------

test("the target can never be shown below the floor, even if the basket held a lower number", () => {
  // A colleague assigning a seat between two presses raises the floor under a target
  // that was legal when it was chosen. Clamping here is what stops the console
  // offering to order something the database will refuse.
  const t = pendingTargets({ photographer: 1, streaming: 0, topupGb: 0 }, BILLING);
  assert.equal(t.photographer, 3, "the target sank below the seats already handed out");
  assert.equal(t.streaming, 12);
});

test("THE FLOOR IS ASSIGNED PLUS HELD, so a reservation cannot be destroyed by a stepper", () => {
  const t = pendingTargets(
    { photographer: 4, streaming: 0, topupGb: 0 },
    { ...BILLING, photographer_seats_held: 2, streaming_seats_held: 1 },
  );
  assert.equal(t.photographer, 5, "the target sank below the seats already spoken for");
  assert.equal(t.streaming, 13, "12 assigned + 1 held is the streaming floor");
});

test("a basket that was never seeded starts at what the Organisation owns", () => {
  assert.deepEqual(pendingTargets(null, BILLING), { photographer: 8, streaming: 40, topupGb: 0 });
  assert.deepEqual(pendingTargets({}, BILLING), { photographer: 8, streaming: 40, topupGb: 0 });
});

test("a top-up can never be negative -- the pack does not go down", () => {
  assert.equal(pendingTargets({ topupGb: -500 }, BILLING).topupGb, 0);
});

test("pendingTargets survives a read that failed, without producing NaN", () => {
  assert.deepEqual(pendingTargets(null, null), { photographer: 0, streaming: 0, topupGb: 0 });
});

// ---------------------------------------------------------------------------
// The Flow pack
// ---------------------------------------------------------------------------

test("THE PACK IS BOUGHT IN PACKS, NOT STEPPED -- and there is no way down at all", () => {
  // A pack is a purchase rather than a level, and ADR-0042 §2.6 sells them at exactly
  // these sizes. A permanently disabled minus on a thing that can never be reduced is
  // furniture, not information.
  const html = render({ pending: { photographer: 8, streaming: 40, topupGb: 250 }, quote: QUOTE });
  assert.ok(!html.includes(`data-field="topupGb"`), "the pack still has a stepper");
  for (const size of [0, 100, 250, 500, 1000]) {
    assert.ok(html.includes(`data-gb="${size}"`), `the ${size} GB pack button is missing`);
  }
  assert.match(html, /data-gb="250" aria-pressed="true"/);
  assert.match(html, /data-gb="100" aria-pressed="false"/);
  assert.match(html, /R0\.50 a GB, flat/);
});

test("the Flow region shows one balance, one runway and the top-up history", () => {
  const html = render({ topups: [TOPUP] });
  assert.match(html, /380 GB left in the shared pack/);
  assert.match(html, /of 500 GB · runway ends 2027-01-01/);
  // The history's Paid figure is the server's, at the flat rate with VAT on top.
  assert.match(html, /100 GB/);
  assert.ok(html.includes("R57.50"), "the top-up price is missing");
  assert.match(html, /2027-08-02/, "the runway this credit set is missing");
});

test("A LAPSED PACK IS NOT TOLD ITS BALANCE NEVER EXPIRES -- it just did", () => {
  const html = render({
    dash: {
      ...DASH,
      pack_settled_balance_gb: 500,
      pack_period_opening_gb: 0,
      pack_available_gb: 0,
      pack_expires_at: "2026-05-03T00:00:00Z",
    },
  });
  assert.match(html, /ran out on 2026-05-03/, "the fixture is not actually a lapsed pack");
  assert.match(html, /runway ended 2026-05-03/);
  assert.ok(
    !/nothing you have bought expires/.test(html),
    "the page promised an immortal balance beside a pack that had lapsed",
  );
});

test("a LIVE pack does say that topping up carries the whole balance forward, because it does", () => {
  const html = render({});
  assert.match(html, /nothing you have bought expires while you keep topping up/);
  // And the limit is stated rather than left to be discovered.
  assert.match(html, /A balance allowed to run past its date is gone/);
});

test("with no top-up history there is no empty table", () => {
  const html = render({ topups: [] });
  assert.ok(!/Runway ran to/.test(html), "an empty history rendered its own headings");
});

// ---------------------------------------------------------------------------
// The order
// ---------------------------------------------------------------------------

test("A PLACED ORDER SAYS THE SEATS ARE LIVE AND THE INVOICE IS LATER, as two facts", () => {
  // The seats are live NOW -- that is what the administrator needs in order to go and
  // assign them. Saying the invoice is separate is what stops somebody waiting for a
  // payment step that is not coming.
  const html = render({ orders: [ORDER] });
  assert.match(html, /Updated 2026-08-14\. Your new seats are live\./);
  assert.match(html, /\+3 Photographer seats \(now 11\)/);
  assert.match(html, /250 GB of Flow/);
  assert.ok(html.includes("R3 155.72"), "the order's monthly figure is missing");
  assert.match(html, /Invoice to follow — nothing to pay yet/);
});

test("an invoiced order names its reference and says what is awaited", () => {
  const html = render({
    orders: [{ ...ORDER, state: "invoiced", invoice_number: "INV-0001", invoiced_at: "2026-08-15T00:00:00Z" }],
  });
  assert.match(html, /Invoice INV-0001 sent — awaiting payment/);
});

test("OVERDUE IS THE SERVER'S WORD, NOT A DATE THIS FILE COMPARES", () => {
  // A browser that decided overdue from its own clock would disagree with the invoice
  // on any machine whose time is off.
  const html = render({
    orders: [
      {
        ...ORDER,
        state: "invoiced",
        invoice_number: "INV-0001",
        invoiced_at: "2026-06-01T00:00:00Z",
        is_overdue: true,
        days_overdue: 15,
      },
    ],
  });
  assert.match(html, /Invoice INV-0001 is 15 days past its date/);
});

test("one day overdue is singular", () => {
  const html = render({
    orders: [{ ...ORDER, state: "invoiced", invoiced_at: "2026-07-15T00:00:00Z", is_overdue: true, days_overdue: 1 }],
  });
  assert.match(html, /is 1 day past its date/);
});

test("an overdue order says that and NOTHING MORE -- non-payment does not suspend", () => {
  // is_organisation_admin requires an active Organisation, so suspending a school
  // would blank the very console showing the invoice being chased.
  const html = render({
    orders: [{ ...ORDER, state: "invoiced", invoiced_at: "2026-06-01T00:00:00Z", is_overdue: true, days_overdue: 40 }],
  });
  assert.ok(!/suspend/i.test(html), "the page threatened a suspension");
  assert.ok(!/cut off/i.test(html));
});

test("a paid order says so", () => {
  const html = render({
    orders: [{ ...ORDER, state: "paid", invoice_number: "INV-0001", invoiced_at: "2026-08-15T00:00:00Z", paid_at: "2026-09-01T00:00:00Z" }],
  });
  assert.match(html, /Paid · INV-0001/);
});

test("earlier orders are a table under the newest, not five placed-order blocks", () => {
  const html = render({
    orders: [
      ORDER,
      { ...ORDER, id: "ord-0", placed_at: "2026-07-01T00:00:00Z", state: "paid", invoice_number: "INV-0000", invoiced_at: "2026-07-02T00:00:00Z", paid_at: "2026-07-20T00:00:00Z" },
    ],
  });
  assert.equal(html.split("Your new seats are live").length - 1, 1, "every order got a hero block");
  assert.match(html, /2026-07-01/);
  assert.match(html, /What changed/);
});

test("with no orders there is no order block at all", () => {
  const html = render({ orders: [] });
  assert.ok(!/Your new seats are live/.test(html));
  assert.ok(!/What changed/.test(html));
});

test("THE SOFT CAP IS AN ALERT, NOT A BRAKE -- it warns and the button stays live", () => {
  const html = render({
    pending: { photographer: 60, streaming: 40, topupGb: 0 },
    quote: { ...QUOTE, monthly_total_incl_vat: 7412.55, exceeds_soft_cap: true },
  });
  assert.match(html, /This takes you past R5 000\.00 a month/);
  assert.match(html, /The order still goes through and your seats still go live/);
  assert.ok(
    !/data-act="place-order"[^>]* disabled/.test(html),
    "the soft cap stopped an order, which makes 'seats go live at once' false",
  );
});

test("inside the cap there is no warning", () => {
  const html = render({ pending: { photographer: 11, streaming: 40, topupGb: 0 }, quote: QUOTE });
  assert.ok(!/takes you past/.test(html));
});

// ---------------------------------------------------------------------------
// A request from before the page became an order
// ---------------------------------------------------------------------------

const WITH_REQUEST = {
  ...DASH,
  request_id: "req-1",
  request_photographer_seats: 12,
  request_streaming_seats: 40,
  request_pack_topup_gb: 300,
  request_requested_at: "2026-08-09T08:00:00Z",
};

test("a request recorded before this page could sell anything is shown, with a way out", () => {
  // Nothing on the console creates one any more, and an order supersedes any still
  // open -- but a school that asked under the old framing and has not ordered since
  // must be able to clear it rather than looking at a request it cannot reach.
  const html = render({ dash: WITH_REQUEST });
  assert.match(html, /You asked us for seats on 2026-08-09, before this page could sell them/);
  assert.match(html, /12 photographer seats, 40 streaming seats/);
  assert.match(html, /300 GB of Flow/);
  assert.match(html, /Nothing was charged and nothing changed/);
  assert.ok(html.includes(`data-act="withdraw-request" data-request="req-1"`));
});

test("with no open request there is nothing to withdraw", () => {
  assert.ok(!render({}).includes(`data-act="withdraw-request"`));
});

test("a hostile request id cannot break out of the withdraw control", () => {
  const html = render({ dash: { ...WITH_REQUEST, request_id: `x" onclick="alert(1)` } });
  assert.ok(!html.includes(`onclick="alert(1)"`));
  assert.ok(html.includes("&quot;"));
});

// ---------------------------------------------------------------------------
// The per-photographer Flow statement
// ---------------------------------------------------------------------------

test("with nobody over their bundle the page says so plainly", () => {
  const html = render({ dash: { ...DASH, photographers_over_bundle: 0, photographers_paused: 0 } });
  assert.match(html, /Every photographer is inside their own Flow\./);
});

test("photographers over their bundle are counted, and a paused one says colleagues are not", () => {
  const html = render({ dash: { ...DASH, photographers_over_bundle: 3, photographers_paused: 1 } });
  assert.match(html, /3 photographers are past their own Flow and drawing on the shared pack/);
  assert.ok(
    !/past their own 200 GB/.test(html),
    "the page still claims everybody counted here had 200 GB of their own",
  );
  assert.match(html, /1 has been paused/);
  assert.match(html, /their colleagues do not/i);
});

test("one photographer over their bundle is singular", () => {
  const html = render({ dash: { ...DASH, photographers_over_bundle: 1, photographers_paused: 0 } });
  assert.match(html, /1 photographer is past their own Flow and drawing on the shared pack/);
});

test("THE PAGE NEVER SHOWS AN ORGANISATION-WIDE FLOW ALLOWANCE", () => {
  // The sum of every photographer's bundle is not an allowance -- no photographer may
  // spend another's share of it -- and rendering it as a denominator would recreate in
  // the browser the pooled reading ADR-0055 §2.3's amendment reverses. The guard is
  // blunt on purpose: it cannot distinguish a per-photographer allowance from a pooled
  // one, and narrowing it would trade a cheap invariant for a regex nobody can reason
  // about.
  const html = render({});
  assert.ok(!/allowance/i.test(html), "the page named an Organisation-wide allowance");
  assert.ok(!/1600 GB/.test(html), "8 seats times 200 GB was rendered as one number");
});

// ---------------------------------------------------------------------------
// Reading nothing
// ---------------------------------------------------------------------------

test("A FAILED MONEY READ SHOWS NO MONEY AT ALL, rather than a screen of honest zeros", () => {
  // get_organisation_billing returns exactly one row for an admin of an active
  // Organisation INCLUDING one that has bought nothing, so an absent row is a fault
  // and never an empty state. main.js writes the reason into the notice above.
  const html = renderLicences({ dash: DASH, billing: null, nowMs: NOW });
  assert.ok(!/What you own/.test(html), "a failed money read still drew the owned table");
  assert.ok(!/Update licences/.test(html), "a failed money read left an order button live");
  assert.ok(!/R0\.00/.test(html), "a failed money read printed a zero");
  // The seat-independent half of the page still renders, because that read succeeded.
  assert.match(html, /380 GB left in the shared pack/);
});

test("the page renders without throwing when every figure is missing", () => {
  const html = renderLicences({});
  assert.ok(!html.includes("NaN"));
  assert.ok(!html.includes("undefined"));
  assert.match(html, /No prepaid Flow pack/);
});

// ---------------------------------------------------------------------------
// packStatement -- unchanged behaviour, still pinned
// ---------------------------------------------------------------------------

test("A LAPSED PACK STILL NAMES THE MONEY ON IT", () => {
  // pack_period_opening_gb is ZERO for a lapsed pack, correctly and by design. When
  // that was the only pack column, a school that had paid for 500 GB read "0 GB
  // bought" directly above "Your prepaid pack ran out".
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
  assert.match(s.body, /500 GB on the pack · no longer funding overflow/);
  assert.ok(!/\b0 GB\b/.test(s.body), "a lapsed pack reported the money on it as zero");
});

test("a fully drawn LIVE pack says how much was drawn, not zero", () => {
  const s = packStatement(
    { ...DASH, pack_settled_balance_gb: 500, pack_period_opening_gb: 0, pack_available_gb: 0 },
    NOW,
  );
  assert.match(s.headline, /spent/);
  assert.match(s.body, /All 500 GB drawn/);
});

test("a live pack describes its balance against the pack, not as bought", () => {
  const s = packStatement(DASH, NOW);
  assert.match(s.body, /Of 500 GB · good until 2027-01-01/);
  assert.ok(!/bought/.test(s.body));
});

test("a live pack leads with what is left and says how it is shared", () => {
  const s = packStatement(DASH, NOW);
  assert.match(s.headline, /380 GB left in the shared pack/);
  assert.match(s.body, /first past their own Flow draws first/);
});

test("NO PACK says so, rather than showing a confident zero", () => {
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
  assert.match(s.body, /Top one up below/);
});

test("a REAL pack with no runway set is not described as no pack at all", () => {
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
  const s = packStatement(
    { ...DASH, pack_available_gb: 0, pack_expires_at: "2026-05-03T00:00:00Z" },
    NOW,
  );
  assert.match(s.headline, /ran out on 2026-05-03/);
  assert.match(s.body, /no longer funding overflow/);
  assert.ok(
    !/their own 200 GB each/.test(s.body),
    "a lapsed pack still tells the school every photographer has 200 GB of their own",
  );
});

test("a SPENT but live pack is a different sentence from a lapsed one", () => {
  const s = packStatement({ ...DASH, pack_available_gb: 0 }, NOW);
  assert.match(s.headline, /spent/);
  assert.ok(!/ran out on/.test(s.headline), "a spent pack was described as an expired one");
  assert.match(s.body, /seats still carry 200 GB each/);
});

test("with no clock supplied, an expiry date is not guessed at", () => {
  const s = packStatement({ ...DASH, pack_expires_at: "2020-01-01T00:00:00Z" }, null);
  assert.ok(!/ran out on/.test(s.headline));
});
