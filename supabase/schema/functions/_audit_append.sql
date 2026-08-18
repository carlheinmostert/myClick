-- public._audit_append
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0011_approvals_audit.sql.
-- True-latest definition taken from 0011_approvals_audit.sql, then extended by A41 (0133).

-- ---------------------------------------------------------------------------
-- _audit_append(...) — internal append helper. SECURITY DEFINER, search_path-
-- pinned, no client grant. THE ONLY WRITER of audit_log, which since A41 (0133) is
-- THE ONLY AUDIT LOG.
--
-- ---------------------------------------------------------------------------
-- THE THREE ARGUMENTS A41 ADDED, AND WHY THEY ARE APPENDED RATHER THAN WOVEN IN
-- ---------------------------------------------------------------------------
-- public.organisation_audit_log is gone and its writer is a raise stub. What it carried —
-- an organisation, an invoice number, and the fact that a Seat-Admin may read the row —
-- arrives here as p_organisation_id, p_invoice_number and p_audience.
--
-- They are appended so the twenty-odd Click-side and operator-side calls that predate A41
-- keep working unchanged and unedited. Rewriting them to pass an audience they have always
-- had implicitly would be a large diff that changed no behaviour, and every line of it a
-- chance to mistype one.
--
-- ---------------------------------------------------------------------------
-- HOW THE AUDIENCE IS DECIDED, AND THE ONE CASE THAT REFUSES TO GUESS
-- ---------------------------------------------------------------------------
-- p_audience NULL is not "unknown, pick something". It means "this is one of the two
-- shapes that have exactly one possible audience", and the derivation restates what has
-- been true since 0011 rather than inventing a rule:
--
--   click_id given      -> 'click'.    fetch_audit_log has always returned exactly the
--                                      rows whose click_id matches, to that Click's admins.
--   no click_id         -> 'operator'. No client RPC has ever been able to reach such a
--                                      row: fetch_audit_log filters `click_id = p_click_id`
--                                      and NULL is never equal to anything.
--
-- AN ORGANISATION ROW GETS NO DERIVATION AND RAISES INSTEAD. That is the whole guard. A
-- future writer that names an Organisation but forgets the audience would, under any
-- default, silently land 'operator' — and an operator-audience row is invisible to the
-- school it is about, with nothing said. That is the exact failure mode this codebase
-- refuses. So: name an Organisation, name the audience.
--
-- The consistency checks below are the same rule read from the other end — a 'click' row
-- with no Click and an 'organisation' row with no Organisation are both rows that no
-- reader can return, and a row nobody can read is not an audit entry.
--
-- ---------------------------------------------------------------------------
-- AN ORGANISATION ROW MAY BE 'operator', AND THAT IS NOT A CONTRADICTION
-- ---------------------------------------------------------------------------
-- Audience is a ladder of reach, not a label of ownership. 'operator' on a row carrying an
-- organisation_id means the operator can filter it by Organisation while no Seat-Admin can
-- see it — which is exactly what the pre-A24 history is, and exactly what a future
-- operator-only Organisation event would want. It is the caller's decision, deliberately,
-- and it must be typed out.
-- ---------------------------------------------------------------------------
create or replace function public._audit_append(
    p_click_id        uuid,
    p_action          text,
    p_target_kind     text default null,
    p_target_id       uuid default null,
    p_detail          jsonb default '{}'::jsonb,
    p_audience        public.audit_audience default null,
    p_organisation_id uuid default null,
    p_invoice_number  text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_audience public.audit_audience := p_audience;
begin
    if p_action is null or btrim(p_action) = '' then
        raise exception '_audit_append: action must be non-null';
    end if;

    if v_audience is null then
        if p_organisation_id is not null then
            raise exception
                '_audit_append: action % names organisation % but no audience; an organisation row must say whether its Seat-Admins may read it',
                p_action, p_organisation_id;
        end if;
        v_audience := (case when p_click_id is not null then 'click' else 'operator' end)::public.audit_audience;
    end if;

    if v_audience = 'click' and p_click_id is null then
        raise exception '_audit_append: action % is audience click but names no Click, so no reader could ever return it', p_action;
    end if;
    if v_audience = 'organisation' and p_organisation_id is null then
        raise exception '_audit_append: action % is audience organisation but names no Organisation, so no reader could ever return it', p_action;
    end if;
    if p_invoice_number is not null and p_organisation_id is null then
        raise exception '_audit_append: action % carries an invoice number but names no Organisation', p_action;
    end if;

    insert into public.audit_log
        (click_id, organisation_id, actor_id, action, target_kind, target_id,
         detail, audience, invoice_number)
    values
        (p_click_id, p_organisation_id, auth.uid(), p_action, p_target_kind, p_target_id,
         coalesce(p_detail, '{}'::jsonb), v_audience, p_invoice_number);
end;
$$;

comment on function public._audit_append(uuid, text, text, uuid, jsonb, public.audit_audience, uuid, text) is
    'data-model.md §7.1 / A41 — internal audit append, the only writer of audit_log, which is the only audit log. No client grant. p_audience NULL derives the audience for the two shapes that have exactly one (a Click row is ''click''; a row with no Click is ''operator'', which is what such rows have always been since no client RPC can reach them), and RAISES for a row that names an Organisation, because any default there would silently hide a school''s own row from the school. Refuses a ''click'' row with no Click, an ''organisation'' row with no Organisation, and an invoice number with no Organisation — each of those is a row no reader could return.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _audit_append is internal: revoked from all client roles.
-- ===========================================================================
revoke execute on function public._audit_append(uuid, text, text, uuid, jsonb, public.audit_audience, uuid, text)  from public, anon, authenticated;
