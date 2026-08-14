-- public._list_price
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _list_price(code) -> the EX-VAT list amount for one thing on the rate card
--
-- THE SERVER-SIDE ACCESSOR. list_product_prices is what a screen renders;
-- this is what server-side code asks when it needs one number and has no use for
-- the other twelve columns. get_organisation_billing is its first caller; the
-- order RPC that records what was quoted (docs/organisation-licences-page-design.md
-- §5) will be its second, and that one is the reason this exists at all -- an order
-- must record a price the SERVER decided, never one the browser posted.
--
-- IT READS list_product_prices RATHER THAN CARRYING ITS OWN COPY OF THE FIGURES,
-- and that is the whole design. Two functions each holding "99.00" is two places a
-- price change has to land, and the failure of landing it in one is a console
-- showing R109 over an order recorded at R99 -- a disagreement about money, between
-- two functions, that nothing in the schema would notice. There is exactly one
-- VALUES list in this repository and it is in list_product_prices.
--
-- IT TAKES THE CODE, NOT THE licence_product ENUM, and the reason is that the card
-- is wider than the enum. public.licence_product has two values, both seats; the
-- card also prices four Flow packs and the flat per-GB rate, none of which is a
-- licence and none of which the enum can name. An accessor typed to the enum could
-- not answer "what does 250 GB cost", which is half of what the Licences page asks.
-- The codes are stable machine keys and the test below pins every one of them --
-- renaming a code without updating its callers is the one mistake this shape
-- allows, and that test is what catches it.
--
-- IT RAISES ON AN UNKNOWN CODE. NO SILENT FALLBACK, and here the house rule earns
-- its keep in cash. The alternative shapes both end somewhere worse: returning NULL
-- makes every downstream arithmetic expression NULL, so a school's monthly total
-- silently becomes blank and a console renders "R—" where a number belongs;
-- returning 0 invoices somebody nothing and looks exactly like a legitimately free
-- line. A raise names the missing code, in the failing call, at the moment of the
-- typo, and no money moves.
--
-- plpgsql, because RAISE is the point of it. That also puts it in the plpgsql half
-- of the apply order (scripts/sql_functions.py apply-order), ahead of every
-- `language sql` body -- which is what lets get_organisation_billing, a
-- `language sql` function whose body IS resolved at creation time, call it.
--
-- STABLE: it reads no table today, but it calls a STABLE function, and a function
-- may not claim to be more constant than what it calls.
--
-- Internal: granted to nobody. Every client already has the whole card.
-- ---------------------------------------------------------------------------
create or replace function public._list_price(p_code text)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_amount numeric;
begin
    select p.amount_ex_vat
      into v_amount
      from public.list_product_prices() p
     where p.code = p_code;

    if not found then
        raise exception '_list_price: no price on the rate card for %', p_code;
    end if;

    return v_amount;
end;
$$;

comment on function public._list_price(text) is
    'The server-side accessor for one ex-VAT price off the rate card. It READS list_product_prices rather than carrying its own copy of the figures, because two functions each holding "99.00" is a price change that has to land twice and a console showing one number over an order recorded at another. Takes the stable machine CODE, not the licence_product enum, because the card is wider than the enum -- it also prices four Flow packs and the flat per-GB rate, none of which is a licence. RAISES on an unknown code: NULL would make every downstream total blank and 0 would invoice somebody nothing, and both look like legitimate answers, so it fails loud at the typo instead. Exists chiefly for the order RPC that will record what was quoted -- a recorded price must be one the SERVER decided, never one the browser posted. Internal: granted to nobody; every client already has the whole card.';

revoke all on function public._list_price(text) from public, anon, authenticated;
