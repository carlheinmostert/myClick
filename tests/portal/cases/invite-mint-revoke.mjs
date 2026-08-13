// Case: Members room → Create invitations modal → mint → cancel → assert DB.

export const name = "invite-mint-revoke";

export async function run({ page, signIn, ensureOrg, adminEmail, baseUrl, userRpc }) {
  const session = await signIn(page, { email: adminEmail, baseUrl });
  const organisationId = await ensureOrg(page, session.accessToken);

  await page.locator('.nav-card[data-room="members"]').click();
  await page.waitForFunction(() => {
    const room = document.getElementById("members-room");
    return room && !room.hidden;
  });

  await page.locator("#open-invite-modal").click();
  await page.waitForFunction(() => document.getElementById("invite-dialog")?.open);

  // Members only — no role picker control in the modal.
  const roleSelects = await page.locator("#invite-dialog select").count();
  if (roleSelects !== 0) {
    throw new Error(`${name}: invite modal must not contain a <select> (role picker)`);
  }

  // Unique per run so a prior cancelled row for the same address cannot satisfy
  // the wait (reset revokes live invites but leaves cancelled history visible).
  const invitee = `a19-invitee-${Date.now()}@example.test`;

  await page.locator("#invite-addresses").fill(invitee);
  await page.locator("#invite-button").click();

  await page.waitForFunction(
    (address) => {
      const rows = [...document.querySelectorAll("#member-rows tr")];
      return rows.some((r) => {
        const text = (r.innerText || "").toLowerCase();
        return text.includes(address.toLowerCase()) && /awaiting email verification/i.test(text);
      });
    },
    invitee,
    { timeout: 20_000 },
  );

  const standing = await page.evaluate((address) => {
    const rows = [...document.querySelectorAll("#member-rows tr")];
    const row = rows.find((r) => {
      const text = (r.innerText || "").toLowerCase();
      return text.includes(address.toLowerCase()) && /awaiting email verification/i.test(text);
    });
    return row ? row.innerText : "";
  }, invitee);
  if (!/awaiting email verification/i.test(standing)) {
    throw new Error(`${name}: invited row standing not "Awaiting email verification"; got: ${standing}`);
  }

  // Mint leaves the invite dialog open; it intercepts clicks on the row Cancel.
  await page.evaluate(() => {
    const dialog = document.getElementById("invite-dialog");
    if (dialog?.open) dialog.close();
  });
  await page.waitForFunction(() => !document.getElementById("invite-dialog")?.open);

  // Cancel from the live invite row (not a leftover cancelled one).
  await page
    .locator("#member-rows tr")
    .filter({ hasText: invitee })
    .filter({ hasText: /awaiting email verification/i })
    .locator('button[data-act="cancel-invitation"]')
    .click();
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (address) => {
      const rows = [...document.querySelectorAll("#member-rows tr")];
      const row = rows.find((r) => (r.innerText || "").toLowerCase().includes(address.toLowerCase()));
      return row && /cancelled/i.test(row.innerText);
    },
    invitee,
    { timeout: 20_000 },
  );

  const memberRows = await userRpc(
    session.accessToken,
    "list_organisation_member_rows",
    { p_organisation_id: organisationId },
    "members",
  );
  const inviteRow = (memberRows || []).find(
    (r) => r.address && String(r.address).toLowerCase() === invitee.toLowerCase(),
  );
  if (!inviteRow) {
    throw new Error(`${name}: DB has no member row for ${invitee}`);
  }
  if (inviteRow.member_status !== "invitation_cancelled") {
    throw new Error(
      `${name}: expected member_status invitation_cancelled, got ${inviteRow.member_status}`,
    );
  }

  return { organisationId, invitee };
}
