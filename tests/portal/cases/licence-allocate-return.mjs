// Case: climb the licence ladder on the admin self and come back down it -- take a
// Photographer seat, step it down to Streaming, then hand that back to None. Skips loud
// when the Organisation has zero spare seats of either type (seat minting is out of
// band / sync_organisation_subscription).
//
// A40 -- THE MIDDLE STEP IS NEW AND IS THE POINT OF THE CASE NOW. The column used to be
// two rival toggles and this case pressed one button twice: take, then release. Under
// the ladder those same two presses are take, then STEP DOWN -- the second one leaves
// the account holding a real streaming seat rather than nothing -- so a case still
// asserting "no licence after two presses" would be asserting the defect. Releasing is
// the Streaming button now, and it is the third press.
//
// IT MATTERS THAT THIS RUNS AGAINST A REAL DATABASE. The ladder's whole hazard is that
// the step down LOOKS like a release on screen -- a mark going dark -- while writing an
// assignment, and only the row read back from the server tells the two apart.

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
  const spareOf = (product) =>
    Number(dash?.[`${product}_seats_owned`] ?? 0) -
    Number(dash?.[`${product}_seats_assigned`] ?? 0) -
    Number(dash?.[`${product}_seats_held`] ?? 0);
  const spare = spareOf("photographer");

  // A40 — BOTH TYPES ARE NEEDED NOW, and the streaming one is not optional politeness.
  // The step down assigns a streaming seat out of the streaming pool, and with none
  // spare the console GREYS THE PHOTOGRAPHER BUTTON OUT rather than letting the press
  // through — so on a streaming-exhausted Organisation the second click below would hit
  // an aria-disabled button, write nothing, and time out thirty seconds later on a
  // pressed-state that never changed. A skip that names the reason beats that.
  for (const product of ["photographer", "streaming"]) {
    if (spareOf(product) >= 1) continue;
    // Fail loud with a skip sentence the runner understands — do not pretend
    // allocate worked. Operator must sync seats onto the test org once.
    throw new Error(
      `${name}: SKIP_NO_SEATS — test Organisation has no spare ${product} seats ` +
        `(owned=${dash?.[`${product}_seats_owned`]} assigned=${dash?.[`${product}_seats_assigned`]} ` +
        `held=${dash?.[`${product}_seats_held`]}). The ladder needs one of EACH: a ` +
        `photographer seat to take, and a streaming seat to step down onto. Mint seats ` +
        `via sync_organisation_subscription against the staging test org, then re-run.`,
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
  // A40 WIDENED THIS FROM PHOTOGRAPHER TO ANY SEAT. The case now assigns a STREAMING
  // seat too, on the step down, and assign_licence's refusal is not product-specific:
  // any seat this account holds anywhere blocks the ladder somewhere along it. Checking
  // only for a photographer seat would let a streaming one elsewhere fail the second
  // press instead of the first, which is the same failure one step later and harder to
  // read.
  if (held.length > 0) {
    throw new Error(
      `${name}: SKIP_HELD_ELSEWHERE - this account already holds an Organisation seat, ` +
        `so the ladder below cannot run: assign_licence refuses a second one ` +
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

  // A35: the licence column is TWO TOGGLE BUTTONS -- Streaming and Photographer -- and
  // there is no None. A40 made them a LADDER: none, then streaming, then photographer.
  // A photographer row lights BOTH marks, because the R99 seat includes the R49 one, so
  // aria-pressed now reads "at or above this rung" rather than "holds exactly this".
  // Own row is labelled "You"; every toggle carries data-account and data-product.
  //
  // `.click()` RATHER THAN `.check()`, and it is not a rename. `.check()` is
  // Playwright's radio/checkbox affordance and has nothing to act on here. More to the
  // point, the first two presses below are the SAME BUTTON doing two different things,
  // which is exactly the affordance a radio group cannot offer and the reason the radios
  // are gone. A real mouse click is also what carries `isTrusted`, which main.js
  // requires -- a scripted dispatchEvent writes nothing, which is why this case is the
  // only place the whole path is exercised against a real browser.
  const toggle = (product) =>
    page.locator(
      `#member-rows button[data-act="licence"][data-account="${session.userId}"][data-product="${product}"]`,
    );
  const pressedIs = (product, value) =>
    page.waitForFunction(
      ({ accountId, wantProduct, want }) => {
        const button = document.querySelector(
          `#member-rows button[data-act="licence"][data-account="${accountId}"][data-product="${wantProduct}"]`,
        );
        return Boolean(button && button.getAttribute("aria-pressed") === want);
      },
      { accountId: session.userId, wantProduct: product, want: value },
      { timeout: 20_000 },
    );
  const confirm = () => page.locator('#confirm-dialog button[value="confirm"]').click();
  const productNow = async (label) => {
    const rows = await userRpc(
      session.accessToken,
      "list_organisation_member_rows",
      { p_organisation_id: organisationId },
      label,
    );
    return (rows || []).find((r) => r.account_id === session.userId)?.licence_product ?? null;
  };

  // ONE: take the photographer seat. Confirm dialog (may warn about Apple streaming).
  await toggle("photographer").click();
  await confirm();
  await pressedIs("photographer", "true");
  // BOTH marks light, and that is the inclusion made visible rather than a second seat.
  await pressedIs("streaming", "true");
  const afterTake = await productNow("members-after-take");
  if (afterTake !== "photographer") {
    throw new Error(`${name}: expected photographer after the first press; got ${afterTake}`);
  }

  // TWO: step down. The SAME button, and this press does not release -- it leaves them
  // holding a real streaming seat out of the Organisation's streaming pool. On screen it
  // is only the Photographer mark going dark, which is precisely why the row is read
  // back from the server rather than believed off the button.
  await toggle("photographer").click();
  await confirm();
  await pressedIs("photographer", "false");
  await pressedIs("streaming", "true");
  const afterStepDown = await productNow("members-after-step-down");
  if (afterStepDown !== "streaming") {
    throw new Error(
      `${name}: THE STEP DOWN DID NOT ASSIGN A STREAMING SEAT. Expected product=streaming ` +
        `after turning Photographer off; got ${afterStepDown}. ` +
        (afterStepDown === null
          ? "null means the console sent a release -- it is deciding the write from " +
            "aria-pressed instead of from the row's licence_product."
          : "the write asked for something the ladder does not have a rung for."),
    );
  }

  // THREE: hand it back. Under the ladder the release is the STREAMING toggle, and it
  // is the only press that costs no seat.
  await toggle("streaming").click();
  await confirm();
  await pressedIs("streaming", "false");
  await pressedIs("photographer", "false");
  const afterRelease = await productNow("members-after-release");
  if (afterRelease) {
    throw new Error(`${name}: expected no licence after return; got product=${afterRelease}`);
  }

  return { organisationId };
}
