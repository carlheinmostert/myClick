#!/usr/bin/env bash
# Apply the migrations in supabase/migrations/ that a live database is missing.
#
# This is the sibling of scripts/apply-schema-functions.sh and is meant to be READ the same
# way: same refusal grammar, same DRY_RUN, same prove-it-afterwards ending.
#
# It is NOT its equal on connection posture, and this header used to claim it was. Section (c)
# below -- the target-identity gate, with the production denylist, --require-staging, the libpq
# redirect refusals and the world pin -- exists only here. The function applier has ONE of those
# teeth (an unconditional production denylist) and no allowlist. In the deploy that is enough,
# because the migration plan step runs FIRST with --require-staging against the same
# TARGET_DB_URL and fails the whole job before a function is touched; a HAND-RUN of the function
# applier has only the denylist, which is stated in its own header rather than implied here.
#
# WHY THIS EXISTS
#
# Until this landed, applying a migration to staging was a human act -- somebody remembering,
# at the right moment, to relay a file by hand before a deploy tag went out. The reason given
# for keeping it human was real: migration 0111_signup_trial_reset_for_existing_accounts grants
# the trial that publish_stream_blob and authorize_stream_upload then ENFORCE, so functions
# arriving first cut real accounts off at the shutter.
#
# But that reason is an ORDERING requirement, and ordering is the one thing a pipeline does
# better than a person. So the property is kept and the manual step is not: migrations apply
# FIRST, in one place, in filename order, and the function apply's existing "refuse while
# anything is missing" guard becomes the proof that this script did its job.
#
# WHY NOT `supabase db push`
#
# The CLI compares supabase_migrations.schema_migrations.VERSION against filename ordinals.
# On these projects version holds a hand-relay timestamp (20260808123123) for 112 rows and a
# bare ordinal for 8 more, so the CLI sees ~120 remote versions with no local match and either
# refuses or offers to replay almost the entire history into a live database. --include-all
# does not override it (verified on CLI 2.90.0). This script keys on the ledger NAME column
# via the same two-pass matcher the function apply uses, which is the only column that
# survives the mixed history.
#
# USAGE
#   TARGET_DB_URL=postgres://... scripts/apply-migrations.sh
#   TARGET_DB_URL=postgres://... DRY_RUN=1 scripts/apply-migrations.sh
#   TARGET_DB_URL=postgres://... scripts/apply-migrations.sh --require-staging
#   TARGET_DB_URL=postgres://... scripts/apply-migrations.sh --from-zero      # LOCAL ONLY
#
# DRY_RUN=1 runs every gate, prints the plan and the versions it would stamp, applies NOTHING.
#
# --from-zero is enforced, not merely advised: the URL's host must be `localhost`, `::1` or a
# literal 127.x loopback ADDRESS (digits and dots only -- `127.something.example.com` is a name
# that resolves wherever its owner likes, and it is refused), so a hosted project, a Supabase
# branch and a restored production copy are all refused without having to be named. It also
# needs the three environment deviations supabase-sql-tests.yml applies (grant
# supabase_auth_admin to postgres; create schema private; the
# private.dispatch_stream_notifications_from_cron stub) -- without them a stock `supabase
# start` stack dies at 0072_get_account_id_by_email.sql with "must be owner of table users".
# The stack's STORAGE service must also be running: 0043_stream_blobs_storage_bucket.sql
# inserts into storage.buckets, and a config.toml with `[storage] enabled = false` fails there.
# A stock `supabase start` has it; a hand-trimmed config for a throwaway stack may not.
#
# ENVIRONMENT
#   TARGET_DB_URL       required. No default, and this script will not guess one.
#   DRY_RUN             1 = plan only. Default 0.
#   APPLIED_BY          value written to schema_migrations.created_by. Default the script name.
#                       The workflow passes "ci:ios-deploy:<tag>" so a CI relay is
#                       distinguishable forever from Carl's 103 hand-relayed rows.
#   EXPECTED_WORLD_ID   optional. When set, public.world.id must equal it or this refuses.
#                       See "TARGET IDENTITY" below.
#   PLAN_OUT            optional path. The machine-readable plan (one filename per line) is
#                       copied there before anything is applied.

set -euo pipefail

cd "$(dirname "$0")/.."

DRY_RUN="${DRY_RUN:-0}"
APPLIED_BY="${APPLIED_BY:-apply-migrations.sh}"
MIG_DIR="supabase/migrations"

# The two project refs are already in plain text throughout this repo (supabase/README.md,
# supabase/schema/README.md, supabase-sql-tests.yml). They are identifiers, not credentials.
PROD_REF="wmfunnzchykqkkeuqmev"
STAGING_REF="gjwsgizrruxhviuffhqj"

REQUIRE_STAGING=0
FROM_ZERO=0
for arg in "$@"; do
  case "$arg" in
    --require-staging) REQUIRE_STAGING=1 ;;
    --from-zero)       FROM_ZERO=1 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

# Declared once, up front, so every early exit cleans up. Empty values are harmless to rm -f.
LEDGER=""; LEDGER2=""; PLAN=""; VERSIONS=""; BUNDLE=""
cleanup() { rm -f "$LEDGER" "$LEDGER2" "$PLAN" "$VERSIONS" "$BUNDLE" 2>/dev/null || true; }
trap cleanup EXIT

say()  { printf '%s\n' "$*"; }
step() { printf '\n=== %s ===\n' "$*"; }
die()  { printf '\nREFUSING: %s\n' "$*" >&2; exit 1; }

# Counting lines is load-bearing here -- "how many migrations are pending" decides whether
# anything is applied at all -- so it gets a function rather than an idiom.
#
# NOT `grep -c '' f || echo 0`: on an EMPTY file grep prints 0 AND exits 1, so the fallback
# fires as well and the count comes back as the two-line string "0\n0". That then fails
# `[ "$N" = "0" ]`, and the idempotent case -- the single most common run this script will
# ever have -- walks straight past its own early exit. Found by running it.
#
# NOT `wc -l` either: it counts newlines, so a final line with no trailing newline is not
# counted. awk END{print NR} counts records, is exact for both shapes, and exits 0 on empty.
count_lines() { awk 'END { print NR }' "$1"; }

if [ -z "${TARGET_DB_URL:-}" ]; then
  die "TARGET_DB_URL is empty. This script has no default connection and will not guess one."
fi

# -X ignores ~/.psqlrc so a developer's local settings cannot change what a deploy does.
psql_q() { psql -X -q -t -A -v ON_ERROR_STOP=1 -c "$1" "$TARGET_DB_URL"; }

# ---------------------------------------------------------------------------------------
# (a) The tree must describe what ships
# ---------------------------------------------------------------------------------------
#
# NOT `$(git status --porcelain ... 2>/dev/null)`. When git cannot answer -- no .git, a
# corrupt index, git not on PATH -- it prints nothing to stdout and exits non-zero, and an
# empty capture inside `[ -n ... ]` reads as CLEAN. The gate then reports a tidy tree it never
# saw, and the only tell is the empty parentheses in "matches HEAD ()". That is a silent
# fallback on a load-bearing gate. Take the status and the exit code separately, and refuse on
# an answer git did not give.
step "a. working tree"
if ! TREE="$(git status --porcelain -- supabase/ 2>&1)"; then
  say "$TREE"
  die "git could not report the state of supabase/. This gate exists to guarantee that what
  is about to be applied is what is reviewable in git; it cannot pass on a question git
  refused to answer."
