# Organisation portal console, tranche A — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prove a browser can sign into myClick with a passkey and read a real Organisation, by shipping a read-only console at `myclick.camera/console/`.

**Architecture:** One static page under `web/console/` with four hand-written ES modules and the Supabase SDK vendored beside them. `api.js` is the only module that talks to the database and takes its client by injection, so every module except the page wiring is testable under Node with no browser and no dependency. One new `SECURITY DEFINER` read, `list_my_organisations()`, is the console's front door.

**Tech Stack:** Plain HTML, CSS and ES modules; no bundler, no framework, no package manager. Postgres `SECURITY DEFINER` RPCs. Node's built-in test runner (`node --test`) for JavaScript. `psql` for SQL. Vercel static hosting.

## Global Constraints

- **Terminology is Organisation, never "school"**, in code, comments, copy and commit messages. British spelling: `organisation`.
- **No emojis** anywhere — code, comments, docs, commit messages.
- **The console is served at `myclick.camera/console/` — a path on the apex, never a subdomain.** `RP_ID = "myclick.camera"` and `EXPECTED_ORIGIN = ["https://myclick.camera"]` are fixed in `supabase/functions/_shared/passkey.ts`.
- **No external request of any kind from `web/`.** No CDN, no fonts, no analytics. The SDK is vendored and served same-origin.
- **No new dependency, no `package.json`, no build step.** The repo has none and must keep none.
- **Never modify `web/vercel.json`, `web/.well-known/apple-app-site-association`, or anything under `web/help/`.**
- **Never run `supabase db reset`** — it dies on the historical duplicate `0065` ordinal and revokes the `supabase_auth_admin` grant that migration `0072` needs.
- **Functions are canonical files, never migrations** (ADR-0050). A pure read over existing tables needs **no migration at all**.
- **Slice is read-only.** No `insert`, `update` or `delete` reaches the database from the console.
- Local database URL for tests: `postgresql://postgres:postgres@127.0.0.1:54322/postgres`, with `export PATH="/opt/homebrew/opt/libpq/bin:$PATH"`.
- Staging project: `gjwsgizrruxhviuffhqj`, URL `https://gjwsgizrruxhviuffhqj.supabase.co`, publishable key `sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD`.

## File structure

| File | Responsibility |
|---|---|
| `supabase/schema/functions/list_my_organisations.sql` | the new read |
| `supabase/tests/_list_my_organisations.test.sql` | its contract |
| `supabase/config.toml` | seed list entry for the new function |
| `web/vendor/supabase-js/supabase.js` | vendored SDK, UMD, self-contained |
| `web/vendor/supabase-js/PROVENANCE.md` | version, source URL, checksum, re-vendor recipe |
| `web/console/api.js` | the ONLY module that issues database calls |
| `web/console/session.js` | passkey sign-in, the ticket exchange, sign-out |
| `web/console/views.js` | pure render functions returning HTML strings, plus escaping |
| `web/console/main.js` | wiring; the only module that touches the DOM directly |
| `web/console/console.css` | shared styles |
| `web/console/index.html` | the page |
| `tests/console/*.test.mjs` | Node tests. **Outside `web/` so they are never deployed.** |

---

### Task 1: `list_my_organisations()`

**Files:**
- Create: `supabase/schema/functions/list_my_organisations.sql`
- Create: `supabase/tests/_list_my_organisations.test.sql`
- Modify: `supabase/config.toml`

**Interfaces:**
- Consumes: nothing.
- Produces: `public.list_my_organisations()` returning `(organisation_id uuid, name text, role public.organisation_role, state public.organisation_state, member_count integer, seat_count integer, assigned_seat_count integer)`. Task 3 calls it by that exact name and reads those exact column names.

The test file has **no ordinal** because this change needs no migration; that follows the existing precedent of `_stream_blob_deliverable_to_recipient_principal.test.sql`.

- [ ] **Step 1: Write the failing test**

Create `supabase/tests/_list_my_organisations.test.sql`:

```sql
-- _list_my_organisations.test.sql
--
-- Contract under test:
--   A. An active member sees their Organisation, with its name and their role.
--   B. Counts are correct: member_count counts ACTIVE members only; seat_count
--      counts every seat the Organisation owns; assigned_seat_count counts only
--      the handed-out ones.
--   C. A REMOVED member sees nothing. This is the assertion that matters most --
--      enumeration is a disclosure, and unlike list_organisation_members (which
--      deliberately returns removed rows to an admin) filtering is NOT the
--      caller's job here.
--   D. A stranger who was never a member sees nothing.
--   E. An account in two Organisations sees both.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin      uuid := gen_random_uuid();
    v_member     uuid := gen_random_uuid();
    v_removed    uuid := gen_random_uuid();
    v_stranger   uuid := gen_random_uuid();
    v_org        uuid;
    v_org2       uuid;
    v_rows       integer;
    v_name       text;
    v_role       public.organisation_role;
    v_members    integer;
    v_seats      integer;
    v_assigned   integer;
begin
    insert into auth.users (id, email) values
        (v_admin,    'lmo-admin@test.local'),
        (v_member,   'lmo-member@test.local'),
        (v_removed,  'lmo-removed@test.local'),
        (v_stranger, 'lmo-stranger@test.local');

    perform pg_temp.become(v_admin);
    perform public.create_account('lmo-admin@test.local');
    perform pg_temp.become(v_member);
    perform public.create_account('lmo-member@test.local');
    perform pg_temp.become(v_removed);
    perform public.create_account('lmo-removed@test.local');
    perform pg_temp.become(v_stranger);
    perform public.create_account('lmo-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org  := public.create_organisation('Greenfield Preparatory', 'billing@greenfield.test');
    v_org2 := public.create_organisation('Rondebosch Junior', 'billing@rondebosch.test');

    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (v_org, v_member,  'member', 'active'),
           (v_org, v_removed, 'member', 'removed');

    insert into public.licence (id, kind, organisation_id, product, assignee_id)
    values (gen_random_uuid(), 'organisation_seat', v_org, 'photographer', v_member),
           (gen_random_uuid(), 'organisation_seat', v_org, 'photographer', null),
           (gen_random_uuid(), 'organisation_seat', v_org, 'streaming',    null);

    -- CASE A + B: the admin sees the Organisation with correct counts.
    perform pg_temp.become(v_admin);
    select count(*)::integer into v_rows
      from public.list_my_organisations() where organisation_id = v_org;
    assert v_rows = 1,
        'A: the admin does not see their own Organisation exactly once, got ' || v_rows;

    select name, role, member_count, seat_count, assigned_seat_count
      into v_name, v_role, v_members, v_seats, v_assigned
      from public.list_my_organisations() where organisation_id = v_org;

    assert v_name = 'Greenfield Preparatory',
        'A: wrong name, got: ' || coalesce(v_name, '<null>');
    assert v_role = 'admin',
        'A: the creator is not reported as admin, got: ' || v_role::text;
    assert v_members = 2,
        'B: member_count must count ACTIVE members only (admin + member = 2), got ' || v_members;
    assert v_seats = 3,
        'B: seat_count must count every seat the Organisation owns, got ' || v_seats;
    assert v_assigned = 1,
        'B: assigned_seat_count must count handed-out seats only, got ' || v_assigned;

    -- CASE C: a removed member enumerates nothing.
    perform pg_temp.become(v_removed);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 0,
        'C: a REMOVED member can still enumerate the Organisation -- this is a disclosure. Rows: ' || v_rows;

    -- CASE D: a stranger enumerates nothing.
    perform pg_temp.become(v_stranger);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 0,
        'D: a non-member sees rows, got ' || v_rows;

    -- CASE E: two Organisations, both returned.
    perform pg_temp.become(v_admin);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 2,
        'E: the admin belongs to two Organisations but sees ' || v_rows;

    raise notice '_list_my_organisations: all assertions passed';
end $$;

rollback;
```

