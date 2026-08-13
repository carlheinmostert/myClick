// Case: Members room → Create invitations modal → mint → cancel → assert DB.

export const name = "invite-mint-revoke";

const INVITEE = "a19-invitee-noreply@example.test";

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

  await page.locator("#invite-addresses").fill(INVITEE);
  await page.locator("#invite-button").click();

  await page.waitForFunction(
    (address) => {
      const rows = document.getElementById("member-rows");
      return rows && rows.innerText.toLowerCase().includes(address.toLowerCase());
    },
    INVITEE,
    { timeout: 20_000 },
  );

  const standing = await page.evaluate((address) => {
    const rows = [...document.querySelectorAll("#member-rows tr")];
    const row = rows.find((r) => (r.innerText || "").toLowerCase().includes(address.toLowerCase()));
    return row ? row.innerText : "";
  }, INVITEE);
  if (!/awaiting email verification/i.test(standing)) {
    throw new Error(`${name}: invited row standing not "Awaiting email verification"; got: ${standing}`);
  }

  // Cancel from the row.
  await page.locator('#member-rows button[data-act="cancel-invitation"]').first().click();
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (address) => {
      const rows = [...document.querySelectorAll("#member-rows tr")];
      const row = rows.find((r) => (r.innerText || "").toLowerCase().includes(address.toLowerCase()));
      return row && /cancelled/i.test(row.innerText);
    },
    INVITEE,
    { timeout: 20_000 },
  );

  const memberRows = await userRpc(
    session.accessToken,
    "list_organisation_member_rows",
    { p_organisation_id: organisationId },
    "members",
  );
  const inviteRow = (memberRows || []).find(
    (r) => r.address && String(r.address).toLowerCase() === INVITEE,
  );
  if (!inviteRow) {
    throw new Error(`${name}: DB has no member row for ${INVITEE}`);
  }
  if (inviteRow.member_status !== "invitation_cancelled") {
    throw new Error(
      `${name}: expected member_status invitation_cancelled, got ${inviteRow.member_status}`,
    );
  }

  return { organisationId, invitee: INVITEE };
}
