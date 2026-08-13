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

  await page.locator('.nav-card[data-room="members"]').click();
  await page.waitForFunction(() => {
    const room = document.getElementById("members-room");
    return room && !room.hidden;
  });

  // Own row is labelled "You"; the select carries data-account=<viewer id>.
  const licenceSelect = page.locator(
    `#member-rows select[data-act="licence"][data-account="${session.userId}"]`,
  );
  await licenceSelect.selectOption("photographer");

  // Confirm dialog (may warn about Apple streaming).
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (accountId) => {
      const select = document.querySelector(
        `#member-rows select[data-act="licence"][data-account="${accountId}"]`,
      );
      return select && select.value === "photographer";
    },
    session.userId,
    { timeout: 20_000 },
  );

  // Take it back.
  await licenceSelect.selectOption("");
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (accountId) => {
      const select = document.querySelector(
        `#member-rows select[data-act="licence"][data-account="${accountId}"]`,
      );
      return select && select.value === "";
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