- [ ] **Step 2: Run the test and confirm it fails for the right reason**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 \
  -f supabase/tests/_list_my_organisations.test.sql
```

Expected: `ERROR: function public.list_my_organisations() does not exist`, non-zero exit.

If it fails with anything else — a wrong enum label on `licence.kind`, a missing column — stop and report. Do not adjust the test to match a guess; read the real definition in `supabase/migrations/0106_organisation_owned_seats.sql` and fix the fixture.

- [ ] **Step 3: Write the function**

Create `supabase/schema/functions/list_my_organisations.sql`:

```sql
-- public.list_my_organisations
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_my_organisations()
-- The console's front door: every Organisation the caller is an ACTIVE member
-- of, carrying enough to render both the picker and the Organisation header
-- without a second read. Mirrors list_my_clicks() on the Click side, which
-- solves exactly this problem for Clicks.
--
-- ACTIVE ONLY, deliberately. list_organisation_members returns removed rows to
-- an admin on purpose and leaves filtering to the caller; here filtering is NOT
-- the caller's job, because enumerating an Organisation you were expelled from
-- is a disclosure rather than a display concern.
--
-- No admin gate: an ordinary member may list the Organisations they belong to.
-- The per-Organisation reads (list_organisation_members, list_organisation_seats,
-- get_organisation_flow_pool) keep their own admin gates.
-- ---------------------------------------------------------------------------

create or replace function public.list_my_organisations()
returns table (
    organisation_id     uuid,
    name                text,
    role                public.organisation_role,
    state               public.organisation_state,
    member_count        integer,
    seat_count          integer,
    assigned_seat_count integer
)
language sql
stable
security definer
set search_path = ''
as $$
    select o.id    as organisation_id,
           o.name  as name,
           m.role  as role,
           o.state as state,
           (select count(*)::integer
              from public.organisation_membership m2
             where m2.organisation_id = o.id
               and m2.state = 'active')            as member_count,
           (select count(*)::integer
              from public.licence l
             where l.organisation_id = o.id)       as seat_count,
           (select count(*)::integer
              from public.licence l
             where l.organisation_id = o.id
               and l.assignee_id is not null)      as assigned_seat_count
      from public.organisation_membership m
      join public.organisation o on o.id = m.organisation_id
     where m.account_id = auth.uid()
       and m.state = 'active'
     order by o.name;
$$;

comment on function public.list_my_organisations() is
    'ADR-0055 — the Organisation console front door. Every Organisation the caller is an ACTIVE member of, with the name, the caller''s role, and three counts, so the picker and the Organisation header render from one read. Active-only: a removed member enumerates nothing.';

revoke execute on function public.list_my_organisations() from public, anon;
grant  execute on function public.list_my_organisations()  to authenticated;
```

- [ ] **Step 4: Apply the function locally and re-run the test**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
psql "$DB_URL" -v ON_ERROR_STOP=1 -q -f supabase/schema/functions/list_my_organisations.sql
psql "$DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/_list_my_organisations.test.sql
```

Expected: `NOTICE:  _list_my_organisations: all assertions passed`, then `ROLLBACK`, exit 0.

- [ ] **Step 5: Add the function to the seed list, in the position `apply-order` chooses**

`supabase/config.toml`'s `[db.seed]` `sql_paths` is hand-maintained and must stay byte-order-identical to `apply-order` output. Find the position:

```bash
python3 scripts/sql_functions.py apply-order | grep -n list_my_organisations
```

Insert the line `  "./schema/functions/list_my_organisations.sql",` into `sql_paths` at exactly that relative position, then prove the two agree:

```bash
diff <(python3 scripts/sql_functions.py apply-order | sed 's|^supabase/|  "./|; s|$|",|') \
     <(grep -oE '^  "\./schema/functions/[^"]+",$' supabase/config.toml) && echo "IN SYNC"
```

Expected: `IN SYNC`, exit 0. A file missing from this list is invisible to the local seed and to the deploy — it fails silently, which is why this check exists.

- [ ] **Step 6: Confirm no migration was written**

```bash
git status --porcelain supabase/migrations/
```

Expected: no output. This change adds a read over existing tables; per ADR-0050 it must not touch migrations.

- [ ] **Step 7: Run the whole SQL suite**

```bash
set -euo pipefail
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
fail=0
for f in supabase/tests/*.test.sql; do
  if ! out="$(psql "$DB_URL" -v ON_ERROR_STOP=1 -f "$f" 2>&1)"; then
    echo "FAILED: $f"; echo "$out" | tail -20; fail=1
  fi
done
[ "$fail" -eq 0 ] && echo "SUITE GREEN" || { echo "SUITE FAILED"; exit 1; }
```

Expected: `SUITE GREEN`.

- [ ] **Step 8: Commit**

```bash
git add supabase/schema/functions/list_my_organisations.sql \
        supabase/tests/_list_my_organisations.test.sql \
        supabase/config.toml
git commit -m "feat(org): list_my_organisations, the console's front door

Mirrors list_my_clicks on the Click side. Active-only: a removed member
enumerates nothing, because listing an Organisation you were expelled from
is a disclosure rather than a display concern.

No migration -- a read over existing tables lives in its canonical file
(ADR-0050).

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 2: Vendor the Supabase SDK

**Files:**
- Create: `web/vendor/supabase-js/supabase.js`
- Create: `web/vendor/supabase-js/PROVENANCE.md`
- Create: `tests/console/no-external-requests.test.mjs`

**Interfaces:**
- Consumes: nothing.
- Produces: a global `window.supabase` with `createClient(url, key, options)`. Task 6 loads it with a classic `<script>` tag before the module graph.

The UMD bundle is the right artifact: it is a single self-contained file with no imports of its own. The ESM build is a tree of relative imports and cannot be vendored as one file.

- [ ] **Step 1: Write the failing guard test**

Create `tests/console/no-external-requests.test.mjs`:

```js
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

