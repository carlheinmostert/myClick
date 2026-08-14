// Case: allocate a Photographer seat to the admin self (if spare seats exist),
// then take it back to None. Skips loud when the Organisation has zero spare
// photographer seats (seat minting is out of band / sync_organisation_subscription).

export const name = "licence-allocate-return";

export async function run({ page, signIn, ensureOrg, adminEmail, baseUrl, userRpc }) {
  const session = await signIn(page, { email: adminEmail, baseUrl });
  const organisationId = await ensureOrg(page, session.accessToken);

  const dashRows = await userRpc(
    session.accessToken,
    "get_organisation_dashboard",
    { p_organisation_id: organisationId },
    "dashboard",
  );
  const dash = dashRows?.[0];
  const spare =
    Number(dash?.photographer_seats_owned ?? 0) -
    Number(dash?.photographer_seats_assigned ?? 0) -
    Number(dash?.photographer_seats_held ?? 0);

  if (spare < 1) {
    // Fail loud with a skip sentence the runner understands — do not pretend
    // allocate worked. Operator must sync seats onto the test org once.
    throw new Error(
      `${name}: SKIP_NO_SEATS — test Organisation has no spare photographer seats ` +
        `(owned=${dash?.photographer_seats_owned} assigned=${dash?.photographer_seats_assigned} ` +
        `held=${dash?.photographer_seats_held}). Mint seats via sync_organisation_subscription ` +
        `against the staging test org, then re-run.`,
    );
  }

  // THE SEAT THIS CASE IS ABOUT TO ALLOCATE HAS TO BE ALLOCATABLE, and until this
  // existed nothing said so. assign_licence refuses a second photographer seat for
  // one account "whoever is paying for them" -- ACROSS Organisations -- and
  // reset_test_organisation only unassigns seats in THIS one. So a photographer seat
  // left on this account anywhere else makes the allocate below fail with a server
  // sentence about state, thirty seconds later, in a click timeout that names a
  // dialog and not the reason.
  //
  // It reads every Organisation the account is in, which is the same scope the
  // server's refusal has.
  const otherOrgs = (await userRpc(session.accessToken, "list_my_organisations", {}, "orgs")) || [];
  const held = [];
  for (const org of otherOrgs) {
    const rows =
      (await userRpc(
        session.accessToken,
        "list_organisation_member_rows",
        { p_organisation_id: org.organisation_id },
        `rows-${org.organisation_id}`,
      )) || [];
    for (const r of rows) {
      if (r.account_id === session.userId && r.licence_product) {
        held.push(`${org.name}(${org.organisation_id}): ${r.licence_product}`);
      }
    }
  }
  //
  // A SEAT IN ANOTHER ORGANISATION IS A SKIP, NOT A FAILURE, for the same reason the
  // no-spare-seats branch above is: it is a condition this case cannot fix and must
  // not paper over. Clearing it would mean this test writing to an Organisation it
  // was never pointed at, on shared staging, which is a worse thing than a skip. The
  // sentence names the Organisation and the product so the operator can clear it in
  // one look, and the run stays honest about not having exercised the path.
  if (held.some((h) => h.endsWith("photographer"))) {
    throw new Error(
      `${name}: SKIP_HELD_ELSEWHERE - this account already holds a photographer seat, ` +
        `so the allocate below cannot succeed: assign_licence refuses a second one ` +
        `whoever is paying for it. Held now: ${held.join("; ")}. ` +
        `reset_test_organisation only clears seats in the test Organisation, so take ` +
        `this one back by hand (or from that Organisation's own console) and re-run.`,
    );
  }

  await page.locator('.nav-card[data-room="members"]').click();
  await page.waitForFunction(() => {
    const room = document.getElementById("members-room");
    return room && !room.hidden;
  });

  // A33: the licence column is a three-state RADIO PANEL, not a <select>. Same two
  // acts, same data-act values -- the option is CHECKED rather than selected, and
  // which one is showing is read off `checked` rather than off `value`. Own row is
  // labelled "You"; every radio carries data-account.
  //
  // A34: THE WRITE IS NO LONGER ON `change`. A radio group fires change on every
  // arrow key, so the panel commits on a real press instead. `.check()` is what
  // makes this case still drive it: Playwright performs an actual mouse click, which
  // carries the click count a keyboard-synthesised one does not. Setting `checked`
  // from script, or dispatching a change, would write nothing at all now -- which is
  // the point, and is why this case is the only place the whole path is exercised
  // against a real browser.
  const option = (value) =>
    page.locator(
      `#member-rows input[data-act="licence"][data-account="${session.userId}"][value="${value}"]`,
    );
  await option("photographer").check();

  // Confirm dialog (may warn about Apple streaming).
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (accountId) => {
      const input = document.querySelector(
        `#member-rows input[data-act="licence"][data-account="${accountId}"][value="photographer"]`,
      );
      return Boolean(input && input.checked);
    },
    session.userId,
    { timeout: 20_000 },
  );

  // Take it back. None is the empty value, exactly as it was on the menu.
  await option("").check();
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (accountId) => {
      const input = document.querySelector(
        `#member-rows input[data-act="licence"][data-account="${accountId}"][value=""]`,
      );
      return Boolean(input && input.checked);
    },
    session.userId,
    { timeout: 20_000 },
  );

  const memberRows = await userRpc(
    session.accessToken,
    "list_organisation_member_rows",
    { p_organisation_id: organisationId },
    "members-after",
  );
  const self = (memberRows || []).find((r) => r.account_id === session.userId);
  if (self?.licence_product) {
    throw new Error(
      `${name}: expected no licence after return; got product=${self.licence_product}`,
    );
  }

  return { organisationId };
}
