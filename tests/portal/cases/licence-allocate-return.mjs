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

  // A35: the licence column is TWO TOGGLE BUTTONS -- Streaming and Photographer --
  // and there is no None. Same two acts and the same data-act values; what changed is
  // that the control is a `<button aria-pressed>` rather than a radio, and which seat
  // a row holds is read off aria-pressed rather than off `checked`. Own row is
  // labelled "You"; every toggle carries data-account and data-product.
  //
  // `.click()` RATHER THAN `.check()`, and it is not a rename. `.check()` is
  // Playwright's radio/checkbox affordance and has nothing to act on here. More to the
  // point, the two presses below are the SAME BUTTON: taking the seat and handing it
  // back are one control pressed twice, which is exactly the affordance a radio group
  // cannot offer and the reason the radios are gone. A real mouse click is also what
  // carries `isTrusted`, which main.js requires -- a scripted dispatchEvent writes
  // nothing, which is why this case is the only place the whole path is exercised
  // against a real browser.
  const photographer = page.locator(
    `#member-rows button[data-act="licence"][data-account="${session.userId}"][data-product="photographer"]`,
  );
  const pressedIs = (value) =>
    page.waitForFunction(
      ({ accountId, want }) => {
        const button = document.querySelector(
          `#member-rows button[data-act="licence"][data-account="${accountId}"][data-product="photographer"]`,
        );
        return Boolean(button && button.getAttribute("aria-pressed") === want);
      },
      { accountId: session.userId, want: value },
      { timeout: 20_000 },
    );

  await photographer.click();

  // Confirm dialog (may warn about Apple streaming).
  await page.locator('#confirm-dialog button[value="confirm"]').click();
  await pressedIs("true");

  // Take it back by pressing the seat they now hold. Releasing IS the second press of
  // the same button -- there is no None to reach for.
  await photographer.click();
  await page.locator('#confirm-dialog button[value="confirm"]').click();
  await pressedIs("false");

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