const ROOT = new URL("../../web/", import.meta.url).pathname;
const SKIP = new Set(["help", ".help-review-server"]);

function walk(dir, out = []) {
  for (const entry of readdirSync(dir)) {
    if (SKIP.has(entry)) continue;
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) walk(full, out);
    else if (/\.(html|js|css)$/.test(entry)) out.push(full);
  }
  return out;
}

test("no file under web/ references an external host", () => {
  const offenders = [];
  for (const file of walk(ROOT)) {
    const text = readFileSync(file, "utf8");
    for (const m of text.matchAll(/https?:\/\/[^\s"'`)]+/g)) {
      const url = m[0];
      if (url.startsWith("https://myclick.camera")) continue;
      if (url.startsWith("https://gjwsgizrruxhviuffhqj.supabase.co")) continue;
      if (url.startsWith("http://www.w3.org/")) continue;
      if (url.startsWith("https://openapi.vercel.sh/")) continue;
      offenders.push(`${file.replace(ROOT, "web/")}: ${url}`);
    }
  }
  assert.deepEqual(offenders, [], `external references found:\n${offenders.join("\n")}`);
});
```

The Supabase project URL is allowed because it is the API the console talks to; a CDN, a font host or an analytics endpoint is not.

- [ ] **Step 2: Run it and confirm it passes on the current tree**

```bash
node --test tests/console/
```

Expected: PASS. `web/index.html` and `web/join/index.html` are already self-contained, and `web/help/` is skipped because it is a vendored snapshot governed by another repo.

- [ ] **Step 3: Fetch the bundle and record its provenance**

```bash
mkdir -p web/vendor/supabase-js
curl -fsSL -o web/vendor/supabase-js/supabase.js \
  "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js"
shasum -a 256 web/vendor/supabase-js/supabase.js
grep -oE '"version":"[0-9.]+"' web/vendor/supabase-js/supabase.js | head -1 || true
node -e "const s=require('fs').readFileSync('web/vendor/supabase-js/supabase.js','utf8');console.log('bytes',s.length)"
```

Record the resolved version and the checksum you just printed. If the version cannot be read from the bundle, get it from the redirect:

```bash
curl -fsSI "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js" | grep -i '^x-jsd-version'
```

- [ ] **Step 4: Write the provenance file**

Create `web/vendor/supabase-js/PROVENANCE.md`, filling in the three values you just recorded:

```markdown
# Vendored: @supabase/supabase-js

- **Version:** <the version you resolved in step 3>
- **Source:** https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js
- **SHA-256:** <the checksum you printed in step 3>
- **Vendored on:** <today's date, YYYY-MM-DD>

## Why this is here rather than on a CDN

The console must make no external request. A CDN reference would put a third
party in the path of an Organisation administrator's session and would break the
property the marketing splash already holds.

## Why the UMD build

It is one self-contained file. The ESM build is a tree of relative imports and
cannot be vendored as a single file without a bundler, and the repo has no build
step.

## Re-vendoring

This file does not update itself and receives no security patches until someone
repeats step 3 above. Re-vendor when Supabase publishes a security advisory, and
review the diff -- this is third-party code in the sign-in path of an auditable
product.

    curl -fsSL -o web/vendor/supabase-js/supabase.js \
      "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js"
    shasum -a 256 web/vendor/supabase-js/supabase.js

Update the version, checksum and date above in the same commit.
```

- [ ] **Step 5: Re-run the guard test**

```bash
node --test tests/console/
```

Expected: PASS. If the bundle contains an external URL — a sourcemap comment is the usual cause — strip only the trailing `//# sourceMappingURL=` line and re-run. Do not strip anything else.

- [ ] **Step 6: Confirm the bundle exposes what Task 6 expects**

```bash
node -e "
global.window = global;
require('./web/vendor/supabase-js/supabase.js');
const s = global.supabase || global.window.supabase;
if (!s || typeof s.createClient !== 'function') { console.error('FAIL: createClient missing'); process.exit(1); }
console.log('OK: createClient present');
"
```

Expected: `OK: createClient present`.

- [ ] **Step 7: Commit**

```bash
git add web/vendor/supabase-js tests/console/no-external-requests.test.mjs
git commit -m "chore(web): vendor the Supabase browser SDK

Served same-origin so the console makes no external request. Provenance,
checksum and the re-vendor recipe are recorded beside it, because a pinned
copy receives no security updates on its own.

Adds a guard test asserting nothing under web/ references an external host.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 3: `api.js` — the enumerated data-access layer

**Files:**
- Create: `web/console/api.js`
- Create: `tests/console/api.test.mjs`

**Interfaces:**
- Consumes: `list_my_organisations()` from Task 1.
- Produces: `makeApi(client)` returning `{ listMyOrganisations(), listOrganisationSeats(organisationId), getOrganisationFlowPool(organisationId) }`. Each returns a Promise of an array of plain objects and **throws** on error. `getOrganisationFlowPool` resolves to a single object, not an array. Task 6 consumes these names.

The client is injected rather than imported so this module is testable under Node with a fake.

- [ ] **Step 1: Write the failing test**

Create `tests/console/api.test.mjs`:

```js
import { test } from "node:test";
import assert from "node:assert/strict";
import { makeApi } from "../../web/console/api.js";

function fakeClient(response) {
  const calls = [];
  return {
    calls,
    rpc(name, args) {
      calls.push({ name, args });
      return Promise.resolve(response);
    },
  };
}

test("listMyOrganisations calls the right RPC with no arguments", async () => {
  const client = fakeClient({ data: [{ organisation_id: "o1", name: "Greenfield" }], error: null });
  const api = makeApi(client);
  const rows = await api.listMyOrganisations();
  assert.deepEqual(client.calls, [{ name: "list_my_organisations", args: undefined }]);
  assert.equal(rows[0].name, "Greenfield");
});

test("listOrganisationSeats passes the organisation id under the expected parameter name", async () => {
  const client = fakeClient({ data: [], error: null });
  const api = makeApi(client);
  await api.listOrganisationSeats("org-123");
  assert.deepEqual(client.calls, [
    { name: "list_organisation_seats", args: { p_organisation_id: "org-123" } },
  ]);
});

test("getOrganisationFlowPool returns a single row, not an array", async () => {
  const client = fakeClient({ data: [{ allowance_gb: 200, state: "ok" }], error: null });
  const api = makeApi(client);
  const pool = await api.getOrganisationFlowPool("org-123");
  assert.equal(pool.allowance_gb, 200);
  assert.equal(pool.state, "ok");
});

test("an error throws rather than resolving empty", async () => {
  const client = fakeClient({ data: null, error: { message: "permission denied" } });
  const api = makeApi(client);
  await assert.rejects(() => api.listMyOrganisations(), /permission denied/);
});

test("a null data payload throws rather than resolving undefined", async () => {
  const client = fakeClient({ data: null, error: null });
  const api = makeApi(client);
  await assert.rejects(() => api.listMyOrganisations(), /returned no data/);
});

test("the Flow pool throws when the read comes back empty", async () => {
  const client = fakeClient({ data: [], error: null });
  const api = makeApi(client);
  await assert.rejects(() => api.getOrganisationFlowPool("org-123"), /exactly one row/);
});
```

The last test encodes a real contract from the design: `get_organisation_flow_pool` always returns exactly one row for an admin, even before anything has been published. Zero rows means something is wrong, and the console must say so rather than render an empty gauge.

- [ ] **Step 2: Run and confirm it fails**

```bash
node --test tests/console/api.test.mjs
```

Expected: FAIL — `Cannot find module .../web/console/api.js`.

- [ ] **Step 3: Write the module**

Create `web/console/api.js`:

```js
// The ONLY module in the console that issues a database call.
//
// Every read the console can perform is a named function here, so the whole data
// surface is reviewable in one file. This mirrors the api_client.dart / api.ts
// pattern the project uses elsewhere: no screen reaches past this module, and
// nothing here reaches a table directly -- every call is an enumerated
// SECURITY DEFINER RPC, because every organisation table is deny-all RLS.
//
// Fail loud. A read that goes wrong throws; it never resolves to an empty list
// that a screen would render as "you have no seats".

function unwrap(result, what) {
  if (result.error) {
    throw new Error(`${what} failed: ${result.error.message}`);
  }
  if (result.data === null || result.data === undefined) {
    throw new Error(`${what} returned no data`);
  }
  return result.data;
}

export function makeApi(client) {
  return {
    // Every Organisation the caller is an active member of.
    async listMyOrganisations() {
      return unwrap(await client.rpc("list_my_organisations"), "list_my_organisations");
    },

    // Seats owned by one Organisation. Admin-gated inside the function: a
    // non-admin gets an empty list rather than an error, which is not a failure.
    async listOrganisationSeats(organisationId) {
      return unwrap(
        await client.rpc("list_organisation_seats", { p_organisation_id: organisationId }),
        "list_organisation_seats",
      );
    },

    // The Flow gauge. Always exactly one row for an admin, even before anything
    // has been published -- so zero rows is a fault, not an empty state.
    async getOrganisationFlowPool(organisationId) {
      const rows = unwrap(
        await client.rpc("get_organisation_flow_pool", { p_organisation_id: organisationId }),
        "get_organisation_flow_pool",
      );
      if (rows.length !== 1) {
        throw new Error(
          `get_organisation_flow_pool must return exactly one row, got ${rows.length}`,
        );
      }
      return rows[0];
    },
  };
}
```

- [ ] **Step 4: Run and confirm it passes**

```bash
node --test tests/console/api.test.mjs
```

Expected: all 6 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add web/console/api.js tests/console/api.test.mjs
git commit -m "feat(console): the enumerated data-access layer

Every read the console can perform is a named function in one file. Reads
throw on failure rather than resolving empty, so a broken read can never
render as a legitimately empty screen.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 4: `session.js` — sign-in and the ticket exchange

**Files:**
- Create: `web/console/session.js`
- Create: `tests/console/session.test.mjs`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `makeSession({ client, functionsUrl, fetchFn, webauthn })` returning `{ signIn(email), signOut(), getSession() }`. `signIn` resolves to the Supabase session object or throws an `Error` whose `.step` is one of `"begin"`, `"assert"`, `"finish"`, `"exchange"`. Task 6 reads `.step` to decide which message to show.

`.step` exists because the three failure modes are meaningfully different to a user, and `"exchange"` is the one this whole slice is built to detect.

- [ ] **Step 1: Write the failing test**

Create `tests/console/session.test.mjs`:

```js
import { test } from "node:test";
import assert from "node:assert/strict";
import { makeSession } from "../../web/console/session.js";

const OPTIONS = { challenge: "abc", rpId: "myclick.camera", allowCredentials: [{ id: "cred-1" }] };
const ASSERTION = { id: "cred-1", response: { signature: "sig" } };

function harness(overrides = {}) {
  const calls = [];
  const fetchFn = async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    if (url.endsWith("/passkey-login-begin")) {
      return { ok: true, json: async () => (overrides.begin ?? OPTIONS) };
    }
    if (url.endsWith("/passkey-login-finish")) {
      return { ok: true, json: async () => (overrides.finish ?? { token_hash: "th-1", type: "email" }) };
    }
    throw new Error(`unexpected url ${url}`);
  };
  const client = {
    auth: {
      verifyOtp: async (args) => {
        calls.push({ verifyOtp: args });
        return overrides.verify ?? { data: { session: { access_token: "at-1" } }, error: null };
      },
      signOut: async () => { calls.push({ signOut: true }); return { error: null }; },
      getSession: async () => ({ data: { session: overrides.current ?? null }, error: null }),
    },
  };
  const webauthn = { get: async () => overrides.assertion ?? ASSERTION };
  const session = makeSession({
    client,
    functionsUrl: "https://example.supabase.co/functions/v1",
    fetchFn,
    webauthn,
  });
  return { session, calls };
}

test("a successful sign-in walks begin, assert, finish, exchange in order", async () => {
  const { session, calls } = harness();
  const result = await session.signIn("Admin@Greenfield.Test ");
  assert.equal(result.access_token, "at-1");
  assert.ok(calls[0].url.endsWith("/passkey-login-begin"));
  assert.ok(calls[1].url.endsWith("/passkey-login-finish"));
  assert.deepEqual(calls[2].verifyOtp, { type: "email", token_hash: "th-1" });
});

test("the email is trimmed and lowercased before it is sent", async () => {
  const { session, calls } = harness();
  await session.signIn("  Admin@Greenfield.Test  ");
  assert.deepEqual(calls[0].body, { email: "admin@greenfield.test" });
});

test("no allowed credentials is a begin failure with a distinguishable step", async () => {
  const { session } = harness({ begin: { ...OPTIONS, allowCredentials: [] } });
  await assert.rejects(
    () => session.signIn("nobody@elsewhere.test"),
    (e) => e.step === "begin" && /no passkey/i.test(e.message),
  );
});

test("a cancelled authenticator is an assert failure, not an exchange failure", async () => {
  const { session } = harness({ assertion: null });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "assert");
});

