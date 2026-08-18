// Case: Members room → Invite modal → pick a licence → mint → cancel → assert DB.
//
// A28 CHANGED WHAT THIS CASE IS FOR. It used to prove only that the modal minted a
// row; it now also proves the seat is reserved BY THE MINT, which is the whole of
// A28 and the one thing no unit test can show end to end — the invitation email is
// only allowed to name a licence because that reservation already happened in the
// same transaction.
//
// THE GUARD BELOW WAS THE ONE THAT CAUGHT THIS CHANGE, and it was too blunt. It read
// "invite modal must not contain a <select> (role picker)" and enforced that by
// banning EVERY select in the dialog, so the legitimate licence picker tripped a
// check about roles. It is now specific: exactly one select, it is the licence
// picker, and nothing in it offers a role.

export const name = "invite-mint-revoke";

export async function run({ page, signIn, ensureOrg, adminEmail, baseUrl, userRpc }) {
  const session = await signIn(page, { email: adminEmail, baseUrl });
  const organisationId = await ensureOrg(page, session.accessToken);

  // WHICH LICENCE TO ASK FOR, decided from the real pool rather than assumed. A
  // product with no spare seat is a legitimate press that HOLDS the invitation
  // unsent, and this case is about the seated path, so it picks a product the
  // Organisation can actually seat and skips loud when neither can be.
  const dashRows = await userRpc(
    session.accessToken,
    "get_organisation_dashboard",
    { p_organisation_id: organisationId },
    "dashboard",
  );
  const dash = dashRows?.[0];
  const sparePhotographer =
    Number(dash?.photographer_seats_owned ?? 0) -
    Number(dash?.photographer_seats_assigned ?? 0) -
    Number(dash?.photographer_seats_held ?? 0);
  const spareStreaming =
    Number(dash?.streaming_seats_owned ?? 0) -
    Number(dash?.streaming_seats_assigned ?? 0) -
    Number(dash?.streaming_seats_held ?? 0);
  const product =
    spareStreaming > 0 ? "streaming" : sparePhotographer > 0 ? "photographer" : null;
  if (!product) {
    throw new Error(
      `${name}: SKIP_NO_SEATS — test Organisation has no spare seat of either product ` +
        `(photographer=${sparePhotographer} streaming=${spareStreaming}). Mint seats via ` +
        `sync_organisation_subscription against the staging test org, then re-run.`,
    );
  }

  await page.locator('.nav-card[data-room="members"]').click();
  await page.waitForFunction(() => {
    const room = document.getElementById("members-room");
    return room && !room.hidden;
  });

  await page.locator("#open-invite-modal").click();
  await page.waitForFunction(() => document.getElementById("invite-dialog")?.open);

  // ONE select, and it is the licence picker. Members only — still no role picker.
  const selects = await page.locator("#invite-dialog select").count();
  if (selects !== 1) {
    throw new Error(
      `${name}: invite modal should carry exactly one <select> (the licence picker); found ${selects}`,
    );
  }
  const licenceOptions = await page.evaluate(() =>
    [...document.querySelectorAll("#invite-licence option")].map((o) => o.value),
  );
  if (licenceOptions.join(",") !== "streaming,photographer") {
    throw new Error(
      `${name}: the licence picker must offer streaming and photographer and nothing else ` +
        `(no None at invite time); got ${JSON.stringify(licenceOptions)}`,
    );
  }
  if (licenceOptions.some((v) => v === "member" || v === "admin")) {
    throw new Error(`${name}: invite modal offers a ROLE, which A25 removed`);
  }

  // Unique per run so a prior cancelled row for the same address cannot satisfy
  // the wait (reset revokes live invites but leaves cancelled history visible).
  //
  // RESEND'S SANDBOX, NOT A RESERVED TLD. This line used to read
  // `a19-invitee-${Date.now()}@example.test`, and it was mailed for real: minting an
  // invitation queues it on the row, the every-minute drain claims it, and the edge
  // function posts to REAL Resend -- RESEND_ENDPOINT is set on no deployment, staging
  // included. .test is reserved and can never resolve, so every one of those sends was a
  // guaranteed hard bounce charged against myclick.camera, the same verified domain that
  // will carry real invitations to real parents. Twelve of the last fifteen sends from it
  // were this rig's.
  //
  // delivered@resend.dev is Resend's own sandbox address: it is meant to be sent to,
  // reports as delivered, and does not touch domain reputation. The +label keeps the
  // per-run uniqueness this wait depends on, and survives the RPC's lower(btrim(...))
  // normalisation unchanged.
  //
  // The builder-side refusal in supabase/functions/_shared/email-core.mjs is what makes
  // this line's correctness non-load-bearing: a reserved address here would now be
  // refused before a request is shaped, rather than mailed.
  const invitee = `delivered+a19-invitee-${Date.now()}@resend.dev`;

  await page.locator("#invite-addresses").fill(invitee);
  await page.locator("#invite-licence").selectOption(product);
  await page.locator("#invite-button").click();

  // A32: the status vocabulary is short -- "Invited", not "Awaiting email
  // verification" -- and it is read out of the STATUS CELL rather than out of the
  // whole row. The Comment column on the same row also opens with the word Invited
  // (the date it was sent), so a row-wide regex would pass whatever the status said,
  // which is the shape of test that stops measuring without failing.
  //
  // A28 — WAIT FOR EITHER ANSWER, NOT JUST THE GOOD ONE. A refused write leaves its reason
  // in the modal and NEVER produces a row, so waiting only for the row turns every
  // server-side refusal into a bare twenty-second timeout with no cause attached —
  // and the commonest cause here is the most confusing one: a console deployed from
  // a branch whose migration has not reached this database yet, so the RPC it calls
  // does not exist in the shape it calls it. Reading the reason out and putting it in
  // the failure is the difference between a diagnosable red and a mystery.
  //
  // ONE READ, NOT THREE. This settles the wait AND carries out the values the two
  // assertions below need. It used to be a wait plus two more page.evaluate copies of
  // the same row-finding, and the A28/A32 merge updated two of the three: the copy
  // that was missed still looked for A32's deleted "Awaiting email verification", so
  // it was unsatisfiable and threw "the invite was refused" on every run -- blaming a
  // refusal that never happened, on a mint that had in fact succeeded. Three copies of
  // one predicate is what let them drift; there is now nothing to keep in step.
  //
  // SETTLES ON THE ROW EXISTING, NOT ON IT BEING RIGHT. A row that arrives holding the
  // WRONG standing (a mint that failed to reserve the seat leaves 'awaiting_*_seat')
  // is the defect this case exists to catch, and gating the wait on the good status
  // would spend it as a blank twenty-second timeout -- the exact failure A28 wrote the
  // refusal branch to abolish. Waiting for either outcome and judging afterwards means
  // every ending names itself. No race in doing it this way: paintMembers renders only
  // from the server re-read inside dispatch, which completes before #invite-outcome is
  // written, so there is no paint in which the row exists without its final status.
  const settled = await page.waitForFunction(
    (address) => {
      const row = [...document.querySelectorAll("#member-rows tr")].find((r) =>
        (r.innerText || "").toLowerCase().includes(address.toLowerCase()),
      );
      // textContent, not innerText: the modal may be display:none by the time this
      // runs, and innerText of an unrendered subtree is unreliable -- it reported
      // just the notice's "!" glyph and threw away the sentence that explains why.
      //
      // Written on SUCCESS as well as on refusal (runAction fills it from
      // result.outcomes either way), so it means "the attempt has landed", not "the
      // attempt was refused". Which of the two it was is the `appeared` flag's job.
      const said = (document.getElementById("invite-outcome")?.textContent || "")
        .replace(/\s+/g, " ")
        .trim();
      if (!row && !said) return null; // neither answer yet -- keep polling
      return {
        appeared: Boolean(row),
        status: row ? (row.querySelector("td.status")?.innerText || "").trim() : "",
        said,
      };
    },
    invitee,
    { timeout: 20_000 },
  );
  const { appeared, status, said } = await settled.jsonValue();

  if (!appeared) {
    throw new Error(`${name}: the invite was refused and no row appeared. The console said: ${said}`);
  }
  // The status CELL, and anchored: the cell is "Invited" followed by any fault words
  // the row earned ("Invited - seats unknown"), so this is \b rather than an exact
  // match -- and it is read off td.status rather than the row, for the Comment-column
  // reason set out above.
  if (!/^Invited\b/.test(status)) {
    throw new Error(
      `${name}: invited row status not "Invited"; got: ${status}. The console said: ${said}`,
    );
  }

  // A28 — THE SEAT WAS RESERVED BY THE MINT, not by a later press. Read straight off
  // the server rather than off the screen: this is the fact that entitles the
  // invitation email to name a licence, and a mint that quietly stopped reserving
  // would still paint a perfectly ordinary "Invited" row.
  const mintedRows = await userRpc(
    session.accessToken,
    "list_organisation_member_rows",
    { p_organisation_id: organisationId },
    "members-after-mint",
  );
  const mintedRow = (mintedRows || []).find(
    (r) => r.address && String(r.address).toLowerCase() === invitee.toLowerCase(),
  );
  if (mintedRow?.licence_product !== product) {
    throw new Error(
      `${name}: the mint did not reserve the ${product} seat it promised; ` +
        `row carries product=${mintedRow?.licence_product ?? "<none>"} status=${mintedRow?.member_status}`,
    );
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
