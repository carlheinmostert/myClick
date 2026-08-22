// Seed the A19 Portal E2E Organisation with the members the MANUAL console tests need.
//
// WHY THIS EXISTS RATHER THAN A ONE-OFF BY HAND. A19 is flagged is_test_rig, and that
// flag authorises reset_test_organisation to WIPE it. Every portal E2E run calls it --
// including the automatic run on every push to staging -- so a fixture built by hand
// survives only until the next push. It was built by hand once, on 2026-08-22, and was
// gone within the hour. The fixture has to be one command, not a memory.
//
// WHAT IT BUILDS, AND WHICH BOARD TESTS EACH PIECE IS FOR:
//
//   member B  holds a photographer seat   -> A-T43 (the floor mark is EMPTY on a row
//                                            that holds a seat; press it to take back)
//                                        -> A-T49 (the remove-member confirmation copy)
//   member C  holds nothing               -> A-T44 (the floor mark is ALREADY FILLED;
//                                            pressing it must do nothing at all)
//   one invitation left unaccepted        -> A-T45 (an invited row, which on and after
//                                            the 2026-08-22 wave reads "No seat held")
//   both members accepted TODAY           -> A-T50 (a join appears once in the audit log)
//
// SANDBOX ADDRESSES ONLY, and not as a courtesy: since fix/rig-mails-only-sandbox the
// email builder REFUSES to mail anything else on behalf of an is_test_rig Organisation.
// A real address here does not quietly mail somebody, it fails the send loudly -- which
// is the point, but it also means this file cannot be "fixed" by pasting a real inbox in.
//
// IDEMPOTENT. Re-running is the expected case: it is how you get the fixture back after
// a reset. Accounts are created once and reused; invitations already accepted are left
// alone.
//
// RUN IT:
//   PORTAL_SUPABASE_URL=... PORTAL_SUPABASE_SERVICE_ROLE_KEY=... \
//   PORTAL_ADMIN_EMAIL=... node tests/portal/seed-console-fixture.mjs
//
// Then run the manual console tests IMMEDIATELY -- the next push to staging wipes it.

const URL_BASE = requireEnv("PORTAL_SUPABASE_URL").replace(/\/+$/, "");
const KEY = requireEnv("PORTAL_SUPABASE_SERVICE_ROLE_KEY");
const ADMIN_EMAIL = requireEnv("PORTAL_ADMIN_EMAIL");
const ORG_NAME = process.env.PORTAL_TEST_ORG_NAME ?? "A19 Portal E2E";

const MEMBER_B = "delivered+a19-member-b@resend.dev";
const MEMBER_C = "delivered+a19-member-c@resend.dev";
const PENDING = "delivered+a19-pending@resend.dev";

function requireEnv(name) {
  const value = process.env[name];
  if (!value || !value.trim()) {
    throw new Error(`seed-console-fixture: ${name} is required and is not set`);
  }
  return value.trim();
}

const adminHeaders = {
  apikey: KEY,
  Authorization: `Bearer ${KEY}`,
  "Content-Type": "application/json",
};

async function api(path, init) {
  const res = await fetch(`${URL_BASE}${path}`, { headers: adminHeaders, ...init });
  const text = await res.text();
  if (!res.ok) throw new Error(`seed-console-fixture: ${path} failed (${res.status}): ${text}`);
  return text ? JSON.parse(text) : null;
}

/**
 * The same RPC, but AS a signed-in account.
 *
 * The admin-gated RPCs read auth.uid(), which service_role does not carry, so the
 * fixture signs in as the account whose act it is. That keeps every write on the
 * product's own path with its real gate evaluating, rather than reaching past it.
 */
