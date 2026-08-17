-- public._organisation_invitation_message_refusal
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_invitation_message_refusal(message)
--   -> NULL when the message may be sent, or the SENTENCE saying why it may not
--
-- A30 (founder decision 2026-08-15). A MESSAGE CONTAINING A WEB ADDRESS IS REFUSED.
--
-- WHY THIS IS NOT PARANOIA. This is administrator free text leaving support@myclick.camera
-- - our DKIM-signed, SPF-aligned sending domain - and arriving in the inbox of somebody
-- who has never heard of us. Escaping stops MARKUP and does nothing about content: "reset
-- your password at http://evil.example" is five perfectly innocent words and a link, and
-- the plain-text half of the mail gets auto-linkified by the reader's client whether we
-- mark it up or not. An Organisation admin is not the threat model on their own; an
-- Organisation admin whose console password was reused on a breached forum is.
--
-- SAME SHAPE AS THE REFUSAL RULES ALREADY IN THE MINT. This returns a sentence rather
-- than raising, exactly as _organisation_seat_reservation_refusal does, so the caller
-- decides whether its refusal is a raise or a returned row. The mint raises: the message
-- is PER BATCH, so a bad one is a fact about the CALL and not about any one address, and
-- the mint's own contract is that only call-level problems raise.
--
-- ===========================================================================
-- WHAT COUNTS AS A WEB ADDRESS, AND WHAT DELIBERATELY DOES NOT
-- ===========================================================================
-- TWO ARMS, and between them they cover everything a mail client will turn blue:
--
--   1. ANY SCHEME. `http://`, `https://`, and also `ftp://`, `data:`... no, not data:
--      - the arm requires `://`, which is what every scheme a client linkifies carries.
--      Written as a scheme SHAPE rather than a list of schemes, because a list is a
--      thing that rots and the shape does not.
--   2. A BARE DOMAIN. One or more dot-separated labels ending in 2-24 letters, not
--      preceded by a character that would make it part of something else. This is the
--      arm that matters: `evil.example` with no scheme is what actually gets linkified,
--      and a check for `http` alone would have been decorative.
--
-- AN EMAIL ADDRESS IS DELIBERATELY ALLOWED. The lookbehind excludes anything preceded by
-- `@`, so `ask admin@greenfield.example` passes. That is a decision and not a hole in the
-- pattern: a school telling parents who to reply to is the commonest legitimate thing
-- this box will ever carry, the founder's decision named URLs, and a mailto: link is a
-- weaker vector than a page that can draw a login form. If that judgement changes, this
-- is the one line to change.
--
-- A BARE IPv4 IS NOT CAUGHT, because the last label must be LETTERS. `192.168.1.1` is not
-- reliably linkified by mail clients and `http://192.168.1.1` is caught by the first arm.
-- Stated so the gap is a decision rather than a surprise.
--
-- IT WILL OCCASIONALLY REFUSE A TYPO, AND THAT IS THE RIGHT TRADE. `photos.Please accept
-- by Friday` - a full stop with the space left out - matches the second arm and is
-- refused. So the refusal QUOTES THE OFFENDING TEXT back, which turns a puzzling rejection
-- into a five-second fix, and it is the reason this rule lives here rather than in a table
-- CHECK: a CHECK can only say `organisation_invitation_message_shape`, which is a refusal
-- nobody can act on.
--
-- IMMUTABLE and pure: no reads, no writes, no clock. Callable from a CHECK if that is ever
-- wanted, though 0130 deliberately does not - see that migration's header.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_invitation_message_refusal(p_message text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
    -- Arm 1: any scheme. Arm 2: a bare domain, with a lookbehind that keeps it from
    -- firing inside an email address or mid-word, and a lookahead that keeps it from
    -- stopping halfway through a longer label.
    c_pattern constant text :=
        '(?:[[:alpha:]][[:alnum:]+.-]*://[^[:space:]]+)'
        || '|(?<![[:alnum:]@._+-])(?:[[:alnum:]][[:alnum:]-]*\.)+[[:alpha:]]{2,24}(?![[:alnum:]-])';
    v_found text;
begin
    if p_message is null or btrim(p_message) = '' then
        return null;
    end if;

    v_found := substring(p_message from c_pattern);
    if v_found is null then
        return null;
    end if;

    -- Trim the punctuation the match may have swallowed at either end, so the sentence
    -- quotes the thing itself and not the comma after it.
    v_found := btrim(v_found, ' .,;:!?()<>"''');
    if v_found = '' then
        return null;
    end if;

    return format(
        'your message looks like it contains a web address (%s). Invitation messages cannot carry links: this email is signed by myClick and goes to people who have never heard of us, and a link in it from anybody but us is exactly what a phishing mail looks like. Take it out and send the address a separate email of your own. If that was not meant to be a link, it may just need a space after a full stop.',
        v_found);
end;
$$;

comment on function public._organisation_invitation_message_refusal(text) is
    'A30 (founder decision 2026-08-15) - returns NULL when an administrator''s invitation message may be sent, or the SENTENCE saying why it may not. Today the one rule is that A MESSAGE CONTAINING A WEB ADDRESS IS REFUSED, because this is admin free text leaving support@myclick.camera - our DKIM-signed domain - to a stranger, escaping stops markup and not content, and the plain-text half is auto-linkified by the reader''s client regardless. Two arms: any `scheme://`, and a bare dot-separated domain ending in 2-24 letters. An EMAIL ADDRESS is deliberately allowed (the lookbehind excludes anything preceded by @) because telling parents who to reply to is the commonest legitimate use of the box; a bare IPv4 is deliberately not caught because the last label must be letters and mail clients do not reliably linkify one. It returns a sentence rather than raising, the same shape as _organisation_seat_reservation_refusal, so the caller decides - invite_organisation_members_by_email raises, because the message is PER BATCH and a bad one is a fact about the call rather than about any address. The sentence QUOTES the offending text, which is why this is a function and not a table CHECK: a CHECK can only name itself, and this rule will occasionally catch a full stop with the space left out.';

-- Pure helper. No client role calls it directly; the mint is its only caller.
revoke all on function public._organisation_invitation_message_refusal(text)
    from public, anon, authenticated;
