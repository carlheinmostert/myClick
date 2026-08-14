// THE ORGANISATION SCREEN SAYS TWO THINGS TO NON-ADMINS, AND BOTH MUST STAY TRUE.
//
//   main.js MEMBER_STATE:   "there is nothing here for you to manage"
//   main.js INACTIVE_STATE: "The controls are hidden rather than shown broken"
//
// Both are unqualified claims about what a plain member, and an admin of a
// suspended Organisation, can see and press. They were false for the length of one
// branch: a block of address controls was placed OUTSIDE #admin-region so an
// ordinary member could reach it, and neither string was updated. The screen then
// told a member there was nothing to manage while offering them two buttons, and
// told a suspended Organisation's admin the controls were hidden while showing
// them two.
//
// So this file guards the STRUCTURE the copy describes, not the copy itself: on
// #screen-org, every control lives inside #admin-region, and the handful of
// containers outside it are an enumerated list. Adding a new one is then a
// deliberate act that fails here and sends you back to re-read the two strings.
//
// It reads the shipped files rather than a fixture, because the claim is about
// what deploys.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const html = readFileSync(
  fileURLToPath(new URL("../../web/console/index.html", import.meta.url)),
  "utf8",
);
const mainJs = readFileSync(
  fileURLToPath(new URL("../../web/console/main.js", import.meta.url)),
  "utf8",
);

// The Organisation screen, from its own <section> to the end of the wrap. Sliced
// rather than parsed: there is no DOM here, and an indexOf pair is honest about
// being a text operation where a regex would pretend otherwise.
function sliceBetween(source, startMarker, endMarker) {
  const start = source.indexOf(startMarker);
  assert.notEqual(start, -1, `could not find ${startMarker} -- this test is now measuring nothing`);
  const end = source.indexOf(endMarker, start);
  assert.notEqual(end, -1, `could not find ${endMarker} after ${startMarker}`);
  return source.slice(start, end);
}

const screenOrg = sliceBetween(html, `<section id="screen-org"`, "</section>");
const ADMIN_OPEN = `<div id="admin-region"`;
const adminStart = screenOrg.indexOf(ADMIN_OPEN);
assert.notEqual(adminStart, -1, "#admin-region is not on #screen-org -- this test is measuring nothing");
// #admin-region runs to the end of the section, so the slice is the tail. Taking
// it that way rather than hunting a closing tag means a nesting change cannot
// silently shrink the region this test believes it is checking.
const adminRegion = screenOrg.slice(adminStart);

const CONTROL = /<(button|select|input|textarea)\b/gi;

test("every control on the Organisation screen is inside the admin region", () => {
  const all = screenOrg.match(CONTROL) ?? [];
  const admin = adminRegion.match(CONTROL) ?? [];
  assert.ok(all.length > 0, "no controls found at all -- the slice is wrong, not the page");
  assert.equal(
    all.length,
    admin.length,
    `${all.length - admin.length} control(s) on #screen-org sit outside #admin-region. ` +
      "A plain member is told there is nothing here for them to manage, and an admin of a " +
      "suspended Organisation is told the controls are hidden. Move it inside, or change both " +
      "strings in main.js and this test with it.",
  );
});

// The second half of the same guard. A container placed outside #admin-region can
// be filled with controls at runtime, which is exactly how the address block got
// in, so the containers themselves are enumerated.
//
// org-name / org-role take textContent in paintHeader. org-crumb is the quiet
// breadcrumb (overview meta / room path). org-state takes renderNotice output.
// None of them ever receives a write control.
const ALLOWED_OUTSIDE_ADMIN = ["org-name", "org-role", "org-crumb", "org-state"];

test("the containers outside the admin region are an enumerated list", () => {
  const outside = screenOrg.slice(0, screenOrg.indexOf(`<div id="admin-region"`));
  const ids = [...outside.matchAll(/\bid="([^"]+)"/g)]
    .map((m) => m[1])
    .filter((id) => id !== "screen-org");
  assert.deepEqual(
    ids,
    ALLOWED_OUTSIDE_ADMIN,
    "a container appeared on #screen-org outside #admin-region. Everything there is visible to a " +
      "plain member and to an admin of a suspended Organisation, both of whom are told in copy " +
      "that there is nothing there. Re-read MEMBER_STATE and INACTIVE_STATE in main.js before " +
      "adding to this list.",
  );
});

test("the two strings this file exists to protect are still the ones on the screen", () => {
  // If somebody rewrites the copy, the guard above may no longer be guarding what
  // they now claim. Pinning the load-bearing clause makes that a visible edit.
  assert.match(mainJs, /there is nothing here for you to manage/);
  assert.match(mainJs, /The controls are hidden rather than shown broken/);
});
