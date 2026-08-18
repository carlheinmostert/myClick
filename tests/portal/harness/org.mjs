// Ensure the harness owns a flagged test Organisation and reset it to baseline.

import { markTestOrganisation, resetTestOrganisation, userRpc } from "./db.mjs";
import { stagingConfig } from "./env.mjs";

export async function ensureTestOrganisation(page, accessToken) {
  const { orgName } = stagingConfig();

  let orgs = await userRpc(accessToken, "list_my_organisations", {}, "list");
  if (!Array.isArray(orgs)) orgs = [];

  let row = orgs.find((o) => o.name === orgName);
  if (!row) {
    // Resend's sandbox rather than a reserved TLD, for the reason set out at the
    // invitee address in cases/invite-mint-revoke.mjs. Nothing mails the billing
    // address today -- no edge function reads billing_email -- but "nothing mails it
    // yet" is the assumption that put the invitee address on the bounce list, and the
    // rig should not be seeding a reserved-name address into the staging database for a
    // future lane to pick up.
    const billing = `delivered+billing-a19@resend.dev`;
    const orgId = await userRpc(
      accessToken,
      "create_organisation",
      { p_name: orgName, p_billing_email: billing },
      "create",
    );
    if (!orgId) throw new Error("portal-e2e: create_organisation returned no id");
    await markTestOrganisation(orgId);
    orgs = await userRpc(accessToken, "list_my_organisations", {}, "list-after-create");
    row = (orgs || []).find((o) => o.organisation_id === orgId || o.name === orgName);
  } else {
    await markTestOrganisation(row.organisation_id);
  }

  if (!row?.organisation_id) {
    throw new Error(`portal-e2e: could not resolve test Organisation "${orgName}"`);
  }

  await resetTestOrganisation(row.organisation_id);

  // Re-run the console router: create/reset happened out of band, so the screen
  // may still be the join/picker from the previous afterSignIn.
  await page.evaluate(async () => {
    if (typeof globalThis.__MYCLICK_PORTAL_TEST__?.refreshRoute !== "function") {
      throw new Error("portal-e2e: refreshRoute hook missing");
    }
    await globalThis.__MYCLICK_PORTAL_TEST__.refreshRoute();
  });

  const onOrg = await page.evaluate(() => {
    const org = document.getElementById("screen-org");
    return org && !org.hidden;
  });
  if (!onOrg) {
    // Multi-org accounts land on the picker. The click handler fires
    // openOrganisation without awaiting it on the page side, so we must wait
    // for the overview paint — not merely admin-region unhidden (that flips
    // before dashboard reload finishes).
    await page.evaluate((orgId) => {
      const btn = document.querySelector(`[data-organisation-id="${orgId}"]`);
      if (!btn) throw new Error(`portal-e2e: org list has no entry for ${orgId}`);
      btn.click();
    }, row.organisation_id);
  }

  await page.waitForFunction(
    () => {
      const admin = document.getElementById("admin-region");
      const cards = document.querySelectorAll("#overview-region .nav-card");
      return admin && !admin.hidden && cards.length >= 3;
    },
    { timeout: 20_000 },
  );

  return row.organisation_id;
}
