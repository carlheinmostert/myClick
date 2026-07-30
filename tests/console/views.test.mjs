import { test } from "node:test";
import assert from "node:assert/strict";
import {
  escapeHtml,
  renderOrganisationList,
  renderSeatRows,
  renderFlowGauge,
  renderNotice,
} from "../../web/console/views.js";

test("escapeHtml neutralises the five dangerous characters", () => {
  assert.equal(escapeHtml(`<script>&"'`), "&lt;script&gt;&amp;&quot;&#39;");
});

test("escapeHtml renders null and undefined as empty, not as the words", () => {
  assert.equal(escapeHtml(null), "");
  assert.equal(escapeHtml(undefined), "");
});

test("escapeHtml escapes the ampersand first, so entities are not double-broken", () => {
  assert.equal(escapeHtml("&lt;"), "&amp;lt;");
});

test("an Organisation name containing markup is escaped, not executed", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "<img src=x onerror=alert(1)>", role: "admin", member_count: 3 },
  ]);
  assert.ok(!html.includes("<img"), "raw markup reached the output");
  assert.ok(html.includes("&lt;img"));
});

test("an Organisation id containing a quote cannot break out of the attribute", () => {
  const html = renderOrganisationList([
    { organisation_id: `o1" onclick="alert(1)`, name: "X", role: "admin", member_count: 1 },
  ]);
  assert.ok(!html.includes(`onclick="alert(1)"`), "attribute injection succeeded");
  assert.ok(html.includes("&quot;"));
});

test("the Organisation list shows the member count, the role and the id", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield Preparatory", role: "admin", member_count: 84 },
  ]);
  assert.ok(html.includes("Greenfield Preparatory"));
  assert.ok(html.includes("84"));
  assert.ok(html.includes("admin"));
  assert.ok(html.includes('data-organisation-id="o1"'));
});

test("an unassigned seat reads as spare rather than showing an empty cell", () => {
  const html = renderSeatRows([
    { licence_id: "l1", product: "photographer", assignee_id: null },
    { licence_id: "l2", product: "streaming", assignee_id: "acc-9" },
  ]);
  assert.ok(html.includes("Spare"));
  assert.ok(html.includes("acc-9"));
  assert.ok(html.includes("Photographer"));
  assert.ok(html.includes("Streaming"));
});

test("the signed-in person's own seat reads as You, not as a raw id", () => {
  const html = renderSeatRows(
    [
      { licence_id: "l1", product: "photographer", assignee_id: "acc-me" },
      { licence_id: "l2", product: "photographer", assignee_id: "acc-other" },
      { licence_id: "l3", product: "streaming", assignee_id: null },
    ],
    "acc-me",
  );
  assert.ok(html.includes("You"), "the caller's own row must read You");
  assert.ok(!html.includes("acc-me"), "the caller's own id must not be rendered");
  assert.ok(html.includes("acc-other"), "somebody else's id is still shown, unchanged");
  assert.ok(html.includes("Spare"));
});

test("with no viewer id nothing is mistakenly labelled You", () => {
  const html = renderSeatRows([{ licence_id: "l1", product: "photographer", assignee_id: "acc-me" }]);
  assert.ok(!html.includes(">You<"), "a missing viewer id must not match an assignee");
  assert.ok(html.includes("acc-me"));
});

test("a null assignee never matches a null viewer id", () => {
  // The trap: if both are null, a loose equality check labels an EMPTY seat "You".
  const html = renderSeatRows([{ licence_id: "l1", product: "streaming", assignee_id: null }], null);
  assert.ok(html.includes("Spare"), "an unassigned seat must stay Spare");
  assert.ok(!html.includes(">You<"));
});

test("an unknown product label passes through rather than rendering blank", () => {
  const html = renderSeatRows([{ licence_id: "l1", product: "future_product", assignee_id: null }]);
  assert.ok(html.includes("future_product"));
});

test("the Flow gauge leads with what remains", () => {
  const html = renderFlowGauge({
    allowance_gb: 200,
    consumed_gb: 47.3,
    remaining_gb: 152.7,
    state: "ok",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(html.includes("152.7"));
  assert.ok(html.includes("200"));
  assert.ok(html.indexOf("152.7") < html.indexOf("47.3"), "remaining must lead");
});

test("the gauge bar is clamped between 0 and 100 percent", () => {
  const over = renderFlowGauge({
    allowance_gb: 100,
    consumed_gb: 250,
    remaining_gb: 0,
    state: "paused",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(over.includes("width: 100%"), "bar overflowed its track");
});

test("a zero allowance does not divide by zero -- it is a real state before any seat is handed out", () => {
  const zero = renderFlowGauge({
    allowance_gb: 0,
    consumed_gb: 0,
    remaining_gb: 0,
    state: "ok",
    period_start: "2026-07-01",
    period_end: "2026-08-01",
  });
  assert.ok(zero.includes("width: 0%"), "a zero allowance must not put NaN in a style attribute");
  assert.ok(!zero.includes("NaN"));
});

test("a notice escapes its own content", () => {
  const html = renderNotice({ title: "<b>x</b>", body: "plain" });
  assert.ok(!html.includes("<b>x</b>"));
  assert.ok(html.includes("&lt;b&gt;"));
});

test("a notice carries the mark the treatment depends on", () => {
  const html = renderNotice({ title: "t", body: "b" });
  assert.ok(html.includes('class="mark"'));
  assert.ok(html.includes('class="notice"'));
});
