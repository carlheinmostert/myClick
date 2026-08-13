// Case: sign in, open the test Organisation, assert three-card overview.

export const name = "signin-overview";

export async function run({ page, signIn, ensureOrg, adminEmail, baseUrl, userRpc, orgId }) {
  void orgId;
  const session = await signIn(page, { email: adminEmail, baseUrl });
  if (!session.accessToken) {
    throw new Error(`${name}: injectSession returned no accessToken`);
  }

  const organisationId = await ensureOrg(page, session.accessToken);

  // Three cards on the overview (Licenses / Members / Audit log).
  const cards = await page.locator("#overview-region .nav-card").allTextContents();
  const joined = cards.join(" | ");
  for (const label of ["Licenses", "Members", "Audit log"]) {
    if (!joined.includes(label)) {
      throw new Error(`${name}: overview missing "${label}" card; got: ${joined}`);
    }
  }

  // No cohort UI.
  const body = await page.locator("body").innerText();
  if (/cohort join|Create a join link|join link/i.test(body)) {
    throw new Error(`${name}: cohort join-link chrome is still visible`);
  }

  const dash = await userRpc(
    session.accessToken,
    "get_organisation_dashboard",
    { p_organisation_id: organisationId },
    "dashboard",
  );
  if (!Array.isArray(dash) || dash.length !== 1) {
    throw new Error(`${name}: get_organisation_dashboard must return one row`);
  }

  return { organisationId, email: session.email };
}