test("a refused ticket is reported as an exchange failure -- the step this slice exists to detect", async () => {
  const { session } = harness({ verify: { data: { session: null }, error: { message: "Token has expired" } } });
  await assert.rejects(
    () => session.signIn("a@b.test"),
    (e) => e.step === "exchange" && /Token has expired/.test(e.message),
  );
});

test("a finish response with no ticket is a finish failure", async () => {
  const { session } = harness({ finish: { type: "email" } });
  await assert.rejects(() => session.signIn("a@b.test"), (e) => e.step === "finish");
});

test("getSession surfaces an existing session", async () => {
  const { session } = harness({ current: { access_token: "at-existing" } });
  assert.equal((await session.getSession()).access_token, "at-existing");
});
```

- [ ] **Step 2: Run and confirm it fails**

```bash
node --test tests/console/session.test.mjs
```

Expected: FAIL — module not found.

- [ ] **Step 3: Write the module**

Create `web/console/session.js`:

```js
// Passkey sign-in for the browser.
//
// Steps 1-4 exercise machinery the iOS app runs daily. Step 5 -- redeeming the
// one-time ticket that passkey-login-finish returns -- has never run outside
// iOS. That is the step this slice exists to prove, so its failure is reported
// under its own step name rather than folded into a generic sign-in error.
//
// passkey-login-begin requires an email: it uses the address to look up which
// credentials to allow. There is no bare "continue with a passkey" button
// available without changing the edge function.

