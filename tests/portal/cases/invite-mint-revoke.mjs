// Case: Members room → Invite modal → mint → cancel → assert DB.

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

  // A32: the status vocabulary is short -- "Invited", not "Awaiting email
  // verification" -- and it is read out of the STATUS CELL rather than out of the
  // whole row. The Comment column on the same row also opens with the word Invited
  // (the date it was sent), so a row-wide regex would pass whatever the status said,
  // which is the shape of test that stops measuring without failing.
  await page.waitForFunction(
    (address) => {
      const rows = [...document.querySelectorAll("#member-rows tr")];
      return rows.some((r) => {
        const text = (r.innerText || "").toLowerCase();
        const status = (r.querySelector("td.status")?.innerText || "").trim();
        return text.includes(address.toLowerCase()) && /^Invited\b/.test(status);
      });
    },
    invitee,
    { timeout: 20_000 },
  );

  const standing = await page.evaluate((address) => {
    const rows = [...document.querySelectorAll("#member-rows tr")];
    const row = rows.find((r) =>
      (r.innerText || "").toLowerCase().includes(address.toLowerCase()),
    );
    return row ? (row.querySelector("td.status")?.innerText || "").trim() : "";
  }, invitee);
  if (!/^Invited\b/.test(standing)) {
    throw new Error(`${name}: invited row status not "Invited"; got: ${standing}`);
  }

  // Mint leaves the invite dialog open; it intercepts clicks on the row Cancel.
  await page.evaluate(() => {
    const dialog = document.getElementById("invite-dialog");
    if (dialog?.open) dialog.close();
  });
  await page.waitForFunction(() => !document.getElementById("invite-dialog")?.open);

  // Cancel from the live invite row (not a leftover cancelled one).
  // The LIVE invitation row, picked out by the control only a live one carries: a
  // cancelled leftover for the same address has no Cancel button at all. Filtering
  // on the status word would work too and is weaker -- this filters on the thing
  // that is about to be pressed.
  await page
    .locator("#member-rows tr")
    .filter({ hasText: invitee })
    .filter({ has: page.locator('button[data-act="cancel-invitation"]') })
    .locator('button[data-act="cancel-invitation"]')
    .click();
  await page.locator('#confirm-dialog button[value="confirm"]').click();

  await page.waitForFunction(
    (address) => {
      const rows = [...document.querySelectorAll("#member-rows tr")];
      const row = rows.find((r) => (r.innerText || "").toLowerCase().includes(address.toLowerCase()));
      return row && /Cancelled/i.test(row.querySelector("td.status")?.innerText || "");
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
