-- 0028_list_click_recognised_people.sql
--
-- CLICKS UX WAVE-2, item #6: a member must be able to SEE the recognised PEOPLE in a Click —
-- the persons opted into its recognition roster — as a list DISTINCT from the Click's members
-- (accounts). "There's a CHILD or somebody whose biometrics you control, not a member." Members
-- (accounts, list_click_members / 0027) and recognised people (opted-in persons) are different
-- nouns; the member-list UI shows both as separate sections and must not conflate them.
--
-- WHY a new read (not fetch_roster_ciphertext, 0009): the roster read returns the biometric
-- EMBEDDINGS + their wraps for on-device recognition — it deliberately carries NO display name
-- (names are app-domain metadata, never sealed into the recognition ciphertext). The member-facing
-- list needs the person's NAME, not their template. So this RPC returns, per APPROVED opted-in
-- person, ONE row with: the person id, the `display_name_ciphertext` (0020), and — so the caller
-- can decrypt it WITHOUT a second read — the person's `.group` content-key wrap + its
-- group_key_version_id (the same pair get_pending_approvals/0022 returns for the pending queue).
--
-- THE KEY PRINCIPLE (spec §3, identical to 0022): NO new key material. The person's name is sealed
-- under the person's content key. At opt-in the guardian wrote that content key wrapped under THIS
-- Click's group key (the `.group` content_key_wrap, 0009 / PROTOCOL.md §6.3). Every Click MEMBER
-- holds that group key, so every member can recover the content key and open the name on-device —
-- exactly the audience already entitled to recognise the person; nobody else; the server, neither.
--
-- GATE: is_member (not is_admin). Any member of the Click may see who is recognised in it — the
-- recognition roster is shared by construction (a member matches against it on-device). This mirrors
-- fetch_roster_ciphertext's is_member gate (0009 / §8.3.1): membership-gated access, crypto-gated
-- secrecy beyond that.
--
-- STORAGE: none. This is a READ-shape RPC only — no column added, no data migrated. The name
-- ciphertext (0020) and the `.group` content_key_wrap (0009) already exist; this read joins them
-- over the APPROVED opt-ins.
--
-- THE BASE64 GOTCHAS (spec §5.2; gotcha_postgres_base64_newlines_swift_decode): on READ,
-- encode(bytea,'base64') inserts a newline every 64 chars; the Swift client decodes with
-- .ignoreUnknownCharacters (decodeServerBase64). The ciphertext + wrap go out as base64.
--
-- Conventions (0006 §7.1): SECURITY DEFINER, pinned empty search_path, schema-qualified,
-- EXECUTE authenticated-only. Additive + idempotent.

-- ===========================================================================
-- list_click_recognised_people(click_id) — the opted-in PERSONS + their sealed names
-- ===========================================================================
--
-- One row per APPROVED opted-in person (DISTINCT person — a person has one content key + one name,
-- regardless of how many embedding templates they have). The name is returned as ciphertext (the
-- member decrypts on-device with the content key recovered from the held group key); the `.group`
-- content-key wrap + its version are returned alongside so the member needs no second read. An
-- approved opt-in always has exactly one `.group` wrap under this Click (the guardian wrote it at
-- opt-in, §6.3); if it is somehow absent (a partial opt-in), the LEFT JOIN leaves the wrap columns
-- NULL and the member's device fails closed (a neutral placeholder) rather than blocking the list.
create or replace function public.list_click_recognised_people(p_click_id uuid)
returns table (
    person_id               uuid,
    display_name_ciphertext text,     -- base64 of AES-256-GCM(name) under the person's content key (0020), or NULL for an unconverted legacy row
    name_needs_backfill     boolean,  -- derived: no ciphertext yet (a legacy plaintext row not re-encrypted by its owning client)
    group_key_version_id    uuid,     -- the Click group-key version the content key is wrapped under (the member holds it)
    wrapped_content_key     text,     -- base64 of the person's content key wrapped under that group-key version (the `.group` wrap from opt-in)
    opted_in_at             timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_member(p_click_id) then
        raise exception 'list_click_recognised_people: caller is not a member of %', p_click_id;
    end if;

    return query
        select distinct on (o.person_id)
               o.person_id                                   as person_id,
               encode(p.display_name_ciphertext, 'base64')   as display_name_ciphertext,
               (p.display_name_ciphertext is null)           as name_needs_backfill,
               ckw.group_key_version_id                      as group_key_version_id,
               encode(ckw.wrapped_content_key, 'base64')     as wrapped_content_key,
               o.opted_in_at                                 as opted_in_at
          from public.optin o
          join public.person p
            on p.id = o.person_id
          left join public.content_key_wrap ckw
            on ckw.person_id = o.person_id
           and ckw.wrapped_under = 'group_key'
           and ckw.group_key_version_id in (
               select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
           )
         where o.click_id = p_click_id
           and o.state = 'approved'
         -- DISTINCT ON needs person_id leading the sort; prefer the NEWEST group-key version's wrap
         -- (the live one a removed member can't have) so the returned wrap matches the latest roster.
         order by o.person_id, ckw.group_key_version_id desc nulls last;
end;
$$;

comment on function public.list_click_recognised_people(uuid) is
    'data-model.md §7.5/§7.9 — lists a Click''s APPROVED recognised PEOPLE (the opted-in persons, distinct from members/accounts); is_member-gated. Each person''s display name is returned as BASE64 CIPHERTEXT (0020) with a name_needs_backfill flag; the person''s `.group` content-key wrap + its group_key_version_id are returned alongside so a member (holding that group key) recovers the content key and decrypts the name on-device. The server never returns a readable name.';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon (match 0009/0022 style).
-- ===========================================================================
revoke execute on function public.list_click_recognised_people(uuid) from public, anon;
grant  execute on function public.list_click_recognised_people(uuid) to authenticated;
