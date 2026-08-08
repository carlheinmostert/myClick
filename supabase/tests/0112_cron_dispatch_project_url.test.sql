-- 0112_cron_dispatch_project_url.test.sql
--
-- Contract under test: a cron dispatcher must learn WHICH PROJECT it is running
-- in at runtime, and must fail loud when it cannot.
--
-- THE BUG. All four private.*_from_cron dispatchers carried a literal
-- 'https://<staging-ref>.supabase.co/functions/v1/...'. Canonical function files
-- are applied verbatim to whichever database they are pointed at (ADR-0050), so
-- applying them to PRODUCTION gave production's pg_cron four jobs posting to
-- STAGING's edge functions. Nothing errors in that state: net._http_response
-- records healthy 2xx replies and the only symptom is notices that silently never
-- arrive. It is the same class of failure the fail-loud Vault read two lines above
-- the URL was written to prevent, walking in through the next argument.
--
--   A. NO DISPATCHER CARRIES A PROJECT HOST. Asserted against the shipped
--      definition of all four, because that is the thing that regresses: someone
--      pastes a working URL back in while debugging. Re-bake a literal and this
--      fails on that function by name.
--   B. ALL FOUR RESOLVE THROUGH private.edge_function_url. A is satisfied by
--      deleting the URL argument entirely, so A alone is not enough.
--   C. THEY STILL POST. A and B are both satisfied by a function that no longer
--      calls net.http_post at all, which would be a silent stop rather than a fix.
--   D. THE HELPER FAILS LOUD WITH NO SECRET SET. The whole point: never a default
--      project. A fallback would reintroduce the bug wearing a comment that says
--      it was deliberate.
--   E. THE HELPER REFUSES A VALUE THAT IS NOT AN HTTPS ORIGIN, so a pasted bare
--      project ref raises by name instead of producing a URL pg_net posts into
--      the void.
--
-- No edge function is called anywhere in this file. D and E exercise the helper
-- directly and both end in a raise, so nothing reaches net.http_post.

begin;

do $$
declare
    v_dispatchers text[] := array[
        'private.dispatch_account_notices_from_cron()',
        'private.dispatch_approval_notifications_from_cron()',
        'private.dispatch_stream_notifications_from_cron()',
        'private.drain_stream_blob_r2_deletions_from_cron()'
    ];
    v_fn      text;
    v_def     text;
    v_raised  boolean;
    v_msg     text;
    v_url     text;
    v_vault   boolean;
begin
    -- Guard against a VACUOUS file. An exception handler cannot tell "raised for
    -- the right reason" from "function does not exist", and a `like` assertion on
    -- a null definition is null, not false. Assert everything is present first.
    assert to_regprocedure('private.edge_function_url(text)') is not null,
        'setup: private.edge_function_url is missing; cases B, D and E would pass vacuously';
    foreach v_fn in array v_dispatchers loop
        assert to_regprocedure(v_fn) is not null,
            'setup: ' || v_fn || ' is missing; cases A, B and C would pass vacuously';
    end loop;

    foreach v_fn in array v_dispatchers loop
        v_def := pg_get_functiondef(to_regprocedure(v_fn));

        -- A. No project host anywhere in the shipped body. This is deliberately a
        --    search for the HOST SUFFIX rather than for one project's ref: pasting
        --    production's ref back in would be just as wrong as pasting staging's,
        --    and an assertion naming only the staging ref would miss it.
        assert v_def not like '%.supabase.co%',
            'A: ' || v_fn || ' has a project host baked into its body; it will post to that '
            || 'project whichever database it is applied to';

        -- B. It resolves at runtime instead. Without this, deleting the url
        --    argument outright would satisfy A.
        assert v_def like '%private.edge_function_url(%',
            'B: ' || v_fn || ' does not resolve its URL through private.edge_function_url';

        -- C. And it still actually dispatches. Without this, a function that no
        --    longer posts at all satisfies both A and B — a silent stop, which is
        --    the failure mode this whole file exists to rule out.
        assert v_def like '%net.http_post%',
            'C: ' || v_fn || ' no longer calls net.http_post';
    end loop;

    -- D and E. The helper's fail-loud contract.
    --
    -- Vault is provided by the platform, not by this repo's migrations, so a
    -- database without it is possible. Where it exists the contract is proved by
    -- RUNNING the helper, which is the real assertion; where it does not, it is
    -- proved against the shipped text, which still fails if the raise is deleted.
    -- Neither branch can pass vacuously.
    v_vault := to_regclass('vault.decrypted_secrets') is not null;

    if v_vault then
        -- No APP_FUNCTIONS_BASE_URL row exists in this transaction, so the helper
        -- must refuse. If it ever gains a default project it will return a URL
        -- here instead, and the first assertion catches exactly that.
        v_raised := false;
        v_msg    := '';
        v_url    := null;
        begin
            v_url := private.edge_function_url('send-account-notices');
        exception when others then
            v_raised := true;
            get stacked diagnostics v_msg = message_text;
        end;
        assert v_raised,
            'D: edge_function_url returned ' || coalesce(v_url, '<null>')
            || ' with no APP_FUNCTIONS_BASE_URL in Vault — it fell back to a default project';
        assert v_msg like '%APP_FUNCTIONS_BASE_URL%',
            'D: it raised, but not by name, so an operator cannot tell what to set: ' || v_msg;

        -- E. A value that is not an https origin is refused rather than
        --    concatenated into a URL. Set it inside this transaction; the whole
        --    file rolls back, so no secret survives.
        perform vault.create_secret('gjwsgizrruxhviuffhqj', 'APP_FUNCTIONS_BASE_URL',
                                    '0112 test — rolled back');
        v_raised := false;
        v_msg    := '';
        v_url    := null;
        begin
            v_url := private.edge_function_url('send-account-notices');
        exception when others then
            v_raised := true;
            get stacked diagnostics v_msg = message_text;
        end;
        assert v_raised,
            'E: a bare project ref was accepted and built into ' || coalesce(v_url, '<null>');
        assert v_msg like '%APP_FUNCTIONS_BASE_URL%',
            'E: it raised, but not by name: ' || v_msg;

        -- And the positive control, without which D and E would both pass on a
        -- helper that raises unconditionally and can never resolve anything.
        perform vault.update_secret(
            (select s.id from vault.secrets s where s.name = 'APP_FUNCTIONS_BASE_URL'),
            'https://gjwsgizrruxhviuffhqj.supabase.co/');
        v_url := private.edge_function_url('send-account-notices');
        assert v_url = 'https://gjwsgizrruxhviuffhqj.supabase.co/functions/v1/send-account-notices',
            'D/E control: a valid base URL did not resolve to the expected function URL, got '
            || coalesce(v_url, '<null>');
    else
        v_def := pg_get_functiondef(to_regprocedure('private.edge_function_url(text)'));
        assert v_def like '%APP_FUNCTIONS_BASE_URL%',
            'D: edge_function_url does not read APP_FUNCTIONS_BASE_URL';
        assert v_def like '%raise exception%',
            'D: edge_function_url has no raise, so a missing base URL would not fail loud';
        assert v_def not like '%.supabase.co%',
            'D: edge_function_url has a default project baked in, which is the bug it exists to fix';
        raise notice '0112: vault.decrypted_secrets is absent; D and E asserted structurally';
    end if;

    raise notice '0112 cron dispatch project url: all assertions passed';
end $$;

rollback;
