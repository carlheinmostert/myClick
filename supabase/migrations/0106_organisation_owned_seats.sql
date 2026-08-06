-- 0106_organisation_owned_seats.sql
--
-- ADR-0055 — a subscription and a seat may be owned by an ORGANISATION rather
-- than by one human account, so a school's licensing outlives whoever bought it.
--
-- owner_id becomes nullable and a check enforces EXACTLY ONE owner. Every
-- existing row keeps its account owner untouched.
--
-- licence gains a product axis. The existing `kind` carries free-vs-paid; the
-- new `product` carries WHAT the seat entitles you to (ADR-0042: the R99
-- photographer licence, or the R49 streaming licence). Existing seats are all
-- capture seats and backfill to 'photographer'.

do $$
begin
  if not exists (select 1 from pg_type t
                  where t.typname = 'licence_product'
                    and t.typnamespace = 'public'::regnamespace) then
    create type public.licence_product as enum ('photographer', 'streaming');
  end if;
end $$;

-- ON DELETE RESTRICT, NOT CASCADE, ON BOTH, AND THAT IS A CORRECTNESS CHOICE.
-- A cascade here would be a seat-destroying path that no function in
-- supabase/schema/functions can see: deleting one organisation row would remove
-- every funding seat without any release, leaving each sponsored parent at
-- status='active', source='school_sponsored' with nothing paying for them and no
-- way back — _release_sponsored_receive needs a licence row to work from, and by
-- then there is none. The organisation lifecycle is modelled as `state`
-- (active/suspended/closed), not as row deletion, and nothing in this slice
-- deletes an organisation, so the cascade bought nothing and cost the invariant.
-- RESTRICT makes the attempt fail loudly instead. Closure is what state='closed'
-- is for.
alter table public.subscription
    add column if not exists organisation_id uuid references public.organisation (id) on delete restrict;

alter table public.licence
    add column if not exists organisation_id uuid references public.organisation (id) on delete restrict,
    add column if not exists product public.licence_product not null default 'photographer';

-- Backfill is implicit in the DEFAULT above; state it for the reader.
update public.licence set product = 'photographer' where product is null;

alter table public.subscription alter column owner_id drop not null;
alter table public.licence      alter column owner_id drop not null;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'subscription_exactly_one_owner') then
    alter table public.subscription add constraint subscription_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'licence_exactly_one_owner') then
    alter table public.licence add constraint licence_exactly_one_owner check (
        (owner_id is not null and organisation_id is null) or
        (owner_id is null and organisation_id is not null)
    );
  end if;
end $$;

create index if not exists subscription_organisation_idx on public.subscription (organisation_id);
create index if not exists licence_organisation_idx      on public.licence (organisation_id);
create index if not exists licence_product_idx           on public.licence (product);

comment on column public.licence.product is
    'ADR-0042 / ADR-0055 — what the seat entitles you to: photographer (R99, shoot and publish, 200 GB of Flow into the pool) or streaming (R49, receive only). Orthogonal to kind, which carries free-vs-paid.';
comment on column public.licence.organisation_id is
    'ADR-0055 — the owning organisation when the seat is institutional. Exactly one of owner_id / organisation_id is set. ON DELETE RESTRICT deliberately: cascading would destroy funding seats without routing them through _release_sponsored_receive, which is the one non-function path that could strand a sponsored entitlement. An organisation is closed by state, never by deletion.';