class SignInError extends Error {
  constructor(step, message) {
    super(message);
    this.name = "SignInError";
    this.step = step;
  }
}

async function postJson(fetchFn, url, body, step) {
  let response;
  try {
    response = await fetchFn(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
  } catch (cause) {
    throw new SignInError(step, `could not reach the server: ${cause.message}`);
  }
  if (!response.ok) {
    throw new SignInError(step, `the server refused the request (${response.status})`);
  }
  return response.json();
}

export function makeSession({ client, functionsUrl, fetchFn, webauthn }) {
  return {
    async signIn(rawEmail) {
      const email = String(rawEmail).trim().toLowerCase();
      if (!email) throw new SignInError("begin", "enter your email address");

      // 1-2. Ask which credentials this address may use.
      const options = await postJson(
        fetchFn, `${functionsUrl}/passkey-login-begin`, { email }, "begin",
      );
      // An unknown address returns well-formed options with an empty list, on
      // purpose, so the page cannot be used to discover who has an account.
      if (!options.allowCredentials || options.allowCredentials.length === 0) {
        throw new SignInError("begin", "no passkey is registered for this device");
      }

      // 3. The authenticator signs the challenge.
      let assertion;
      try {
        assertion = await webauthn.get(options);
      } catch (cause) {
        throw new SignInError("assert", `your device did not complete the request: ${cause.message}`);
      }
      if (!assertion) {
        throw new SignInError("assert", "your device did not complete the request");
      }

      // 4. The server verifies it and hands back a one-time ticket.
      const finished = await postJson(
        fetchFn, `${functionsUrl}/passkey-login-finish`, { assertion }, "finish",
      );
      if (!finished.token_hash) {
        throw new SignInError("finish", "the server verified your device but returned no sign-in ticket");
      }

      // 5. Redeem the ticket for a real, refreshable session. NEVER DONE OUTSIDE
      // iOS. If this fails, that is the finding -- see the design's open risks:
      // the ticket is a magic-link token and may not survive a slow prompt.
      const { data, error } = await client.auth.verifyOtp({
        type: "email",
        token_hash: finished.token_hash,
      });
      if (error) {
        throw new SignInError("exchange", `the sign-in ticket was refused: ${error.message}`);
      }
      if (!data || !data.session) {
        throw new SignInError("exchange", "the sign-in ticket was accepted but no session came back");
      }
      return data.session;
    },

    async signOut() {
      const { error } = await client.auth.signOut();
      if (error) throw new Error(`sign out failed: ${error.message}`);
    },

    async getSession() {
      const { data, error } = await client.auth.getSession();
      if (error) throw new Error(`could not read the session: ${error.message}`);
      return data.session;
    },
  };
}
```

- [ ] **Step 4: Run and confirm it passes**

```bash
node --test tests/console/session.test.mjs
```

Expected: all 7 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add web/console/session.js tests/console/session.test.mjs
git commit -m "feat(console): passkey sign-in and the ticket exchange

The exchange from token_hash to a GoTrue session has never run outside iOS.
It reports failure under its own step name so a refused ticket is
distinguishable from a cancelled authenticator -- that distinction is the
finding this slice is built to produce.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 5: `views.js` — rendering and escaping

**Files:**
- Create: `web/console/views.js`
- Create: `tests/console/views.test.mjs`

**Interfaces:**
- Consumes: row shapes from Task 3.
- Produces: `escapeHtml(value)`, `renderOrganisationList(rows)`, `renderSeatRows(seats)`, `renderFlowGauge(pool)`, `renderNotice({ title, body })`. All return HTML strings. Task 6 assigns them into the DOM.

Views return strings so they are testable under Node with no DOM. **Everything interpolated is escaped** — Organisation names are operator-supplied text and will one day be member emails.

- [ ] **Step 1: Write the failing test**

Create `tests/console/views.test.mjs`:

```js
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  escapeHtml, renderOrganisationList, renderSeatRows, renderFlowGauge, renderNotice,
} from "../../web/console/views.js";

test("escapeHtml neutralises the five dangerous characters", () => {
  assert.equal(escapeHtml(`<script>&"'`), "&lt;script&gt;&amp;&quot;&#39;");
});

test("escapeHtml renders null and undefined as empty, not as the words", () => {
  assert.equal(escapeHtml(null), "");
  assert.equal(escapeHtml(undefined), "");
});

test("an Organisation name containing markup is escaped, not executed", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "<img src=x onerror=alert(1)>", role: "admin", member_count: 3 },
  ]);
  assert.ok(!html.includes("<img"), "raw markup reached the output");
  assert.ok(html.includes("&lt;img"));
});