fi
if [ -n "$TREE" ]; then
  git status --short -- supabase/
  die "supabase/ has uncommitted changes. Commit them first, so what is applied is what is
  reviewable in git. A migration is a historical event -- it must be describable by a commit."
fi
if ! HEAD_SHA="$(git rev-parse --short HEAD 2>&1)"; then
  say "$HEAD_SHA"
  die "git could not resolve HEAD, so there is no commit to describe this apply."
fi
say "clean -- supabase/ matches HEAD ($HEAD_SHA)."

[ -d "$MIG_DIR" ] || die "$MIG_DIR does not exist. A missing directory is not an empty one."

# ---------------------------------------------------------------------------------------
# (b) FILENAME HYGIENE -- the apply order is the filename order, so the names must be sound
# ---------------------------------------------------------------------------------------
# Delegated to the gate that already owns this question and already runs on every PR. It
# matters more here than it did for `supabase db reset`: filename byte order is literally
# this script's apply order, and a name that does not match the house scheme sorts somewhere
# nobody predicted. The one sanctioned duplicate (0065, register decision 7) is allowlisted
# there and needs nothing special here -- this script keys every decision on the FULL STEM,
# never on the four-digit number, so two files sharing an ordinal are simply two files.
step "b. filename hygiene"
python3 scripts/check-migration-ordinals.py \
  || die "migration filenames failed the ordinal gate (see above). Apply order is filename
  order, so a malformed name is an unpredictable apply position."

# CONTENT hygiene, and it belongs next to the filename gate because it protects the same
# promise. Section (g) below runs each file with `psql -1`, and every claim this script makes
# about failure -- rolled back in full, not recorded, resume at the file that failed -- is
# true only while one file is one transaction. A `commit;` inside a migration ends that
# transaction early and psql says NOTHING: the half before it commits, the rest runs in
# autocommit, and a later error leaves the file half-applied AND unrecorded, so the next run
# replays it from the top and fails forever. No migration in git does this today; nothing
# stopped the next one from doing it. Also caught on every PR by migration-hygiene.yml.
python3 scripts/sql_functions.py lint-migrations \
  || die "a migration is not safe to apply as ONE transaction (see above). This script's
  rollback guarantee -- and the resume-where-it-failed behaviour that depends on it -- only
  holds while every file is exactly one transaction."

# ---------------------------------------------------------------------------------------
# (c) TARGET IDENTITY -- production must be unreachable, not merely discouraged
# ---------------------------------------------------------------------------------------
# The workflow gates on the tag prefix and holds the connection string only on the `staging`
# environment. Those gate what the PIPELINE BELIEVES IT IS DOING. This gates what the
# CONNECTION STRING ACTUALLY IS, which is the failure the other two cannot see: a secret
# rotated to the wrong value, a hand-run with the wrong variable exported.
#
#   - naming production is refused ALWAYS, with no flag that turns it off;
#   - --require-staging (which the deploy passes) additionally requires the staging ref, so
#     CI cannot reach any database except that one;
#   - --from-zero refuses BOTH, because creating a ledger from nothing is a local-stack act.
#
# Nothing about the connection string is ever printed, including on refusal.
step "c. target identity"

# The HOST the URL actually resolves to. Everything that GRANTS access is matched against
# this, never against the whole string, and the asymmetry is deliberate:
#
#   DENYLIST (production)  matched over the WHOLE string. Over-refusal is free -- the worst
#                          case is a refused run that names production somewhere harmless.
#   ALLOWLIST (staging,    matched against the HOST ONLY. Over-acceptance is the whole danger,
#   local)                 and a substring test over the whole string grants on text that
#                          decides nothing: `postgres://db.example.com/postgres
#                          ?application_name=gjwsgizrruxhviuffhqj` names the staging ref in a
#                          parameter while connecting somewhere else entirely.
#
# ONE deliberate exception to host-only allowlist matching: the shared Supavisor pooler
# (*.pooler.supabase.com), which is the only IPv4 path to a Supabase branch and therefore the
# path a GitHub-hosted runner (IPv4-only) must take to reach staging. On the pooler the host
# names no project at all -- the USERNAME carries the project ref (postgres.<ref>), and
# Supavisor ROUTES BY that suffix. Unlike a query parameter, the username decides where the
# connection lands, so for that one host shape it is identity, not decoration, and the staging
# allowlist below reads it. The production denylist is untouched by this: it still runs first,
# over the WHOLE string, so a pooler URL naming production anywhere is refused before any
# allowlist logic sees it.
url_host() {
  local u="$1"
  case "$u" in
    *://*) u="${u#*://}" ;;
    *) printf ''; return ;;
  esac
  u="${u%%/*}"; u="${u%%\?*}"; u="${u%%#*}"   # authority only
  case "$u" in *@*) u="${u##*@}" ;; esac      # drop userinfo (last @ wins, per libpq)
  case "$u" in                                # drop the port; keep bracketed IPv6 intact
    \[*\]*) u="${u%%\]*}"; u="${u#\[}" ;;
    *:*)    u="${u%%:*}" ;;
  esac
  printf '%s' "$u"
}

# The USERNAME the URL carries, parsed with the same authority rules as url_host: the
# authority is what sits before the first /, ? or #; the LAST @ delimits userinfo from host
# (per libpq); the username is the userinfo before the first ':'. Empty when the URL carries
# no userinfo at all -- and empty ends with nothing, so absence fails closed below.
url_user() {
  local u="$1"
  case "$u" in
    *://*) u="${u#*://}" ;;
    *) printf ''; return ;;
  esac
  u="${u%%/*}"; u="${u%%\?*}"; u="${u%%#*}"   # authority only
  case "$u" in
    *@*) u="${u%@*}" ;;                       # userinfo (everything before the last @)
    *) printf ''; return ;;
  esac
  printf '%s' "${u%%:*}"                      # username: userinfo before the first ':'
}
DB_HOST="$(url_host "$TARGET_DB_URL")"
DB_USER="$(url_user "$TARGET_DB_URL")"

# The authority's HOST PART: after the scheme, before the first /, ? or #, with the userinfo
# dropped at the LAST @ (libpq's rule). Parsed here rather than reusing url_host because
# url_host deliberately drops the port, and the port separator is what hides a comma list
# (`a:5432,b:5432` truncates to `a`). This one keeps the whole thing so the comma is visible.
URL_HOSTPART="$TARGET_DB_URL"
case "$URL_HOSTPART" in *://*) URL_HOSTPART="${URL_HOSTPART#*://}" ;; esac
URL_HOSTPART="${URL_HOSTPART%%/*}"; URL_HOSTPART="${URL_HOSTPART%%\?*}"
URL_HOSTPART="${URL_HOSTPART%%#*}"
case "$URL_HOSTPART" in *@*) URL_HOSTPART="${URL_HOSTPART##*@}" ;; esac

