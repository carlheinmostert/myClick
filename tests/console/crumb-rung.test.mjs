// THE RUNG THAT LEADS OUT OF AN ORGANISATION (A65).
//
// Going into an Organisation stranded you there. The console has three rooms, an
// Organisation picker and a join screen, and until this change nothing on any room
// -- nor on the plain member's screen, which has no rooms at all -- led back to the
// list of Organisations you are in. The crumb gained a first rung.
//
// THE PROPERTY THIS FILE EXISTS TO PIN IS THAT THE RUNG IS UNCONDITIONAL. It was
// decided that way rather than being made to appear only for somebody who
// administers more than one Organisation: a control that shows up on your second
// Organisation and not your first is a control nobody learns is there. renderOrgCrumb
// is therefore not told the count at all, and the cases below are written so that a
// later "only when it is useful" tightening cannot pass them.
//
// This file is about the STRING. main-crumb-picker.test.mjs drives the real main.js
// and is about where the rung goes.

import { test } from "node:test";
import assert from "node:assert/strict";
import { renderOrgCrumb } from "../../web/console/views.js";

const ROOMS = ["licenses", "members", "audit"];

test("the overview crumb leads with the way out, then names the Organisation", () => {
  const html = renderOrgCrumb({
    orgName: "Greenfield Preparatory",
    room: "overview",
    memberCount: 12,
    seatCount: 48,
  });
  assert.match(
    html,
    /<button type="button" class="crumb-link" data-act="back-picker">Your Organisations<\/button>/,
    "the overview has no way back to the list of Organisations",
  );
  assert.match(html, /<span class="here">Greenfield Preparatory<\/span>/);
  // The rung comes FIRST. A breadcrumb whose rungs are out of order is not a
  // breadcrumb, it is two links.
  assert.ok(
    html.indexOf("back-picker") < html.indexOf("Greenfield Preparatory"),
    "the way out was rendered after the Organisation it leads out of",
  );
});

test("an absent room is the overview, and still carries the rung", () => {
  // paintCrumb passes whatever adminRoom holds, and the default is overview. An
  // undefined room must not fall through into a crumb with no way out.
  for (const room of [undefined, null, ""]) {
    assert.match(renderOrgCrumb({ orgName: "Greenfield", room }), /data-act="back-picker"/);
  }
});

test("EVERY ROOM CARRIES THE RUNG, and the room is still the last thing on the line", () => {
  const labels = { licenses: "Licenses", members: "Members", audit: "Audit log" };
  for (const room of ROOMS) {
    const html = renderOrgCrumb({ orgName: "Greenfield Preparatory", room });
    assert.match(html, /data-act="back-picker">Your Organisations</, `${room} has no way out`);
    assert.match(html, /data-act="back-overview">Greenfield Preparatory</, `${room} lost its overview rung`);
    assert.match(html, new RegExp(`<span class="here">${labels[room]}</span>$`), `${room} is not the last rung`);
    assert.ok(
      html.indexOf("back-picker") < html.indexOf("back-overview"),
      `${room}: the rungs are in the wrong order`,
    );
  }
});

test("THE RUNG IS NOT DECIDED FROM HOW MANY ORGANISATIONS THE READER IS IN", () => {
  // The whole decision, stated as a test rather than as a comment. renderOrgCrumb
  // takes no count, so the only way to make the rung conditional is to start passing
  // one -- and this is what fails when somebody does.
  const shapes = [
    { orgName: "Greenfield", room: "overview" },
    { orgName: "Greenfield", room: "members" },
    // Fields it does not read, offered anyway. A renderer that started honouring one
    // of these would be reintroducing the condition.
    { orgName: "Greenfield", room: "overview", organisationCount: 1, only: true },
    { orgName: "Greenfield", room: "members", organisationCount: 1, only: true },
  ];
  for (const shape of shapes) {
    assert.match(
      renderOrgCrumb(shape),
      /data-act="back-picker"/,
      `the way out disappeared for ${JSON.stringify(shape)}`,
    );
  }
});

test("the rung's own words are not the Organisation's, so a name cannot forge one", () => {
  // The label is a literal in the renderer. An Organisation called "Your
  // Organisations" produces a second, escaped rung and never a second button.
  const html = renderOrgCrumb({ orgName: "Your Organisations", room: "members" });
  assert.equal(html.match(/data-act="back-picker"/g).length, 1);
});

test("a hostile Organisation name is still escaped in both rungs", () => {
  const nasty = `<img src=x onerror="alert(1)">`;
  for (const room of ["overview", "members"]) {
    const html = renderOrgCrumb({ orgName: nasty, room });
    assert.ok(!html.includes("<img"), `${room} rendered the name as markup`);
    assert.match(html, /&lt;img/);
  }
});

test("the meta on the overview is unchanged by the new rung", () => {
  // The counts were already there and are not what this change is about; they are
  // pinned so the rung cannot quietly displace them.
  const html = renderOrgCrumb({
    orgName: "Greenfield",
    room: "overview",
    memberCount: 12,
    seatCount: 48,
  });
  assert.match(html, /<span class="meta">· 12 members · 48 seats<\/span>/);

  // And an Organisation whose counts could not be read shows no meta at all rather
  // than "0 members" -- unknown is not zero.
  const unknown = renderOrgCrumb({ orgName: "Greenfield", room: "overview" });
  assert.ok(!unknown.includes("class=\"meta\""));
  assert.match(unknown, /data-act="back-picker"/);
});