async function userRpc(accessToken, fn, body) {
  const res = await fetch(`${URL_BASE}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: { apikey: KEY, Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
    body: JSON.stringify(body ?? {}),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`seed-console-fixture: ${fn} as user failed (${res.status}): ${text}`);
  return text ? JSON.parse(text) : null;
}

/**
 * Create the auth user if absent; -> its id either way.
 *
 * CREATE FIRST, then fall back to the listing. The obvious order -- look, then create --
 * depends on GoTrue's ?filter= search, whose behaviour varies by version and which
 * answers an empty page rather than an error when it does not understand the query. That
 * shape reads as "no such user" and would create a duplicate on every run. Creating
 * first makes the DATABASE the thing that decides whether the address is taken, and the
 * conflict it raises is unambiguous.
 */
async function ensureAuthUser(email) {
  try {
    const made = await api(`/auth/v1/admin/users`, {
      method: "POST",
      body: JSON.stringify({ email, email_confirm: true }),
    });
    if (made?.id) return made.id;
  } catch (error) {
    if (!/already|exists|registered|duplicate/i.test(String(error.message))) throw error;
  }
  // Already there. Page the listing rather than trusting a filter.
  for (let page = 1; page <= 20; page++) {
    const found = await api(`/auth/v1/admin/users?page=${page}&per_page=200`, {});
    const users = found?.users ?? [];
    const hit = users.find((u) => u.email === email);
    if (hit) return hit.id;
    if (users.length === 0) break;
  }
  throw new Error(
    `seed-console-fixture: ${email} is taken but could not be found in the listing`,
  );
}

/** A real session for an account, by the same magic-link exchange the test door uses. */
async function sessionFor(email) {
  const link = await api(`/auth/v1/admin/generate_link`, {
    method: "POST",
    body: JSON.stringify({ type: "magiclink", email }),
  });
  const session = await api(`/auth/v1/verify`, {
    method: "POST",
    body: JSON.stringify({ type: "magiclink", token_hash: link.hashed_token }),
  });
  if (!session?.access_token) throw new Error(`seed-console-fixture: no session for ${email}`);
  return session.access_token;
}

async function main() {
  const adminToken = await sessionFor(ADMIN_EMAIL);

  const orgs = await userRpc(adminToken, "list_my_organisations", {});
  const org = (orgs ?? []).find((o) => o.name === ORG_NAME);
  if (!org) {
    throw new Error(
      `seed-console-fixture: no Organisation named "${ORG_NAME}" for ${ADMIN_EMAIL}. ` +
        `Run the portal E2E suite once to create it, then re-run this.`,
    );
  }
  const orgId = org.organisation_id;
  console.log(`seed-console-fixture: ${ORG_NAME} = ${orgId}`);

  // The accounts must exist before they are invited: an addressed invitation is not a
  // bearer token, so acceptance is refused unless the accepting account's address matches.
  for (const email of [MEMBER_B, MEMBER_C]) {
    const id = await ensureAuthUser(email);
    const token = await sessionFor(email);
    await userRpc(token, "create_account", { p_auth_ref: email });
    console.log(`seed-console-fixture: account ${email} = ${id}`);
  }

  // B is invited WITH a photographer seat, so its floor mark reads empty and A-T43 has
  // something to take back. C is invited with none, so its floor mark is already filled
  // and A-T44 has a row where pressing must do nothing.
  const invited = await userRpc(adminToken, "invite_organisation_members_by_email", {
    p_organisation_id: orgId,
    p_addresses: [MEMBER_B],
    p_role: "member",
    p_product: "photographer",
  });
  const invitedRest = await userRpc(adminToken, "invite_organisation_members_by_email", {
    p_organisation_id: orgId,
    p_addresses: [MEMBER_C, PENDING],
    p_role: "member",
  });

  const byAddress = new Map(
    [...(invited ?? []), ...(invitedRest ?? [])].map((r) => [r.address, r]),
  );
  for (const [address, row] of byAddress) {
    console.log(`seed-console-fixture: invite ${address} -> ${row.outcome}`);
  }

  // B and C accept. PENDING is deliberately left alone -- an invited-but-not-arrived row
  // is the whole point of A-T45.
  for (const email of [MEMBER_B, MEMBER_C]) {
    const row = byAddress.get(email);
    if (!row?.invitation_id) {
      console.log(`seed-console-fixture: ${email} has no live invitation (already a member?)`);
      continue;
    }
    const token = await sessionFor(email);
    await userRpc(token, "accept_organisation_invitation", {
      p_invitation_token: row.invitation_id,
    });
    console.log(`seed-console-fixture: ${email} accepted`);
  }

  console.log(
    "\nseed-console-fixture: done. Run the manual console tests NOW -- the next push to " +
      "staging triggers portal E2E, which calls reset_test_organisation and wipes this.",
  );
}

await main();