# PERCENT-ENCODING IN THE PARTS THAT DECIDE THE DESTINATION, and this runs BEFORE the
# production denylist rather than beside it, because the denylist is the thing it defeats.
#
# libpq percent-decodes the URI's AUTHORITY, not only its query string. It was already refused
# in the query (a decoded `%68ost=` is `host=`); the host, the port and the username were not
# checked at all, and all three decode. Demonstrated against a real database on 2026-08-13:
# `l%6Fcalhost`, `127.0.0.1:5584%32` and `postgre%73` all connect exactly as their decoded
# forms. So `wmfunnzchykqkkeuqme%76.<domain>` is production's ref written in a way the denylist
# below -- which matches literal text over the whole string -- cannot see. The script's own
# docstring says naming production "is refused ALWAYS, with no flag that turns it off"; one
# `%76` turned it off.
#
# Refused rather than decoded, for the same reason as everything else in this section: a check
# that re-implements somebody else's parser is a check that is wrong the first time that parser
# changes. Scoped to the HOST PART and the USERNAME because those are the two things that route
# a connection -- the pooler routes by username -- and NOT to the whole URL, because a password
# may legitimately need percent-encoding and a password decides nothing about where the
# connection lands.
case "$URL_HOSTPART$DB_USER" in
  *%*)
    die "TARGET_DB_URL percent-encodes its host, port or username. libpq DECODES those before
  it connects, so the string this script checks and the database psql reaches would be
  different -- which is how a production project ref gets past a denylist that reads literal
  text. Nothing in this pipeline needs an encoded authority; give it in plain form." ;;
esac

case "$TARGET_DB_URL" in
  *"$PROD_REF"*)
    die "the connection string names the PRODUCTION project. Migrations go to staging only;
  production is HOLD. There is no flag that permits this." ;;
esac
say "not production."

# A URL with no host is not a connection this script is willing to make. libpq would fill the
# gap from PGHOST/PGPORT/PGUSER, which means the identity checks below would be inspecting a
# string while psql connects somewhere the string never mentioned -- `TARGET_DB_URL=postgres://`
# with PGHOST set passes every text check ever written. The script's own opening promise is
# that it "has no default connection and will not guess one"; deferring to the environment IS
# guessing one.
[ -n "$DB_HOST" ] || die "TARGET_DB_URL names no host, so libpq would resolve the target from
  PGHOST/PGPORT/the environment instead. Every identity check below reads the connection
  string; a string that does not say where it points cannot be checked. Give the full URL."

# ---------------------------------------------------------------------------------------
# REDIRECT VECTORS -- everything below decides on the URL's parsed AUTHORITY; libpq does not
# ---------------------------------------------------------------------------------------
# The allowlist reads the host (and, on the pooler, the username) that url_host/url_user parse
# out of the authority. libpq honours several other things that change where the connection
# actually LANDS, and every one of them leaves the checks reading one database's name while
# psql talks to another. That is not a weaker version of the `?application_name=` case the
# comment above dismisses -- these DECIDE the destination, which is precisely the property the
# host-only match was chosen for.
#
# Each was demonstrated against this script before it was refused here:
#
#   hostaddr=            overrides the host for the TCP connection while leaving `host` in
#                        place for TLS/SNI, so a correctly-named URL reaches a different server.
#   PGHOSTADDR           the ENVIRONMENT twin of the same thing, and it applies even when the
#                        URL names a host. Refusing hostaddr= in the string while ignoring the
#                        variable that means exactly it is a gate with a door beside it.
#   ?host= / ?port=      a query parameter of the same name as a URI component OVERRIDES the
#                        component: libpq parses the authority into its option array and the
#                        query pass then overwrites those entries. So the authority can name
#                        staging while `?host=127.0.0.1&port=59999` lands somewhere else --
#                        which also walks straight through --from-zero's local-host gate, in
#                        the direction that replays the ENTIRE chain into whatever answers.
#   host-a,host-b        libpq accepts a comma-separated list and tries each in turn. The
#                        authority parse reports the FIRST; the connection may land on the
#                        SECOND.
#   %-encoding           libpq percent-DECODES a query keyword before matching it, so `%68ost=`
#                        is `host=`. Rather than decode here and re-open the question, an
#                        encoded query is refused outright -- nothing in this pipeline needs one.
#
# All are refused rather than modelled. None has a use here, and a check that has to emulate
# libpq's parser is a check that is wrong the first time libpq changes.
case "$TARGET_DB_URL" in
  *hostaddr=*)
    die "TARGET_DB_URL carries hostaddr=, which redirects the connection away from the host
  named in the URL. Refusing: the host is the only thing the checks below can trust." ;;
esac

if [ -n "${PGHOSTADDR:-}" ]; then
  die "PGHOSTADDR is set in the environment. It does to the connection exactly what the
  hostaddr= this script already refuses does -- it redirects the TCP connection away from the
  host named in the URL, even when the URL names one -- so every identity check below would be
  reading a string while psql connected somewhere else. Unset it and re-run."
fi

# URL_HOSTPART -- the authority with the port kept and the userinfo dropped -- is parsed at the
# top of this section, because the percent-encoding refusal there needs it too.
case "$URL_HOSTPART" in
  *,*)
    die "TARGET_DB_URL names MORE THAN ONE host. libpq tries them in order and connects to
  whichever answers first, while the checks below can only read one of them. A deploy must
  know which database it changed. Give exactly one host." ;;
esac

# The query string, checked key by key. `?` may legitimately carry sslmode and friends; it may
# not carry a key that decides the destination.
URL_QUERY=""
case "$TARGET_DB_URL" in *\?*) URL_QUERY="${TARGET_DB_URL#*\?}" ;; esac
if [ -n "$URL_QUERY" ]; then
  case "$URL_QUERY" in
    *%*)
      die "TARGET_DB_URL's query string is percent-encoded. libpq decodes a query keyword
  before it matches it, so an encoded key is a key this check cannot see. Nothing in this
  pipeline needs one -- give the parameters in plain form." ;;
  esac
  # -f so a query value containing * or ? cannot glob against the working directory; IFS=&
  # so the split is on parameter boundaries and nothing else. die() exits, so the loop never
  # needs to restore them on the refusing path.
  OLD_IFS="$IFS"
  set -f
  IFS='&'
  for kv in $URL_QUERY; do
    case "${kv%%=*}" in
      host|hostaddr|port)
        die "TARGET_DB_URL carries a '${kv%%=*}=' query parameter. In a libpq URI that
  parameter OVERRIDES the value parsed from the authority, so the host this script checks and
  the host psql connects to would be different strings. Refusing: the authority must be the
  whole answer." ;;
    esac
  done
  IFS="$OLD_IFS"
  set +f
fi

if [ "$FROM_ZERO" = "1" ]; then
  # A two-name denylist was the wrong shape here. From-zero creates a ledger out of nothing
  # and replays the ENTIRE chain, so the property that makes it safe is not "this is not one
  # of the two projects I happen to know about" -- it is "this is a throwaway stack on this
  # machine". Stated as the positive property, a restored production copy, a Supabase branch
  # and a colleague's database are all refused without having to be named.
  # url_host has already unwrapped [::1] to ::1, so the bracketed form is not a pattern here.
  #
  # `127.*` WAS NOT THAT PROPERTY. It is a glob over a hostname, and `127.evil.example.com`
  # matches it -- a DNS name that resolves anywhere its owner likes, and it walked straight in:
  # the verdict line read "--from-zero: local host (127.evil.localhost)" and the run went on to
  # CREATE THE LEDGER on that host, which is the first step of replaying all 122 files into it.
  # So the loopback branch is matched as an ADDRESS and not as a prefix: after `127.` there may
  # be digits and dots and nothing else, which no hostname carrying a letter or a hyphen can
  # satisfy. `localhost` and `::1` are matched exactly for the same reason (`localhost.evil.com`
  # was already refused, but only by luck of pattern order).
  case "$DB_HOST" in
    localhost|::1) say "--from-zero: local host ($DB_HOST)." ;;
    127.*)
      case "$DB_HOST" in
        *[!0-9.]*)
          die "--from-zero targets host '$DB_HOST'. It begins with '127.' but it is a NAME, not
  a loopback address -- a name resolves to whatever its owner points it at, and from-zero
  creates a migration ledger out of nothing and replays the ENTIRE chain into whatever answers.
  Give the address itself (127.0.0.1)." ;;
      esac
      say "--from-zero: local host ($DB_HOST)." ;;
    *) die "--from-zero targets host '$DB_HOST', which is not a local one. From-zero creates a
  migration ledger out of nothing and replays the ENTIRE chain; it is for a throwaway stack
  you started yourself, never a hosted project, a branch, or a restored copy of one." ;;
  esac