test("the Organisation list shows the member count and the role", () => {
  const html = renderOrganisationList([
    { organisation_id: "o1", name: "Greenfield Preparatory", role: "admin", member_count: 84 },
  ]);
  assert.ok(html.includes("Greenfield Preparatory"));
  assert.ok(html.includes("84"));
  assert.ok(html.includes("admin"));
  assert.ok(html.includes('data-organisation-id="o1"'));
});

test("an unassigned seat reads as spare rather than showing an empty cell", () => {
  const html = renderSeatRows([
    { licence_id: "l1", product: "photographer", assignee_id: null },
    { licence_id: "l2", product: "streaming", assignee_id: "acc-9" },
  ]);
  assert.ok(html.includes("Spare"));
  assert.ok(html.includes("acc-9"));
});

test("the Flow gauge leads with what remains", () => {
  const html = renderFlowGauge({
    allowance_gb: 200, consumed_gb: 47.3, remaining_gb: 152.7,
    state: "ok", period_start: "2026-07-01", period_end: "2026-08-01",
  });
  assert.ok(html.includes("152.7"));
  assert.ok(html.includes("200"));
});

test("the gauge bar is clamped between 0 and 100 percent", () => {
  const over = renderFlowGauge({
    allowance_gb: 100, consumed_gb: 250, remaining_gb: 0,
    state: "paused", period_start: "2026-07-01", period_end: "2026-08-01",
  });
  assert.ok(over.includes("width: 100%"), "bar overflowed its track");

  const zero = renderFlowGauge({
    allowance_gb: 0, consumed_gb: 0, remaining_gb: 0,
    state: "ok", period_start: "2026-07-01", period_end: "2026-08-01",
  });
  assert.ok(zero.includes("width: 0%"), "a zero allowance must not divide by zero");
});

test("a notice escapes its own content", () => {
  const html = renderNotice({ title: "<b>x</b>", body: "plain" });
  assert.ok(!html.includes("<b>x</b>"));
  assert.ok(html.includes("&lt;b&gt;"));
});
```

The clamp test matters: a zero allowance is a real state before any seat is handed out, and dividing by it would put `NaN` in the style attribute.

- [ ] **Step 2: Run and confirm it fails**

```bash
node --test tests/console/views.test.mjs
```

Expected: FAIL — module not found.

- [ ] **Step 3: Write the module**

Create `web/console/views.js`:

```js
// Pure rendering. Every function returns an HTML string and touches no DOM, so
// the whole of it is testable under Node.
//
// EVERYTHING interpolated goes through escapeHtml. Organisation names are
// operator-supplied text today and these tables will carry member email
// addresses in a later tranche.

