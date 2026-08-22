-- 0134_click_server_visible_name.test.sql
--
-- A CLICK MAY CARRY A SERVER-VISIBLE NAME (founder decision 2026-08-18, ADR-0063 Decision 1
-- accepted; §3.5 forward-only, §3.6 the sealed name stays and precedence resolves the pair).
--
-- Contract under test:
--   A. FORWARD-ONLY. A Click created the way every Click has been created until now has NO
--      server-visible name, and nothing gives it one. There is no backfill, and there cannot be:
--      the server never held those names.
--   B. AN ADMIN PUBLISHES ONE, AND ONLY AN ADMIN. update_click sets it; the read reflects it; the
--      sealed name is not disturbed; a member who is not an admin is refused by the SAME predicate
--      that already gates a rename.
--   C. THE SEALED-NAME GUARD KEEPS REFUSING. ADR-0063 §3.6 is explicit that create_click's refusal
--      is not an obstacle to route around. A readable name does NOT buy a way past it — a Click
--      cannot be minted with a readable name and no ciphertext — and click.name is still the
--      non-PII id-stub afterwards.
--   D. NULL AND '' ARE DIFFERENT FACTS, AND THE READ KEEPS THEM APART. "This Click has no
--      server-visible name" must never be indistinguishable from "this Click's server-visible name is
--      the empty string". This is the case that fails the moment anybody writes coalesce() into the
--      read, which is exactly why it is pinned here.
--   E. BLANK IS REFUSED AT THE WRITE, on both paths, and set-and-clear together is refused. No
--      silent store of '', no silent trim to NULL.
--   F. PRECEDENCE, NOT SYNCHRONISATION. A rename on a published Click is NOT an error — the readable
--      name goes on being the name, and the sealed half is re-sealed underneath it. A console can
--      only ever write the readable half, so a "supply both" rule would be one it could not obey.
--   G. CLEARING PUTS IT BACK TO NULL, through its own explicit argument.
--   H. NOTHING RESOLVES THE READABLE NAME FROM click.name. That column still holds real plaintext
--      for pre-0023 Clicks (0024 left it there on purpose), so a Click with no readable name must
--      read back NULL even when click.name is full of one.
--   I. MIGRATION 0024'S TWO LEAKS STAY CLOSED. The case that matters most. 0024 fixed two
--      NON-member-reachable reads that were returning the real Click name; a Click with a published
--      name must not become a way back in. peek_invite is checked behaviourally against BOTH a
--      published name and a planted legacy plaintext, and both functions are checked at the source,
--      because "does not mention the column" is the property that keeps holding after somebody edits
--      them for an unrelated reason.
--   J. THE GRANTS SURVIVED THE DROP-AND-RECREATE. Three functions had to be dropped for the
--      signature and return-type changes. 0018's grant loss left create_account ANON-EXECUTABLE for
--      fourteen migrations; asserted from pg_proc rather than trusted.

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
    v_stranger   uuid := gen_random_uuid();
    v_sealed     uuid;   -- A: the ordinary Click — sealed name, no server-visible name
    v_published  uuid;   -- B: gains a server-visible name
    v_atbirth    uuid;   -- C: sealed AND published in one create call
    v_empty      uuid;   -- D: forced to '' directly, to pin that the read does not coalesce
    v_legacy     uuid;   -- H: click.name planted with a real legacy-looking name
    v_name       text;
    v_is_set     boolean;
    v_ct         text;
    v_backfill   text;
    v_stub       text;
    v_placeholder text;
    v_src        text;
    v_token      text;
    v_raised     boolean;
    v_msg        text;
    v_oid        oid;
    v_n          int;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,     'a51-admin@test.local',    now()),
        (v_member,    'a51-member@test.local',   now()),
        (v_stranger,  'a51-stranger@test.local', now());
    perform pg_temp.become(v_admin);     perform public.create_account('a51-admin@test.local');
    perform pg_temp.become(v_member);    perform public.create_account('a51-member@test.local');
    perform pg_temp.become(v_stranger);  perform public.create_account('a51-stranger@test.local');

    perform pg_temp.become(v_admin);

    -- ==================================================================
    -- A. FORWARD-ONLY. The existing create path yields NO server-visible name.
    -- ==================================================================
    v_sealed := public.create_click(encode('sealed-name'::bytea, 'base64'), 'peer');

    select r.name_server_visible, r.name_server_visible_is_set
      into v_name, v_is_set
      from public.list_my_clicks() r
     where r.click_id = v_sealed;

    assert v_name is null,
        'A: a Click created the ordinary way has no server-visible name, got ' || coalesce(v_name, '<null>');
    assert v_is_set = false,
        'A: name_server_visible_is_set must be false for a Click that has no server-visible name';

    -- And nothing in the migration handed one to it. Asserted over the WHOLE table rather than this
    -- row, because the failure mode being guarded is a backfill somebody adds later "for
    -- consistency", and a backfill would touch every row at once.
    select count(*) into v_n from public.click c where c.name_server_visible is not null;
    assert v_n = 0,
        'A: no Click gains a server-visible name without an explicit write — found ' || v_n;

    -- ==================================================================
    -- B. AN ADMIN PUBLISHES ONE, AND ONLY AN ADMIN.
    -- ==================================================================
    v_published := public.create_click(encode('sealed-grade-3'::bytea, 'base64'), 'school');
    perform public.update_click(p_click_id => v_published, p_name_server_visible => 'Grade 3 Photos');

    select r.name_server_visible, r.name_server_visible_is_set, r.name_ciphertext
      into v_name, v_is_set, v_ct
      from public.list_my_clicks() r
     where r.click_id = v_published;

    assert v_name = 'Grade 3 Photos',
        'B: the published name reads back verbatim, got ' || coalesce(v_name, '<null>');
    assert v_is_set,
        'B: name_server_visible_is_set must be true once a name is published';
    assert v_ct is not null,
        'B: publishing a readable name does not disturb the sealed one — name_ciphertext went missing';
    assert convert_from(decode(v_ct, 'base64'), 'UTF8') = 'sealed-grade-3',
        'B: the sealed name changed when only the server-visible name was set';

    -- A member who is not an admin cannot publish. Same is_admin predicate as a rename.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_member, v_published, false, false, 'active');

    perform pg_temp.become(v_member);
    v_raised := false;
    begin
        perform public.update_click(p_click_id => v_published, p_name_server_visible => 'Something Else');
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'B: a non-admin member published a Click name';
    assert v_msg like '%not an admin%',
        'B: the refusal must come from the is_admin gate, got ' || coalesce(v_msg, '<null>');

    perform pg_temp.become(v_admin);

    -- ==================================================================
    -- C. THE SEALED-NAME GUARD KEEPS REFUSING.
    -- ==================================================================
    -- A readable name does not buy a way past it. This is the assertion that keeps every
    -- phone-created Click sealed; a console needs its own entry point, not this one.
    v_raised := false;
    begin
        perform public.create_click(
            p_name_ciphertext     => null,
            p_category            => 'school',
            p_name_server_visible => 'Gala Evening');
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'C: create_click minted a Click with a readable name and no sealed name — the guard ADR-0063 §3.6 says must keep refusing has been routed around';
    assert v_msg like '%name_ciphertext must be non-empty%',
        'C: the refusal must be 0023''s sealed-name guard, got ' || coalesce(v_msg, '<null>');

    v_raised := false;
    begin
        perform public.create_click(
            p_name_ciphertext     => '   ',
            p_category            => 'school',
            p_name_server_visible => 'Gala Evening');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'C: a whitespace-only ciphertext is still no sealed name';

    -- Both names in ONE create call is the supported shape.
    v_atbirth := public.create_click(
        encode('sealed-gala'::bytea, 'base64'),
        'school'::public.click_category,
        '{}'::public.click_purpose_kind[],
        'Gala Evening');

    select r.name_ciphertext, r.name_server_visible, r.name_needs_backfill
      into v_ct, v_name, v_is_set
      from public.list_my_clicks() r
     where r.click_id = v_atbirth;
    assert v_name = 'Gala Evening',
        'C: a Click minted with both names must read back the published one, got ' || coalesce(v_name, '<null>');
    assert convert_from(decode(v_ct, 'base64'), 'UTF8') = 'sealed-gala',
        'C: a Click minted with both names must keep its sealed one';
    assert v_is_set = false,
        'C: a Click minted with a sealed name does not need a backfill';

    -- click.name is STILL the non-PII id-stub. Migration 0024's invariant: every read that reasons
    -- about what click.name can contain depends on the published name never landing there.
    v_stub := 'Click ' || substr(replace(v_atbirth::text, '-', ''), 1, 4);
    select c.name into v_name from public.click c where c.id = v_atbirth;
    assert v_name = v_stub,
        'C: click.name must stay the non-PII id-stub, got ' || coalesce(v_name, '<null>');

    -- ==================================================================
    -- D. NULL AND '' ARE DIFFERENT FACTS, AND THE READ KEEPS THEM APART.
    --    The empty string is written straight to the table — the RPCs refuse it (case E), and that is
    --    the point: this pins the READ contract, which must survive whatever ends up in the column.
    -- ==================================================================
    v_empty := public.create_click(encode('sealed-empty'::bytea, 'base64'), 'peer');
    update public.click set name_server_visible = '' where id = v_empty;

    select r.name_server_visible, r.name_server_visible_is_set
      into v_name, v_is_set
      from public.list_my_clicks() r
     where r.click_id = v_empty;

    assert v_name is not null,
        'D: the empty string was collapsed into NULL — a reader can no longer tell "no server-visible name" from "named empty"';
    assert v_name = '',
        'D: a Click whose server-visible name IS the empty string must read back as the empty string, got <'
        || coalesce(v_name, 'null') || '>';
    assert v_is_set,
        'D: name_server_visible_is_set must be TRUE for a Click named the empty string — it HAS one';

    -- The other half of the same fact: an existing Click without one still reads NULL / false. The
    -- two rows must not agree, and that is the whole assertion.
    select r.name_server_visible, r.name_server_visible_is_set
      into v_name, v_is_set
      from public.list_my_clicks() r
     where r.click_id = v_sealed;
    assert v_name is null and v_is_set = false,
        'D: an existing Click without a server-visible name must stay NULL / not-set';

    assert (select count(distinct r.name_server_visible_is_set)
              from public.list_my_clicks() r
             where r.click_id in (v_sealed, v_empty)) = 2,
        'D: the two states are indistinguishable through name_server_visible_is_set';

    -- ==================================================================
    -- E. BLANK IS REFUSED AT THE WRITE. Both paths, and set-and-clear together.
    -- ==================================================================
    v_raised := false;
    begin
        perform public.create_click(
            encode('sealed-blank'::bytea, 'base64'),
            'peer'::public.click_category,
            '{}'::public.click_purpose_kind[],
            '   ');
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'E: create_click accepted a blank server-visible name';
    assert v_msg like '%non-blank%',
        'E: create_click''s blank refusal must say so, got ' || coalesce(v_msg, '<null>');

    v_raised := false;
    begin
        perform public.update_click(p_click_id => v_published, p_name_server_visible => '');
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'E: update_click accepted a blank server-visible name';

    -- The blank refusal must NOT have quietly cleared it either.
    select c.name_server_visible into v_name from public.click c where c.id = v_published;
    assert v_name = 'Grade 3 Photos',
        'E: a refused blank write changed the stored name, got ' || coalesce(v_name, '<null>');

    v_raised := false;
    begin
        perform public.update_click(
            p_click_id                  => v_published,
            p_name_server_visible       => 'Both At Once',
            p_clear_name_server_visible => true);
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised, 'E: update_click accepted set-and-clear in one call';

    -- ==================================================================
    -- F. PRECEDENCE, NOT SYNCHRONISATION.
    -- ==================================================================
    -- A rename on a Click with NO published name is untouched.
    perform public.update_click(
        p_click_id        => v_sealed,
        p_name_ciphertext => encode('sealed-renamed'::bytea, 'base64'));
    select r.name_ciphertext into v_ct from public.list_my_clicks() r where r.click_id = v_sealed;
    assert convert_from(decode(v_ct, 'base64'), 'UTF8') = 'sealed-renamed',
        'F: an ordinary rename stopped working';

    -- A rename on a PUBLISHED Click is NOT an error. The readable name goes on being the name and
    -- the sealed half is re-sealed underneath it. A "supply both" rule was considered and rejected
    -- (ADR-0063 §3.6 point 4) precisely because a console could never obey it.
    perform public.update_click(
        p_click_id        => v_published,
        p_name_ciphertext => encode('sealed-grade-4'::bytea, 'base64'));
    select r.name_ciphertext, r.name_server_visible
      into v_ct, v_name
      from public.list_my_clicks() r
     where r.click_id = v_published;
    assert convert_from(decode(v_ct, 'base64'), 'UTF8') = 'sealed-grade-4',
        'F: a rename on a published Click must still re-seal the sealed half';
    assert v_name = 'Grade 3 Photos',
        'F: a rename that said nothing about the readable name must leave it alone, got '
        || coalesce(v_name, '<null>');

    -- And both halves can be written in one call when the caller holds both.
    perform public.update_click(
        p_click_id            => v_published,
        p_name_ciphertext     => encode('sealed-grade-5'::bytea, 'base64'),
        p_name_server_visible => 'Grade 5 Photos');
    select r.name_ciphertext, r.name_server_visible
      into v_ct, v_name
      from public.list_my_clicks() r
     where r.click_id = v_published;
    assert convert_from(decode(v_ct, 'base64'), 'UTF8') = 'sealed-grade-5' and v_name = 'Grade 5 Photos',
        'F: supplying both names in one call must update both';

    -- Category-only updates leave both names alone.
    perform public.update_click(p_click_id => v_published, p_category => 'peer');
    select c.category::text, c.name_server_visible into v_msg, v_name
      from public.click c where c.id = v_published;
    assert v_msg = 'peer' and v_name = 'Grade 5 Photos',
        'F: a category-only update must not touch either name';

    -- ==================================================================
    -- G. CLEARING PUTS IT BACK TO NULL.
    -- ==================================================================
    perform public.update_click(p_click_id => v_published, p_clear_name_server_visible => true);
    select r.name_server_visible, r.name_server_visible_is_set
      into v_name, v_is_set
      from public.list_my_clicks() r
     where r.click_id = v_published;
    assert v_name is null and v_is_set = false,
        'G: clearing must put the Click back to having no server-visible name';

    -- ==================================================================
    -- H. NOTHING RESOLVES THE READABLE NAME FROM click.name.
    -- ==================================================================
    -- Plant a real legacy-looking name in the retired column — 0024's header names three that were
    -- sitting on staging at the time — and clear the ciphertext, which is exactly the shape of a
    -- pre-0023 Click. The readable-name field must stay NULL: those names belong to Clicks whose
    -- members were never part of this decision (ADR-0063 §3.5).
    v_legacy := public.create_click(encode('sealed-legacy'::bytea, 'base64'), 'peer');
    update public.click
       set name = 'Test Class Click', name_ciphertext = null
     where id = v_legacy;

    select r.name_server_visible, r.name_server_visible_is_set, r.name_plaintext_for_backfill
      into v_name, v_is_set, v_backfill
      from public.list_my_clicks() r
     where r.click_id = v_legacy;

    assert v_name is null,
        'H: the readable name was resolved from click.name — legacy plaintext is not a source for it, got '
        || coalesce(v_name, '<null>');
    assert v_is_set = false,
        'H: a legacy Click must not report that it has a server-visible name';
    -- 0024's own member-only re-seal handle is untouched and still does its job.
    assert v_backfill = 'Test Class Click',
        'H: migration 0024''s member-only backfill handle stopped working, got ' || coalesce(v_backfill, '<null>');

    -- ==================================================================
    -- I. MIGRATION 0024'S TWO LEAKS STAY CLOSED.
    -- ==================================================================
    -- v_atbirth carries the published name 'Gala Evening'. Plant a legacy-looking plaintext in
    -- click.name as well, so one peek covers both leaks at once: the plaintext column 0024 closed,
    -- and the new column.
    update public.click set name = 'Test Class 2' where id = v_atbirth;
    v_token := public.create_invite(v_atbirth);

    perform pg_temp.become(v_stranger);
    select p.click_name_placeholder into v_placeholder
      from public.peek_invite(v_token) p;

    v_stub := 'Click ' || substr(replace(v_atbirth::text, '-', ''), 1, 4);
    assert v_placeholder = v_stub,
        'I: peek_invite must still show the derived id-stub, got ' || coalesce(v_placeholder, '<null>');
    assert v_placeholder <> 'Gala Evening',
        'I: peek_invite handed a stranger the published Click name — a new leak of the 0024 shape';
    assert v_placeholder <> 'Test Class 2',
        'I: peek_invite handed a stranger the legacy plaintext name — migration 0024''s leak is back';

    perform pg_temp.become(v_admin);

    -- The source-level half. A behavioural check passes for as long as nobody edits these two
    -- functions; the property that keeps holding is that neither MENTIONS the column at all.
    select pg_get_functiondef(p.oid) into v_src
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'peek_invite';
    assert v_src not like '%name_server_visible%',
        'I: peek_invite now reads the server-visible name — that read is reachable by a non-member';

    select pg_get_functiondef(p.oid) into v_src
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'list_my_people_click_exposure';
    assert v_src not like '%name_server_visible%',
        'I: list_my_people_click_exposure now reads the server-visible name — that read is reachable by a non-member of the Click';

    -- (0024's other half — that neither read returns c.name — is checked behaviourally above for
    --  peek_invite. It is deliberately NOT re-asserted from the source text: both functions carry
    --  "never c.name" in their own comments, and pg_get_functiondef returns those comments, so a
    --  source-text check would match its own warning label and pass for the wrong reason.)

    -- ==================================================================
    -- J. THE GRANTS SURVIVED THE DROP-AND-RECREATE.
    -- ==================================================================
    foreach v_msg in array array['create_click', 'update_click', 'list_my_clicks'] loop
        select p.oid into v_oid
          from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public' and p.proname = v_msg;
        assert v_oid is not null, 'J: ' || v_msg || ' is missing after the drop-and-recreate';
        assert has_function_privilege('authenticated', v_oid, 'EXECUTE'),
            'J: authenticated lost EXECUTE on ' || v_msg;
        assert not has_function_privilege('anon', v_oid, 'EXECUTE'),
            'J: anon gained EXECUTE on ' || v_msg;
    end loop;

    -- Exactly one of each survives. Two overloads is the 0023 hazard: a stale caller keeps reaching
    -- the old door.
    select count(*) into v_n
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('create_click', 'update_click', 'list_my_clicks');
    assert v_n = 3,
        'J: expected exactly one overload of each of the three functions, found ' || v_n;
end;
$$;

rollback;