fi

if [ "$REQUIRE_STAGING" = "1" ]; then
  # ANCHORED TO SUPABASE'S OWN NAMESPACE, not a substring of the host.
  #
  # `*"$STAGING_REF"*` reads as "the host names the staging project", and it does not: it is
  # satisfied by ANY host with the ref somewhere in it, so `gjwsgizrruxhviuffhqj.evil.example.com`
  # printed "host names the staging project ref" and connected to a database that has nothing to
  # do with staging. The ref only means something as a LABEL inside `supabase.co`, which is where
  # Supabase puts it (`db.<ref>.supabase.co`), so that is what is required -- the ref as its own
  # dot-delimited label, under the domain that issues it. Anybody can put the ref in a hostname
  # they own; nobody else can put it under supabase.co.
  #
  # This cannot reach production either way (production's host does not carry the staging ref),
  # so it is a wrong-database gate rather than a production gate -- which is exactly what tooth 4
  # is for, and the reason the comment above calls over-acceptance "the whole danger".
  case "$DB_HOST" in
    "$STAGING_REF.supabase.co"|*".$STAGING_REF.supabase.co")
      say "host names the staging project ref." ;;
    *.pooler.supabase.com)
      # The Supavisor pooler: the host is shared infrastructure and names no project, so the
      # ref is read from the URL's username, which is what actually routes the connection
      # (see the comment above url_host). Accepted iff the username ends with ".<staging
      # ref>"; anything else -- including no userinfo at all -- is refused.
      case "$DB_USER" in
        *".$STAGING_REF") say "Supabase pooler host; the username routes to the staging project ref." ;;
        *) die "--require-staging was passed and the host is the shared Supabase pooler, where
  the USERNAME's project suffix decides which database the connection lands on -- and this
  URL's username does not route to the staging project ref. Refusing rather than guessing
  which database this is. If staging's pooler username legitimately looks different, that is
  a fact worth establishing deliberately -- fix the secret or the check, do not remove the
  flag." ;;
      esac ;;
    *) die "--require-staging was passed but the connection string's HOST is neither
  '<staging ref>.supabase.co' nor a subdomain of it, and is not the shared Supabase pooler.
  Carrying the ref SOMEWHERE in the host is not enough -- any host can be named to contain it
  -- so the ref is required as its own label under supabase.co. Refusing rather than guessing
  which database this is. If staging's connection string legitimately looks different, that is
  a fact worth establishing deliberately -- fix the secret or the check, do not remove the
  flag." ;;
  esac
fi

# The identity checks above read the connection STRING. This one reads the DATABASE. ADR-0051
# says one deployment is exactly one world, and 0091_world_singleton's own header explains why
# it exists: in the restored-dump case the world id is the only thing separating a staging
# ciphertext from a production slot. A URL can be right and the data behind it wrong; only
# this catches that.
#
# Armed by EXPECTED_WORLD_ID being set, and it says out loud when it is not -- it is an extra
# tooth on top of the tag gate, the `staging` environment and the ref checks, never a
# replacement for them.
if [ -n "${EXPECTED_WORLD_ID:-}" ]; then
  # TWO QUERIES, because one cannot answer both questions. The single query this replaces was
  # `select ... from public.world where to_regclass('public.world') is not null`, which reads
  # as "return nothing if the table is absent" and does not behave that way: Postgres resolves
  # every relation in a statement at PARSE time, so a missing public.world aborts the whole
  # query rather than returning no rows. The `|| die` then reported "could not read
  # public.world" -- which sounds like a connection fault -- and the "no world row" message
  # below, written for exactly this case, could never fire. Ask whether the table is there,
  # then ask what is in it.
  WORLD_REL="$(psql_q "select coalesce(to_regclass('public.world')::text, '');")" \
    || die "could not ask the target whether public.world exists."
  [ -n "$WORLD_REL" ] || die "EXPECTED_WORLD_ID is set, but the target has no public.world
  TABLE at all -- so it has not had 0091_world_singleton, and it is not a database this
  deployment has ever migrated. An unidentifiable database is not the database anyone thinks
  it is."
  WORLD="$(psql_q "select coalesce((select id::text from public.world limit 1), '');")" \
    || die "could not read public.world from the target."
  [ -n "$WORLD" ] || die "EXPECTED_WORLD_ID is set, but public.world exists and is EMPTY.
  An unidentifiable database is not the database anyone thinks it is."
  [ "$WORLD" = "$EXPECTED_WORLD_ID" ] || die "the target's world id is not the expected one.
  This connection string reaches a database holding somebody else's world."
  say "world id matches EXPECTED_WORLD_ID."
elif [ "$FROM_ZERO" = "1" ]; then
  say "world pin: not applicable to --from-zero (public.world does not exist until 0091)."
else
  say "world pin: NOT ARMED -- EXPECTED_WORLD_ID is unset."
  say "  The tag gate, the staging environment and the ref checks above all still stand. This"
  say "  extra tooth is the one that catches what they cannot see: a correctly-named staging"
  say "  URL in front of restored production data. Set vars.STAGING_WORLD_ID on the repo and"
  say "  the deploy passes it through automatically."
fi

# ---------------------------------------------------------------------------------------
# (d) THE LEDGER -- three distinguishable states, three different answers
# ---------------------------------------------------------------------------------------
# "table absent", "table present but empty" and "partially applied" are three different facts
# and the log has to say which. Only the third is a normal automated run.
step "d. ledger"
LEDGER_EXISTS="$(psql_q "select coalesce(to_regclass('supabase_migrations.schema_migrations')::text, '');")" \
  || die "could not query the target at all. The connection failed before any check ran."

# Set when --from-zero met a database with no ledger table AND DRY_RUN forbade creating one.
# Everything downstream that would have READ the ledger has to be told, because the table it
# reads does not exist -- and asking Postgres for a missing relation is a parse error, not an
# empty result, so it cannot be papered over with a to_regclass guard inside the query.
LEDGER_ABSENT=0

if [ "$FROM_ZERO" = "1" ]; then
  if [ -z "$LEDGER_EXISTS" ]; then
    # DRY_RUN CREATED IT. The header promises "DRY_RUN=1 runs every gate, prints the plan and
    # the versions it would stamp, applies NOTHING", and this section sat AHEAD of the DRY_RUN
    # exit in (f), so `DRY_RUN=1 --from-zero` wrote a schema and a table and then announced
    # that nothing was applied. Creating a ledger is the most consequential thing this script
    # does to an empty database -- it is what turns "some database" into "a database with a
    # migration history" -- and a flag whose entire purpose is to look without touching is the
    # last place it belongs.
    if [ "$DRY_RUN" = "1" ]; then
      say "no ledger table -- DRY_RUN, so it is NOT created (a real run would create it)."
      LEDGER_ABSENT=1
    else
      say "no ledger table -- creating it (--from-zero)."
      psql -X -q -v ON_ERROR_STOP=1 "$TARGET_DB_URL" <<'SQL' \
        || die "could not create the migration ledger."
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (
  version         text not null primary key,
  statements      text[],
  name            text,
  created_by      text,
  idempotency_key text unique,
  rollback        text[]
);
SQL
    fi
  else
    say "ledger table already present."
  fi