export function escapeHtml(value) {
  if (value === null || value === undefined) return "";
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function renderOrganisationList(rows) {
  return rows
    .map(
      (r) => `<li><button type="button" data-organisation-id="${escapeHtml(r.organisation_id)}">
      <span class="name">${escapeHtml(r.name)}</span>
      <span class="meta">${escapeHtml(r.role)} &middot; ${escapeHtml(r.member_count)} members</span>
    </button></li>`,
    )
    .join("");
}

const PRODUCT_LABELS = { photographer: "Photographer", streaming: "Streaming" };

export function renderSeatRows(seats) {
  return seats
    .map((s, i) => {
      const product = PRODUCT_LABELS[s.product] || s.product;
      const held = s.assignee_id
        ? `<td class="id">${escapeHtml(s.assignee_id)}</td>`
        : `<td class="spare">Spare</td>`;
      return `<tr><td>${i + 1}</td><td>${escapeHtml(product)}</td>${held}</tr>`;
    })
    .join("");
}

export function renderFlowGauge(pool) {
  const allowance = Number(pool.allowance_gb) || 0;
  const consumed = Number(pool.consumed_gb) || 0;
  // A zero allowance is a real state before any seat is handed out, so guard the
  // division rather than letting NaN reach a style attribute.
  const raw = allowance > 0 ? (consumed / allowance) * 100 : 0;
  const percent = Math.max(0, Math.min(100, raw));
  return `<div class="big">${escapeHtml(pool.remaining_gb)} GB remaining</div>
    <div class="track"><div class="fill" style="width: ${percent}%"></div></div>
    <div class="nums">
      <span>${escapeHtml(pool.consumed_gb)} GB used of ${escapeHtml(pool.allowance_gb)} GB</span>
      <span>${escapeHtml(pool.period_start)} to ${escapeHtml(pool.period_end)}</span>
    </div>`;
}

export function renderNotice({ title, body }) {
  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(body)}</p>
    </div></div>`;
}
```

- [ ] **Step 4: Run and confirm it passes**

```bash
node --test tests/console/views.test.mjs
```

Expected: all 8 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add web/console/views.js tests/console/views.test.mjs
git commit -m "feat(console): rendering, with everything escaped

Views return HTML strings and touch no DOM, so they test under Node with no
browser. Every interpolated value is escaped -- Organisation names are
operator-supplied and these tables carry member emails in a later tranche.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 6: The page — `index.html`, `console.css`, `main.js`

**Files:**
- Create: `web/console/index.html`
- Create: `web/console/console.css`
- Create: `web/console/main.js`

**Interfaces:**
- Consumes: `makeApi` (Task 3), `makeSession` (Task 4), all five view functions (Task 5), `window.supabase.createClient` (Task 2).
- Produces: the deployable page. Nothing consumes it.

The approved mockup at `docs/engineering/org-portal-console-mockup.html` on `main` is the visual reference. **Copy its token block and its rules verbatim** into `console.css` rather than re-deriving them, then delete the mockup-only rules (`.switcher`, `.screen`).

- [ ] **Step 1: Write `console.css`**

Take `docs/engineering/org-portal-console-mockup.html` from `origin/main`:

```bash
git show origin/main:docs/engineering/org-portal-console-mockup.html > /tmp/console-mockup.html
```

Copy everything between `<style>` and `</style>` into `web/console/console.css`, then remove the `.switcher` and `.switcher button` rules and change `.screen { display: none; }` / `.screen.on { display: block; }` to `[hidden] { display: none !important; }`. Keep every token, including `--accent: #2f6bff`, `--on-accent: #ffffff`, `--accent-text`, `--tint` and `--tint-edge`, in both the light and dark blocks.

- [ ] **Step 2: Write `index.html`**

Create `web/console/index.html`:

```html
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Organisation console - myClick</title>
  <meta name="robots" content="noindex" />
  <link rel="stylesheet" href="console.css" />
</head>
<body>
  <div class="construction">Under construction - this console is not finished and is not open to the public.</div>

  <div class="wrap">
    <section id="screen-signin">
      <h1>Organisation console</h1>
      <p class="lede">Sign in with the passkey on your device.</p>
      <form id="signin-form">
        <label for="email">Email address</label>
        <input id="email" name="email" type="email" required autocomplete="username webauthn" placeholder="you@example.org" />
        <div><button class="btn" id="signin-button" type="submit">Continue</button></div>
      </form>
      <p class="hint">Your email tells us which passkey to ask for. Nothing is sent to you.</p>
      <div id="signin-error"></div>
    </section>

    <section id="screen-picker" hidden>
      <h1>Your Organisations</h1>
      <p class="lede">Pick one to continue.</p>
      <ul class="orglist" id="orglist"></ul>
    </section>

    <section id="screen-org" hidden>
      <div class="topbar">
        <h1 id="org-name"></h1>
        <span class="role" id="org-role"></span>
      </div>
      <p class="lede" id="org-sub"></p>

      <h2>Seats</h2>
      <div id="seats-region">
        <table>
          <thead><tr><th>Seat</th><th>Type</th><th>Held by</th></tr></thead>
          <tbody id="seat-rows"></tbody>
        </table>
      </div>

      <h2>Flow</h2>
      <div class="gauge" id="flow-region"></div>

      <div style="margin-top:48px"><button class="btn quiet" id="signout-button" type="button">Sign out</button></div>
    </section>
  </div>

  <script src="../vendor/supabase-js/supabase.js"></script>
  <script type="module" src="main.js"></script>
</body>
</html>
```

The SDK loads as a classic script so `window.supabase` exists before the deferred module runs.

- [ ] **Step 3: Write `main.js`**

Create `web/console/main.js`:

```js
import { makeApi } from "./api.js";
import { makeSession } from "./session.js";
import {
  renderOrganisationList, renderSeatRows, renderFlowGauge, renderNotice, escapeHtml,
} from "./views.js";

const SUPABASE_URL = "https://gjwsgizrruxhviuffhqj.supabase.co";
const SUPABASE_KEY = "sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD";

const client = window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
const api = makeApi(client);
const session = makeSession({
  client,
  functionsUrl: `${SUPABASE_URL}/functions/v1`,
  fetchFn: (...args) => fetch(...args),
  webauthn: {
    get: async (options) => {
      if (!window.PublicKeyCredential) {
        throw new Error("this browser does not support passkeys");
      }
      return navigator.credentials.get({ publicKey: options });
    },
  },
});

const el = (id) => document.getElementById(id);
const show = (id) => {
  for (const s of ["screen-signin", "screen-picker", "screen-org"]) {
    el(s).hidden = s !== id;
  }
};

// The three sign-in failures read differently to a person, and "exchange" is the
// one this slice exists to detect -- so it says so rather than hiding behind a
// generic message.
const SIGNIN_MESSAGES = {
  begin: {
    title: "No passkey is registered for this device.",
    body: "If you have an account, sign in on the device that holds your passkey. If you do not, ask whoever runs your Organisation to invite you.",
  },
  assert: {
    title: "Your device did not complete the request.",
    body: "The prompt was cancelled or timed out. Try again.",
  },
  finish: {
    title: "We could not verify your device.",
    body: "Your passkey was not accepted. Try again.",
  },
  exchange: {
    title: "Your device was verified, but we could not finish signing you in.",
    body: "The sign-in ticket was refused. Nothing is wrong with your passkey. Try again - if it keeps happening, tell us, because this is the step we are still proving.",
  },
};

async function openOrganisation(row) {
  el("org-name").textContent = row.name;
  el("org-role").textContent = row.role;
  el("org-sub").textContent = `${row.member_count} members - ${row.seat_count} seats`;
  show("screen-org");

  // Each region fails on its own. A broken Flow read must not blank the seats,
  // and neither may render a plausible-looking zero.
  try {
    el("seat-rows").innerHTML = renderSeatRows(await api.listOrganisationSeats(row.organisation_id));
  } catch (e) {
    el("seats-region").innerHTML = renderNotice({
      title: "We could not read your seats.",
      body: `Nothing is shown rather than a list that might be wrong. ${e.message}`,
    });
  }

  try {
    el("flow-region").innerHTML = renderFlowGauge(await api.getOrganisationFlowPool(row.organisation_id));
  } catch (e) {
    el("flow-region").innerHTML = renderNotice({
      title: "We could not read your Flow allowance.",
      body: `Nothing is shown rather than a number that might be wrong. ${e.message}`,
    });
  }
}

async function afterSignIn() {
  let rows;
  try {
    rows = await api.listMyOrganisations();
  } catch (e) {
    el("signin-error").innerHTML = renderNotice({
      title: "We signed you in but could not read your Organisations.",
      body: e.message,
    });
    show("screen-signin");
    return;
  }

  if (rows.length === 0) {
    el("signin-error").innerHTML = renderNotice({
      title: "You are not a member of any Organisation.",
      body: "Ask whoever runs your Organisation to invite you.",
    });
    show("screen-signin");
    return;
  }

  // One Organisation is the common case, so the picker is skipped entirely.
  if (rows.length === 1) {
    await openOrganisation(rows[0]);
    return;
  }

  el("orglist").innerHTML = renderOrganisationList(rows);
  for (const button of el("orglist").querySelectorAll("button[data-organisation-id]")) {
    button.addEventListener("click", () => {
      const row = rows.find((r) => r.organisation_id === button.dataset.organisationId);
      openOrganisation(row);
    });
  }
  show("screen-picker");
}

el("signin-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const button = el("signin-button");
  el("signin-error").innerHTML = "";
  button.disabled = true;
  button.innerHTML = `<span class="spinner"></span>Waiting for your device`;
  try {
    await session.signIn(el("email").value);
    await afterSignIn();
  } catch (e) {
    const message = SIGNIN_MESSAGES[e.step] || {
      title: "We could not sign you in.",
      body: escapeHtml(e.message),
    };
    el("signin-error").innerHTML = renderNotice(message);
  } finally {
    button.disabled = false;
    button.textContent = "Continue";
  }
});

el("signout-button").addEventListener("click", async () => {
  await session.signOut();
  el("email").value = "";
  el("signin-error").innerHTML = "";
  show("screen-signin");
});

// A refresh must not demand Face ID again.
(async () => {
  try {
    if (await session.getSession()) await afterSignIn();
  } catch {
    show("screen-signin");
  }
})();
```

- [ ] **Step 4: Re-run every JavaScript test, including the external-request guard**

```bash
node --test tests/console/
```

Expected: all tests PASS. The guard now walks `web/console/` too; the Supabase URL in `main.js` is on its allow-list and everything else must be same-origin.

- [ ] **Step 5: Check the page parses and the module graph resolves**

```bash
node --check web/console/main.js && echo "main.js parses"
node --input-type=module -e "
import('./web/console/api.js').then(()=>import('./web/console/views.js')).then(()=>import('./web/console/session.js')).then(()=>console.log('all three modules import cleanly'));
"
```

Expected: both lines print.

- [ ] **Step 6: Commit**

```bash
git add web/console/index.html web/console/console.css web/console/main.js
git commit -m "feat(console): the read-only Organisation page

Sign-in, an Organisation picker that is skipped when there is only one, and
a read-only page showing seats and the Flow gauge. Each region fails on its
own so a broken read never renders as a plausible zero.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 7: Deploy and verify on a real device

**Files:** none created. This task deploys and proves.

**Interfaces:**
- Consumes: everything above.
- Produces: the answer to whether the ticket exchange works in a browser.

There is no simulator for this and no way to prove it from a terminal. There is also no preview deployment: any origin other than `https://myclick.camera` fails the assertion check.

- [ ] **Step 1: Confirm the branch is pushed and the SQL function is on staging**

```bash
git push -u origin HEAD
```

Then apply the new function to staging through the Supabase MCP against project `gjwsgizrruxhviuffhqj`, using the exact text of `supabase/schema/functions/list_my_organisations.sql`. Staging has no function-apply runner; deploys hand-relay function files. Verify afterwards:

```sql
select proname, pg_get_function_identity_arguments(oid) as args,
       has_function_privilege('authenticated', oid, 'execute') as authenticated_can_execute,
       has_function_privilege('anon', oid, 'execute') as anon_can_execute
from pg_proc where proname = 'list_my_organisations';
```

Expected: one row, `authenticated_can_execute` true, `anon_can_execute` **false**.

- [ ] **Step 2: Link the Vercel project before deploying**

`vercel` infers the project from the directory name, so an unlinked worktree deploys `web/` to a project called `web` rather than to `myclick-web`.

```bash
cd web
vercel link --project myclick-web
```

Expected: the link is written to `web/.vercel/`. Add `web/.vercel` to `.gitignore` if it is not already ignored, in its own commit.

- [ ] **Step 3: Deploy to production**

```bash
cd web
vercel --prod
```

- [ ] **Step 4: Prove the deploy disturbed nothing that already worked**

```bash
curl -sSI https://myclick.camera/.well-known/apple-app-site-association | grep -i '^content-type'
curl -sS -o /dev/null -w '%{http_code}\n' https://myclick.camera/
curl -sS -o /dev/null -w '%{http_code}\n' https://myclick.camera/join
curl -sS -o /dev/null -w '%{http_code}\n' https://myclick.camera/help
curl -sS -o /dev/null -w '%{http_code}\n' https://myclick.camera/console
```

Expected: `content-type: application/json`, then `200`, `200`, `200`, `200`.

**If the app-site-association content type is anything other than `application/json`, stop immediately and report it.** iOS refuses to create or use passkeys at all when it is served wrong, which would break sign-in on the phone as well as here.

- [ ] **Step 5: Confirm the console page makes no external request**

Open `https://myclick.camera/console/` with the browser network panel recording, and confirm every request is to `myclick.camera` or `gjwsgizrruxhviuffhqj.supabase.co`. Any third-party host is a defect.

- [ ] **Step 6: Carl verifies on his own device**

These need a real authenticator and cannot be automated. Record each verdict on the wave board rather than in chat.

| # | What to do | PASS looks like |
|---|---|---|
| 1 | Open `myclick.camera/console/` | The under-construction bar shows, an email field is there, no Organisation data is visible |
| 2 | Enter an address with no passkey, press Continue | "No passkey is registered for this device" - and nothing that reveals whether the account exists |
| 3 | Enter the real staging address, complete Face ID | The Organisation page appears with its real name |
| 4 | Read the seats and the Flow gauge | They match what staging holds; the gauge leads with what remains |
| 5 | Refresh the page | Still signed in, no second Face ID prompt |
| 6 | Press Sign out, then refresh | Back to sign-in, and the refresh does not restore the session |
| 7 | Sign in from a desktop where the passkey is on the phone | The cross-device QR prompt appears and completes |

**Test 3 is the slice.** If it fails at the exchange step, the page says so explicitly, and that message is the result this whole tranche was built to produce. Report it verbatim rather than working around it — the fallback (signing a short-lived token directly instead of redeeming a magic-link ticket) is a design change, not a patch.

- [ ] **Step 7: Record the outcome**

Author the board tests from the table above and set each verdict:

```bash
python3 scripts/waveboard.py update-row --branch <this branch> \
  --test-text "A-T5:Signing in at myclick.camera/console with a real passkey reaches the Organisation page, and a refresh keeps the session without a second Face ID prompt"
python3 scripts/waveboard.py update-row --branch <this branch> --test "A-T5:Pending"
```

---

## Self-review

**Spec coverage.** Vendored SDK — Task 2. Passkey sign-in including the exchange — Task 4. `list_my_organisations()` — Task 1. Picker skipped at one Organisation — Task 6. Read-only Organisation page with name, seats and Flow — Tasks 5 and 6. Under-construction notice — Task 6. Session survives refresh — Task 6, verified in Task 7. Production domain, unlinked, noindex, staging data — Tasks 6 and 7. Fail-loud with no silent fallback — Task 3 throws, Task 6 renders per-region notices. Every tranche-A item in the design has a task.

**Deliberately not covered, matching the design's "out" list:** every write, the People screen, the member-email read, email delivery, the Organisation profile read, subscription display, mobile layout.

**Type consistency.** `makeApi(client)` in Task 3 is consumed as `makeApi` in Task 6. `makeSession({client, functionsUrl, fetchFn, webauthn})` in Task 4 is constructed with exactly those four keys in Task 6. The column names in Task 1's `returns table` — `organisation_id`, `name`, `role`, `state`, `member_count`, `seat_count`, `assigned_seat_count` — are the ones Task 5 and Task 6 read. Seat fields `licence_id`, `product`, `assignee_id` match `list_organisation_seats`. Flow fields `allowance_gb`, `consumed_gb`, `remaining_gb`, `period_start`, `period_end`, `state` match `get_organisation_flow_pool`. `SignInError.step` values `begin`/`assert`/`finish`/`exchange` are the four keys of `SIGNIN_MESSAGES`.

**Known risk carried from the design, not resolved here.** The ticket in Task 4 step 5 is a magic-link token normally redeemed within seconds. If it expires across a slow authenticator prompt, Task 7 test 3 fails at the exchange step and the fallback is a design change.
