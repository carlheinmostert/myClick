// A58 — THE PROOF-OF-CONCEPT DEADLINE ON THE LICENCES PAGE.
//
// The school sees its deadline and cannot move it, so the whole of this surface is a
// read and a block of prose. What is worth testing is therefore not a control but the
// four things prose gets wrong:
//
//   1. IT SAYS THE WRONG THING WHEN THE READ FAILED. A block that guessed "you are not
//      being charged yet" from a null would be reassuring somebody about money on
//      evidence it does not have.
//   2. IT OFFERS A CONTROL. There is none, and there must be none: the write is
//      granted to nobody, so a button would be a promise the server refuses.
//   3. IT COLLAPSES sent INTO delivered. Only delivery lets a school be charged, and a
//      page that used one word for both would hide the distinction the invoice turns on.
//   4. IT ESCAPES NOTHING. billing_email and the addresses on the notice rows are
//      attacker-influencable text arriving from the server.

import { test } from "node:test";
import assert from "node:assert/strict";
import { renderBillingTerms, renderLicences, daysWord } from "../../web/console/views.js";
import { makeApi } from "../../web/console/api.js";

function fakeClient(response) {
  const calls = [];
  return {
    calls,
    rpc(name, args) {
      calls.push({ name, args });
      return Promise.resolve(response);
    },
  };
}

// The ordinary Organisation: billable, no arrangement, both warnings absent. Every
// fixture below is this with a few keys changed, so a test names only what it is about.
const PAYING = {
  organisation_id: "org-1",
  billing_email: "bursar@pinelands.test",
  billing_exempt: false,
  billing_starts_on: null,
  days_until_billing_starts: null,
  thirty_day_warning_state: "not-raised",
  thirty_day_warning_sent_at: null,
  thirty_day_warning_sent_to: null,
  seven_day_warning_state: "not-raised",
  seven_day_warning_sent_at: null,
  seven_day_warning_sent_to: null,
  billing_start_held: false,
  billing_start_hold_reason: null,
};

const POC = {
  ...PAYING,
  billing_exempt: true,
  billing_starts_on: "2026-10-01",
  days_until_billing_starts: 42,
};

// ---------------------------------------------------------------------------
// The read
// ---------------------------------------------------------------------------

test("getOrganisationBillingTerms names p_organisation_id and demands exactly one row", async () => {
  const client = fakeClient({ data: [POC], error: null });
  const row = await makeApi(client).getOrganisationBillingTerms("org-1");
  assert.deepEqual(client.calls, [
    { name: "get_organisation_billing_terms", args: { p_organisation_id: "org-1" } },
  ]);
  assert.equal(row.billing_starts_on, "2026-10-01");
});

test("ZERO TERMS ROWS IS A FAULT, NOT AN ORGANISATION ON NO ARRANGEMENT", async () => {
  // get_organisation_billing_terms returns one row for an admin of an active
  // Organisation INCLUDING the ordinary billable one. An empty result therefore means
  // the gate refused or the read broke, and treating it as "no proof of concept" would
  // silently tell a school on a free trial that it is being charged.
  const client = fakeClient({ data: [], error: null });
  await assert.rejects(
    () => makeApi(client).getOrganisationBillingTerms("org-1"),
    /must return exactly one row, got 0/,
  );
});

// ---------------------------------------------------------------------------
// What the block says
// ---------------------------------------------------------------------------

test("a failed read renders NOTHING, never a reassuring sentence about money", () => {
  assert.equal(renderBillingTerms(null), "");
  assert.equal(renderBillingTerms(undefined), "");
});

test("an ordinary paying Organisation gets no block at all", () => {
  assert.equal(renderBillingTerms(PAYING), "");
});

test("a proof of concept says it is not being charged, when that changes, and who set it", () => {
  const html = renderBillingTerms(POC);
  assert.match(html, /You are not being charged yet/);
  assert.match(html, /Billing starts on 2026-10-01/);
  assert.match(html, /in 42 days/);
  assert.match(html, /cannot be changed from this console/);
});

test("THE BLOCK OFFERS NO CONTROL, because the write is granted to nobody", () => {
  // A date the school could press on would be a promise set_organisation_billing_terms
  // refuses; the refusal would arrive as an error on a page about their own money.
  for (const fixture of [
    POC,
    { ...POC, billing_start_held: true, seven_day_warning_state: "bounced" },
    { ...PAYING, billing_starts_on: "2026-04-01" },
  ]) {
    const html = renderBillingTerms(fixture);
    assert.ok(!/<button/.test(html), `the block rendered a control: ${html}`);
    assert.ok(!/data-act=/.test(html), `the block rendered an action hook: ${html}`);
    assert.ok(!/<input/.test(html), `the block rendered a field: ${html}`);
  }
});

test("before any warning goes out the block says where we WILL write", () => {
  const html = renderBillingTerms(POC);
  assert.match(html, /We will write to bursar@pinelands.test thirty days before/);
});

test("the seven-day warning is what gets reported once it exists, because it is what decides", () => {
  const html = renderBillingTerms({
    ...POC,
    days_until_billing_starts: 5,
    thirty_day_warning_state: "delivered",
    thirty_day_warning_sent_to: "old@pinelands.test",
    seven_day_warning_state: "sent",
    seven_day_warning_sent_to: "bursar@pinelands.test",
  });
  assert.match(html, /Our seven-day reminder to bursar@pinelands.test has been sent/);
  assert.ok(!/thirty-day reminder/.test(html), "the superseded warning should not be reported");
});