else
  [ -n "$LEDGER_EXISTS" ] || die "supabase_migrations.schema_migrations does not exist on the
  target. 'No ledger table' is a different fact from 'no rows', and neither is 'nothing
  missing'. This is not a database with a migration history, so it is not the database anyone
  thinks it is."
fi

# The ledger's shape is not the same everywhere. The hosted projects carry six columns
# (version, statements, name, created_by, idempotency_key, rollback) because the Supabase MCP
# `apply_migration` tool wrote them; a ledger the CLI created locally carries three. Read the
# real shape and write what is actually there, rather than assuming and failing on an INSERT.
# `name` is the one column that is NOT optional -- the whole matcher keys on it, so a ledger
# without it cannot be reasoned about at all.
LEDGER_COLS="version, name"
#
# NOT `[ "$(psql_q ...)" != "0" ]`. Inside `[ ]` the command substitution's EXIT STATUS is
# thrown away and only its output is tested, so a query that FAILED prints nothing, and ""
# != "0" is TRUE -- every column reports PRESENT, including on the `has_col name || die` line
# that is declared non-optional, whose die then never fires. That is the same silent fallback
# gate (a) refuses for `git status`, in the same script: a check must not pass on an answer it
# did not get. Take the output and the status separately and refuse on the status.
has_col() {
  local out rc
  set +e
  out="$(psql_q "select count(*) from information_schema.columns
                 where table_schema = 'supabase_migrations'
                   and table_name   = 'schema_migrations'
                   and column_name  = '$1';")"
  rc=$?
  set -e
  [ "$rc" = "0" ] \
    || die "could not ask the target whether supabase_migrations.schema_migrations has a
  '$1' column (psql exited $rc). The ledger INSERT is built from that answer, so there is
  nothing safe to do with a question the database did not answer."
  case "$out" in
    ''|*[!0-9]*) die "the column check for '$1' returned '$out', which is not a count." ;;
  esac
  [ "$out" != "0" ]
}
LEDGER="$(mktemp)"
if [ "$LEDGER_ABSENT" = "1" ]; then
  # There is no table to probe and no rows to read. Report the shape a real run WOULD create
  # (see the CREATE TABLE above), and leave the ledger file empty -- which is the truth: a
  # database with no ledger has no migration history, and --from-zero is the one mode that
  # treats that as "everything is pending" rather than as a refusal.
  LEDGER_COLS="version, name, statements, created_by"
  say "ledger columns a real run would write: $LEDGER_COLS"
  say "0 ledger row(s) -- the table does not exist yet."
else
  has_col name || die "supabase_migrations.schema_migrations has no 'name' column. That column is
  how every migration in git is matched to its ledger row; without it there is nothing to
  compare and no safe way to decide what to apply."
  if has_col statements; then LEDGER_COLS="$LEDGER_COLS, statements"; fi
  if has_col created_by; then LEDGER_COLS="$LEDGER_COLS, created_by"; fi
  say "ledger columns written: $LEDGER_COLS"

  psql_q "select name from supabase_migrations.schema_migrations order by version;" > "$LEDGER" \
    || die "could not read supabase_migrations.schema_migrations from the target."
fi

if [ ! -s "$LEDGER" ] && [ "$FROM_ZERO" != "1" ]; then
  die "the migration ledger read returned NO ROWS. 'No rows' is not 'nothing to do' --
  refusing to apply the entire chain to a database whose migration history cannot be read.
  If this really is an empty database, that is a --from-zero run and a deliberate one."
fi
[ "$LEDGER_ABSENT" = "1" ] || say "$(count_lines "$LEDGER") ledger row(s) read."

# ---------------------------------------------------------------------------------------
# (e) PLAN -- which files, in what order, and is the set safe to apply unattended
# ---------------------------------------------------------------------------------------
# stdout of migration-plan is bare filenames; the narrative goes to stderr and straight into
# the deploy log. Exit 2 is either of the two gates that make this safe to run with nobody
# watching -- the missing set must be a contiguous TAIL, and every LEDGER ROW must be explained
# by a file or an explicit declaration. See the long comment above migration_plan() in
# sql_functions.py for why position alone is not enough.
step "e. plan"
PLAN="$(mktemp)"
if [ "$FROM_ZERO" = "1" ] && [ ! -s "$LEDGER" ]; then
  say "--from-zero against an empty ledger: every migration is pending."
  ( cd "$MIG_DIR" && LC_ALL=C ls -1 ./*.sql ) | sed 's#^\./##' | LC_ALL=C sort > "$PLAN"
else
  set +e
  python3 scripts/sql_functions.py migration-plan --ledger "$LEDGER" > "$PLAN"
  PLAN_RC=$?
  set -e
  case "$PLAN_RC" in
    0) ;;
    2) die "the plan is not safe to apply unattended (the refusal above says which gate --
  contiguity, or a ledger row no migration file explains). Nothing was applied. This needs a
  human to look, which is the whole point of the gate." ;;
    *) die "could not build the migration plan (exit $PLAN_RC)." ;;
  esac
fi

N="$(count_lines "$PLAN")"

# PLAN_OUT lets a caller keep the machine-readable plan after this exits -- the deploy uses it
# to decide whether the FUNCTION plan can run yet on a plan-only tag. Written on every path
# that reaches here, including the nothing-to-do one, so an empty file means "nothing pending"
# and a missing file means "the plan never got built", which are different facts.
if [ -n "${PLAN_OUT:-}" ]; then
  cp "$PLAN" "$PLAN_OUT" || die "could not write PLAN_OUT ($PLAN_OUT)."
  say "plan written to $PLAN_OUT"
fi

if [ "$N" = "0" ]; then
  step "result"
  say "nothing to apply -- the target already has every migration in git."
  say "This is the idempotent case and it is a SUCCESS, not a no-op to be suspicious of."
  exit 0
fi

# ---------------------------------------------------------------------------------------
# (f) VERSION ALLOCATION -- what goes in schema_migrations.version
# ---------------------------------------------------------------------------------------
# A 14-digit UTC stamp, one distinct second per file, ascending in filename order.
#
# The obvious alternative -- reuse the filename's ordinal, '0113' -- is wrong, and not
# subtly. `version` is TEXT and the primary key, so ordering is lexicographic: '0' (0x30)
# sorts before '2' (0x32), and '0113' would therefore file the NEWEST migration ahead of every
# timestamped row back to 2026-06-18. `order by version` -- the exact query the function apply
# runs -- would then report an order that is not merely imprecise but inverted. It also
# collides outright: '0065' is ALREADY a version on staging, and both 0065_revoke_capture.sql
# and 0065_stream_notification_delivery.sql would derive it. The timestamp form is indifferent
# to that duplicate; the two files get two distinct seconds and are told apart by stem.
#
# The clock is read off the DATABASE rather than the runner, which removes runner skew
# entirely. The result must still sort strictly after everything already in the ledger.
#
# An earlier form did that with `greatest(now, max(to_timestamp(version)) + 1s)` and running it
# found two things wrong. First, to_timestamp has to PARSE every 14-digit version, and a
# 14-digit string is not necessarily a timestamp: a ledger holding '20260618179532' aborts the
# whole query with "date/time field value out of range" from a row that has nothing to do with
# the migration being applied. Second, parse-and-take-the-max SILENTLY ABSORBS a bad row -- a
# version far in the future would shift the base forward and nobody would ever be told.
#
# Both are answered below without giving up the greatest(): the parse is made incapable of
# raising (to_date is lenient, make_time gets regex-constrained fields, junk yields NULL), and
# the absorption is bounded and announced -- an hour of drag is refused, and any drag at all
# is printed. The text comparison that cannot fail on malformed data is kept as the final
# assertion on top.
#
# `name` is the FULL FILE STEM. That matters beyond tidiness: it is what pass 1 of the
# matcher -- the exact, unambiguous pass -- consumes. Every row this script writes is
# therefore matched on the strong pass forever, and pass 2 stays what it now is: a closed,
# written-down record of the hand-relay era that never gains an entry.
# THE BASE IS THE LATER OF THE CLOCK AND THE LEDGER, and that is not a detail. Allocating one
# second per file leaves the newest version up to N-1 seconds AHEAD of the wall clock, so a
# run starting inside that window mints a first version that does not sort last and refuses
# itself. Minting purely from the clock made that a dead zone the length of the previous
# batch. It is not hypothetical -- it fired on the resume leg of this branch's own failure
# test, one second after the run before it, which is precisely the unattended case the whole
# branch exists to serve. Continuing the sequence from the ledger removes the window instead
# of documenting it.
#
# The parse is exception-free BY CONSTRUCTION, which is what the earlier greatest()+to_timestamp
# shape got wrong. `to_date` on the 8-digit date part is lenient (it rolls 20260230 over rather
# than raising), and `make_time` is fed hour/minute/second the regex has already constrained to
# 00-23 / 00-59 / 00-59, so neither can abort the query the way to_timestamp did on
# '20260618179532'. A 14-digit version that is NOT a real timestamp simply yields NULL, the
# base falls back to the clock, and the assertion below then catches it by NAME.
step "f. versions"

CLOCK="$(psql_q "select to_char(date_trunc('second', (now() at time zone 'utc')), 'YYYYMMDDHH24MISS')
                     || '|' ||
                        to_char(date_trunc('second', (now() at time zone 'utc')) + interval '1 hour',
                                'YYYYMMDDHH24MISS');")" \
  || die "could not read the clock from the target."
NOW_S="${CLOCK%%|*}"
HORIZON="${CLOCK#*|}"

if [ "$LEDGER_ABSENT" = "1" ]; then
  MAX14=""     # no table, so nothing to continue from; the base is the clock alone.
else
  MAX14="$(psql_q "select coalesce(max(version), '')
                   from supabase_migrations.schema_migrations
                   where version ~ '^[0-9]{14}\$';")" \
    || die "could not read the newest ledger version from the target."
fi

# A bound on how far the ledger may drag the base forward. Seconds ahead is another apply that
# just finished; an HOUR ahead is not, and absorbing it would push every future version out
# with it, permanently. Compared as text, which is exact at fixed width 14 and cannot fail on
# malformed data.
if [ -n "$MAX14" ] && [ "$MAX14" \> "$HORIZON" ]; then
  die "the ledger's newest version ($MAX14) is more than an hour ahead of the target's clock
  ($NOW_S). Continuing the sequence from it would push every version this pipeline ever mints
  out with it. Either that row is not a real timestamp, or the database clock is wrong. Both
  need a human."
fi
if [ -n "$MAX14" ] && [ ! "$MAX14" \< "$NOW_S" ]; then
  say "ledger's newest version ($MAX14) is at or ahead of the clock ($NOW_S) -- continuing the
  sequence from it rather than from the clock."
fi

# MAX14 IS PASSED IN RATHER THAN RE-READ. It used to be selected twice -- once into the shell
# for the two bounds checks above, and again inside this query for the base -- which is two
# reads of a table another applier may commit to in between, so the value the checks passed and
# the value the base used were not guaranteed to be the same row. One read, one value, and as
# a side effect this query no longer names the ledger at all, which is what lets it run on the
# DRY_RUN --from-zero path where the table does not exist yet.
VERSIONS="$(mktemp)"
psql -X -q -t -A -v ON_ERROR_STOP=1 -v n="$N" -v maxv="$MAX14" -f - "$TARGET_DB_URL" > "$VERSIONS" <<'SQL' \
  || die "could not allocate migration versions from the target."
with maxv as (
  select nullif(:'maxv', '') as v
),
parsed as (
  select case
           when v ~ '^[0-9]{8}([01][0-9]|2[0-3])[0-5][0-9][0-5][0-9]$'
           then to_date(substr(v, 1, 8), 'YYYYMMDD')
                + make_time(substr(v, 9, 2)::int, substr(v, 11, 2)::int, substr(v, 13, 2)::numeric)
         end as ts
  from maxv
),
base as (
  select greatest(date_trunc('second', (now() at time zone 'utc')),
                  coalesce(ts + interval '1 second', '-infinity'::timestamp)) as b
  from parsed
)
select to_char(b + make_interval(secs => g), 'YYYYMMDDHH24MISS')
from base, generate_series(0, (:'n')::int - 1) as g
order by g;
SQL

[ "$(count_lines "$VERSIONS")" = "$N" ] \
  || die "version allocation returned $(count_lines "$VERSIONS") value(s) for $N file(s)."

# Still asserted separately rather than trusted from the query above. With the base computed
# from the ledger this can now only fire when MAX14 is 14 digits but NOT a real timestamp --
# the parse yielded NULL, the base fell back to the clock, and the junk row still sorts last.
# Which is exactly the row a human needs named.
FIRST_V="$(head -1 "$VERSIONS")"
if [ -n "$MAX14" ] && [ ! "$FIRST_V" \> "$MAX14" ]; then
  die "the first version this run would mint ($FIRST_V) does not sort after the newest version
  already in the ledger ($MAX14). Every new row must sort at the END of the history, so this
  will not write one that does not. Since the base is taken from the ledger whenever the
  ledger is ahead, this means $MAX14 is 14 digits but NOT a real timestamp, so nothing could
  be continued from it. That row needs a human."
fi

# Strictly increasing, and none of them already taken. The INSERT carries no ON CONFLICT, so a
# collision would abort the run anyway -- this just names the problem before any write, rather
# than after a partial one. ON CONFLICT DO NOTHING here would be the worst bug available: a
# migration applied and not recorded.
PREV=""
while IFS= read -r v; do
  if [ -n "$PREV" ] && [ ! "$v" \> "$PREV" ]; then
    die "allocated versions are not strictly increasing ($PREV then $v)."
  fi
  PREV="$v"
done < "$VERSIONS"

if [ "$LEDGER_ABSENT" = "1" ]; then
  TAKEN=0      # there is no table, so no version in it can be taken.
else
  TAKEN="$(psql_q "select count(*) from supabase_migrations.schema_migrations
                   where version = any(string_to_array('$(paste -sd, - < "$VERSIONS")', ','));")" \
    || die "could not check the allocated versions against the ledger."
fi
[ "$TAKEN" = "0" ] || die "$TAKEN allocated version(s) already exist in the ledger."

say "$N version(s) allocated: $(head -1 "$VERSIONS") .. $(tail -1 "$VERSIONS")"
say "created_by: $APPLIED_BY"

if [ "$DRY_RUN" = "1" ]; then
  step "result"
  say "DRY_RUN=1 -- stopping here. Nothing was applied."
  paste -d' ' "$VERSIONS" "$PLAN" | while IFS= read -r l; do say "  would stamp $l"; done
  exit 0
fi

# LEDGER_ABSENT is only ever set on the DRY_RUN branch above, which has already exited. Stated
# as an assertion rather than left as a fact about the control flow, because everything below
# this line INSERTS into a table whose existence that flag denies.
[ "$LEDGER_ABSENT" = "0" ] || die "internal: reached the apply with no ledger table. Nothing was
  applied. This is a bug in this script, not a state of the target."

# ---------------------------------------------------------------------------------------
# (g) APPLY -- ONE TRANSACTION PER MIGRATION, ledger row inside that same transaction
# ---------------------------------------------------------------------------------------
# The function apply bundles the whole canonical set into ONE transaction, and that is right
# there: every one is a CREATE OR REPLACE, so rolling the whole set back and re-running it
# costs nothing. Migrations are the opposite. Three of the ten currently pending carry one-shot
# data backfills, and ADR-0050 is explicit that a backfill "must never be re-run blindly". A
# batch-wide transaction would discard six committed migrations to undo a failure in the
# seventh and force exactly that re-run on the next attempt. It would also hold DDL locks on
# account / membership / licence for the length of the whole batch against a database serving
# the dev app.
#
# So: per file, `-1` AND ON_ERROR_STOP=1 together. `-1` alone does NOT roll back -- psql
# carries on past the error and commits what survived, which is the half-applied state this is
# supposed to make impossible.
#
# The ledger INSERT is inside the migration's own transaction. That is what makes the failure
# semantics honest: files 1..k-1 are committed AND recorded, file k is rolled back AND not
# recorded, and the next run resumes at k because the ledger describes exactly what happened.
#
# The `\echo >>> <file>` marker is the same trick the function apply uses: psql reports errors
# with a line number into the stream it was handed, which corresponds to no file anyone can
# open. The last marker printed names the culprit.
step "g. apply"
say "applying $N migration(s), one transaction each"

APPLIED=0
i=0
while IFS= read -r f; do
  i=$((i + 1))
  v="$(sed -n "${i}p" "$VERSIONS")"
  stem="${f%.sql}"
  path="$MIG_DIR/$f"
  [ -f "$path" ] || die "the plan listed a file that does not exist: $path"

  # A dollar-quote tag for the file body we store in `statements`. Random, and verified absent
  # from the body, so no migration can terminate its own literal early.
  tag="mclmig$(openssl rand -hex 8)"
  if grep -qF "\$$tag\$" "$path"; then
    die "generated dollar-quote tag collides with the contents of $f. Re-run."
  fi

  # A SECOND, DIFFERENT tag, for the DO block that guards against a concurrent applier.
  # Dollar quoting does not nest by tag depth -- it ends at the next occurrence of the SAME
  # tag -- so a DO body quoted with $tag$ is terminated by the first $tag$ literal INSIDE it,
  # and the rest of the block is parsed as bare SQL. That is not theoretical: it is what this
  # did on the first run, failing on 0001 with "trailing junk after numeric literal" because
  # the migration's own stem had become a statement. The guard's body and the literals inside
  # it must never share a tag.
  gtag="mclgrd$(openssl rand -hex 8)"

  # The body is not the only thing that goes inside a dollar-quoted literal. The FILE STEM and
  # APPLIED_BY do too -- and APPLIED_BY carries the deploy TAG NAME, which is the one value
  # here that a person types. Checking the body alone left two literals whose contents were
  # never compared against the tag that quotes them. A 16-hex-digit tag makes a collision
  # vanishingly unlikely rather than impossible, and "vanishingly unlikely" is not the standard
  # a gate is held to when the check costs one `case`.
  for t in "$tag" "$gtag"; do
    case "$stem$APPLIED_BY$v" in
      *"\$$t\$"*)
        die "the generated dollar-quote tag \$$t\$ occurs in the file stem or in APPLIED_BY,
  so the SQL literal it quotes would end early. Re-run (the tags are random), or take that
  string out of the tag name." ;;
    esac
  done

  BUNDLE="$(mktemp)"
  {
    # --- serialise against any other applier, and re-check the ledger under that lock ------
    #
    # The plan was built from a ledger read minutes ago. Two deploy tags pushed close together
    # run two schema jobs, both read the ledger before either commits, and both plan the same
    # files: the version stamps differ by a second so there is no primary-key collision to
    # save us, and a migration written idempotently at the DDL level -- which the house rule
    # REQUIRES -- commits twice. A one-shot data backfill then runs twice, which ADR-0050 says
    # must never happen, and the run that did it reports total success.
    #
    # pg_advisory_xact_lock is taken FIRST, so it is held for this file's whole transaction
    # and released by the commit or the rollback -- there is no lock to leak and no session to
    # keep alive across psql invocations. The second run blocks here, and by the time it gets
    # in, the row it was told did not exist does. So the check is repeated INSIDE the lock,
    # where the answer cannot change underneath it, and refuses loudly rather than re-applying.
    # (The workflow also gives the schema job a fixed concurrency group, so two runs normally
    # queue rather than race. This is the tooth that does not depend on that being configured.)
    printf '\\echo >>> serialising %s\n' "$f"
    printf 'do $%s$ begin\n' "$gtag"
    # perform, not select: a bare select prints a one-row result table into the deploy log for
    # every migration, which is noise around the lines that matter.
    printf "  perform pg_advisory_xact_lock(hashtext('myclick:apply-migrations')::bigint);\n"
    printf '  if exists (select 1 from supabase_migrations.schema_migrations\n'
    printf '             where name = $%s$%s$%s$) then\n' "$tag" "$stem" "$tag"
    # Dollar-quoted, like every other literal this bundle builds, so a filename can never
    # close the string early regardless of what it contains.
    printf '    raise exception $%s$%s is already recorded in the ledger. Another apply' "$tag" "$stem"
    printf ' committed it while this run waited for the lock; re-applying would replay any'
    printf ' one-shot backfill it carries.$%s$;\n' "$tag"
    printf '  end if;\nend $%s$;\n' "$gtag"
    printf '\\echo >>> %s\n' "$path"
    cat "$path"
    printf '\n'
    printf '\\echo >>> ledger row for %s\n' "$f"
    printf 'insert into supabase_migrations.schema_migrations (%s)\n' "$LEDGER_COLS"
    printf 'values ($%s$%s$%s$, $%s$%s$%s$' "$tag" "$v" "$tag" "$tag" "$stem" "$tag"
    case "$LEDGER_COLS" in *statements*) printf ', array[$%s$' "$tag"; cat "$path"; printf '$%s$]' "$tag" ;; esac
    case "$LEDGER_COLS" in *created_by*) printf ', $%s$%s$%s$' "$tag" "$APPLIED_BY" "$tag" ;; esac
    printf ');\n'
  } > "$BUNDLE"

  # </dev/null so psql cannot consume the loop's own input (the plan file).
  if ! psql -X -v ON_ERROR_STOP=1 -1 -f "$BUNDLE" "$TARGET_DB_URL" </dev/null; then
    say ""
    say "MIGRATION FAILED: $f"
    say "  $APPLIED migration(s) before it are committed and recorded; nothing after it ran."

    # WHAT HAPPENED TO THIS FILE IS RE-READ, NOT ASSERTED. This branch used to print "It was
    # rolled back in full and NOT recorded in the ledger" and "re-running resumes at this
    # file" without looking, and THREE different things arrive here:
    #
    #   the migration itself failed        rolled back, not recorded, resume here. The common one.
    #   the concurrency guard refused      another applier committed this file while this run
    #                                      waited for the advisory lock. NOTHING failed, the row
    #                                      IS there, and a re-run does not resume here -- it
    #                                      finds nothing pending and exits 0. The old text
    #                                      described the one case the guard exists for as a
    #                                      rollback that had not happened.
    #   the connection dropped after COMMIT  the row is committed and the acknowledgement never
    #                                      arrived. Safe -- the resume skips it -- but "NOT
    #                                      recorded" was then simply false.
    #
    # One query tells them apart, and a log that states a fact it did not check is how a human
    # ends up fixing the wrong thing at the wrong hour.
    set +e
    RECORDED="$(psql -X -q -t -A -v ON_ERROR_STOP=1 -v nm="$stem" -f - "$TARGET_DB_URL" <<'SQL'
select count(*) from supabase_migrations.schema_migrations where name = :'nm';
SQL
)"
    RECHECK_RC=$?
    set -e
    case "$RECHECK_RC:$RECORDED" in
      0:0)
        say "  The ledger was re-read: it carries NO row for $stem, so the file was rolled"
        say "  back in full and nothing it contains was kept. Re-running after the fix resumes"
        say "  at this file." ;;
      0:*)
        say "  The ledger was re-read and it DOES carry a row for $stem. Nothing is"
        say "  half-applied. Either another applier committed this file while this run waited"
        say "  for the advisory lock -- the refusal above says so in as many words, and there"
        say "  is nothing to fix -- or this file's own transaction committed and the failure"
        say "  came after it. A re-run applies nothing for this file and carries on." ;;
      *)
        say "  The ledger could NOT be re-read (psql exited $RECHECK_RC), so this run cannot"
        say "  say whether the row landed. Re-run once the connection is back: the applier is"
        say "  idempotent and its plan is the answer." ;;
    esac

    die "migration $f failed. The ship stops here: the canonical functions are not applied
  and no build is uploaded."
  fi
  APPLIED=$((APPLIED + 1))
  say "  applied $f as version $v"
  rm -f "$BUNDLE"; BUNDLE=""
done < "$PLAN"

say "applied and committed $APPLIED migration(s)."

# ---------------------------------------------------------------------------------------
# (h) PROVE IT -- three checks, all must pass
# ---------------------------------------------------------------------------------------
step "h. proof"
FAILED=0

# h1. The assertion this whole design turns on. The function apply refuses while ANY migration
# in git is missing from the target; running that same check here, against a freshly re-read
# ledger, is what proves the applier did its job rather than merely reporting that it did.
# If h1 passes, the function apply's own gate (c) is guaranteed to pass moments later.
say "-- h1: no migration in git is missing from the target"
LEDGER2="$(mktemp)"
# `|| die`, because without it a FAILED read leaves an empty file and h1 then reports
# "migrations are still missing after an apply that reported success" -- fail-closed, but it
# accuses the apply of a fault that belongs to the connection. A proof has to be able to say
# it could not run.
psql_q "select name from supabase_migrations.schema_migrations order by version;" > "$LEDGER2" \
  || die "could not re-read the ledger to prove the apply. The migrations above are committed;
  this run cannot demonstrate it. Re-run to verify -- it will apply nothing if they landed."
if python3 scripts/sql_functions.py pending-migrations --ledger "$LEDGER2"; then
  say "   PASS"
else
  say "   FAIL -- migrations are still missing after an apply that reported success."
  FAILED=1
fi

# h2. Every version this run minted is present, exactly once, under the name it was given. A
# row count alone would pass if the ledger had grown for some other reason.
#
# ONE ROUND TRIP, NOT ONE PER FILE. This used to open a connection per migration, which on the
# pooler measures ~0.6s -- fine for the ten-file steady state, minutes of pure connect overhead
# on a first-time catch-up of the whole chain, in a job that then still has ~200 canonical
# functions to apply. The pairs go over as two newline-delimited lists and are zipped by
# `unnest`: newline is already this script's record separator everywhere (the plan file is one
# filename per line), so using it here assumes nothing the design did not already assume.
#
# Passed as psql variables and interpolated with :'name', which quotes and escapes them. This
# is the one place a FILENAME reaches SQL, and it used to arrive inside hand-written single
# quotes -- fine for every name the ordinal gate permits, and a broken query for the first one
# that ever carries an apostrophe. Quote it properly rather than rely on a gate somewhere else
# staying strict.
#
# Fed on STDIN rather than with -c, because psql does NOT interpolate :variables into a -c
# string -- it sends it to the server as-is, and the server sees a syntax error at ":". Found
# by running it.
#
# The query returns the pairs that are NOT there, so a healthy run prints nothing and the
# diagnostics stay exactly as specific as they were: version and stem, per missing row.
say "-- h2: every version this run minted is recorded under its file stem"
BAD=0
H2_BAD="$(psql -X -q -t -A -v ON_ERROR_STOP=1 \
  -v vs="$(cat "$VERSIONS")" -v nm="$(sed 's/\.sql$//' "$PLAN")" \
  -f - "$TARGET_DB_URL" <<'SQL'
select found || ' ' || v || ' ' || n from (
  select t.v, t.n,
         (select count(*) from supabase_migrations.schema_migrations m
          where m.version = t.v and m.name = t.n) as found
  from unnest(string_to_array(:'vs', E'\n'), string_to_array(:'nm', E'\n')) as t(v, n)
) q where found <> 1;
SQL
)" || die "could not run proof h2 against the target. The migrations above are committed; this
  run cannot demonstrate it. Re-run to verify -- it will apply nothing if they landed."

if [ -n "$H2_BAD" ]; then
  # count FIRST and the stem LAST, so `read` can put the whole remainder of the line into the
  # name -- a field order that survives a name this script never expects to see.
  while read -r found v n; do
    say "   MISSING version=$v name=$n (found $found)"
    BAD=$((BAD + 1))
  done <<EOF
$H2_BAD
EOF
fi
say "   $((N - BAD))/$N present"
if [ "$BAD" = "0" ]; then say "   PASS"; else say "   FAIL"; FAILED=1; fi

# h3. The ledger grew by exactly what was applied -- no extra rows, no swallowed conflict.
#
# The numbers are checked for being numbers BEFORE they are added. That looks like belt and
# braces and is not: a bash arithmetic error inside an `if` condition does NOT trip errexit --
# the `if` context suspends it -- so the expansion fails, the test is skipped, FAILED stays 0,
# and the script announces that all three proofs passed. That is exactly what happened while
# this was being built, from a count that came back as the two-line string "0\n0". A proof
# that can be stepped over by a malformed value is not a proof.
say "-- h3: the ledger grew by exactly the number applied"
BEFORE_N="$(count_lines "$LEDGER")"
AFTER_N="$(count_lines "$LEDGER2")"
say "   before=$BEFORE_N after=$AFTER_N applied=$APPLIED"
case "$BEFORE_N$AFTER_N$APPLIED" in
  ''|*[!0-9]*) die "h3 could not run: one of before/after/applied is not a number
  (before='$BEFORE_N' after='$AFTER_N' applied='$APPLIED'). Refusing to report a passing proof
  from a check that did not execute." ;;
esac
if [ "$((BEFORE_N + APPLIED))" = "$AFTER_N" ]; then say "   PASS"; else say "   FAIL"; FAILED=1; fi

step "result"
if [ "$FAILED" -ne 0 ]; then
  die "the apply completed but the proof did NOT pass. Treat the target as suspect."
fi
say "all three proofs passed. $APPLIED migration(s) applied and recorded."