test("SENT AND DELIVERED ARE DIFFERENT WORDS, because only one of them lets a school be charged", () => {
  const sent = renderBillingTerms({ ...POC, seven_day_warning_state: "sent" });
  const delivered = renderBillingTerms({ ...POC, seven_day_warning_state: "delivered" });
  assert.match(sent, /has been sent/);
  assert.match(delivered, /reached you/);
  assert.notEqual(sent, delivered);
});

test("a held billing start names the address and says nothing is being charged meanwhile", () => {
  const html = renderBillingTerms({
    ...POC,
    days_until_billing_starts: -2,
    billing_start_held: true,
    seven_day_warning_state: "bounced",
    seven_day_warning_sent_to: "gone@pinelands.test",
    billing_start_hold_reason: "the seven-day warning bounced",
  });
  assert.match(html, /we have held it/);
  assert.match(html, /came back undelivered/);
  assert.match(html, /gone@pinelands.test/);
  assert.match(html, /Nothing is being charged while we cannot reach you/);
  // A negative countdown is never printed. "in -2 days" is not a sentence.
  assert.ok(!/-2/.test(html), `a passed deadline must not print a countdown: ${html}`);
});

test("a converted proof of concept is one quiet line, not a tinted block", () => {
  const html = renderBillingTerms({ ...PAYING, billing_starts_on: "2026-04-01" });
  assert.match(html, /class="status-line"/);
  assert.match(html, /Your proof of concept ended on 2026-04-01/);
  assert.ok(!/minted/.test(html), "history does not need an attention block");
});

test("an exemption with no end says so rather than inventing a date", () => {
  const html = renderBillingTerms({ ...POC, billing_starts_on: null, days_until_billing_starts: null });
  assert.match(html, /There is no date on which that changes/);
  assert.ok(!/cannot be changed from this console/.test(html), "there is no date to be unable to change");
});

test("NOTHING IS PROMISED THAT HAS NO DATE BEHIND IT, on an exemption with no end", () => {
  // Two sentences that only make sense against a deadline, and neither may appear
  // without one. "You are not being charged YET" promises a change that is not coming,
  // and "we will write thirty days before" names no event at all -- one clause above a
  // sentence that flatly contradicts the first.
  const html = renderBillingTerms({ ...POC, billing_starts_on: null, days_until_billing_starts: null });
  assert.match(html, /You are not being charged\./);
  assert.ok(!/charged yet/.test(html), `"yet" promises a change that is not coming: ${html}`);
  assert.ok(!/thirty days before/.test(html), `before what? ${html}`);
  assert.ok(!/from that date/.test(html), `there is no "that date": ${html}`);
  assert.match(html, /What follows is what you would pay\./);
});

test("a warning state the console has never heard of prints the state, it does not vanish", () => {
  // No silent fallbacks. An unknown vocabulary word means the server grew a state this
  // page does not know, and printing it is what makes that visible instead of leaving a
  // sentence that stops mid-air.
  const html = renderBillingTerms({ ...POC, seven_day_warning_state: "quarantined" });
  assert.match(html, /is in state quarantined/);
});

test("every address on the block is escaped, on both the ordinary and the held path", () => {
  const hostile = '"><img src=x onerror=alert(1)>@evil.test';
  for (const fixture of [
    { ...POC, billing_email: hostile },
    {
      ...POC,
      billing_start_held: true,
      seven_day_warning_state: "bounced",
      seven_day_warning_sent_to: hostile,
    },
  ]) {
    const html = renderBillingTerms(fixture);
    assert.ok(!html.includes("<img"), `unescaped markup reached the page: ${html}`);
    assert.match(html, /&lt;img/);
  }
});

test("daysWord uses words where a number would read badly, and nothing once the date has passed", () => {
  assert.equal(daysWord(42), "in 42 days");
  assert.equal(daysWord(1), "tomorrow");
  assert.equal(daysWord(0), "today");
  assert.equal(daysWord(-1), "");
  assert.equal(daysWord(null), "");
  assert.equal(daysWord("nonsense"), "");
});

// ---------------------------------------------------------------------------
// Where it sits on the page
// ---------------------------------------------------------------------------

test("THE DEADLINE IS ABOVE EVERY FIGURE, because it changes what all of them mean", () => {
  const html = renderLicences({ dash: null, billing: null, terms: POC });
  const poc = html.indexOf("You are not being charged yet");
  assert.ok(poc >= 0, "the block did not render");
  assert.ok(poc < 40, `the deadline must lead the page, found at ${poc}`);
});

test("a failed MONEY read still shows the deadline, because they are two reads", () => {
  // The money and the terms are separate RPCs and separate failures. A school on a
  // proof of concept whose billing read broke is still not being charged, and the page
  // can still say so honestly.
  const html = renderLicences({ dash: null, billing: null, terms: POC });
  assert.match(html, /You are not being charged yet/);
});

test("no terms and no billing renders the page it always did", () => {
  const html = renderLicences({ dash: null, billing: null, terms: null });
  assert.ok(!/not being charged/.test(html), "a null read must not speak");
});
