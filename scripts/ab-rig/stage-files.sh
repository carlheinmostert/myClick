#!/usr/bin/env bash
# Relay files between the two A-B rig sims' app containers via
# `xcrun simctl get_app_container <udid> <bundleid> data` — the only path
# Group C has to move roster/handoff/fixture files onto a simulator (no
# biometrics ever ship in the app bundle; see ABRigStaging.swift's NOTE).
#
# Three subcommands:
#
#   push-roster   <A_udid> <roster.json path>
#       -> A's Documents/ab-rig/roster.json — the staged `[EnrolledPerson]`
#          roster ABRigStaging.rosterURL reads. Person P is enrolled FROM this
#          roster's rich, pose-diverse captures (a bench-quality enrolment);
#          there is no single staged enrol portrait.
#
#   relay-handoff <A_udid> <B_udid>
#       -> copies A's Documents/ab-rig/handoff/invite.json into B's identical
#          path (the { inviteToken, clickID } A wrote for B to consume).
#
#   push-fixture  <B_udid> <image path>
#       -> B's Documents/ab-rig/fixtures/<basename> — the Mode-B import
#          fixture (e.g. IMG_1844.HEIC).
#
# Usage:
#   scripts/ab-rig/stage-files.sh push-roster   <A_udid> <roster.json>
#   scripts/ab-rig/stage-files.sh relay-handoff <A_udid> <B_udid>
#   scripts/ab-rig/stage-files.sh push-fixture  <B_udid> <image>
#
# Bundle id defaults to the dev target; override with AB_BUNDLE_ID=... to
# stage against a different build (e.g. the release target).
#
# Fails loud (no silent fallback): a missing source file, a container that
# won't resolve (app not installed / sim not booted), or a relay source that
# hasn't been written yet all abort with a named error — never a partial or
# silently-skipped copy.
set -euo pipefail

BUNDLE_ID="${AB_BUNDLE_ID:-camera.myclick.ios.dev}"

die() { echo "stage-files: $*" >&2; exit 1; }

# container_path <udid> — resolve the booted sim's app data container,
# failing loud (naming the udid + bundle id) rather than returning an empty
# or garbage path when the app isn't installed or the sim isn't booted.
container_path() {
  local udid="$1" out
  out="$(xcrun simctl get_app_container "$udid" "$BUNDLE_ID" data 2>&1)" \
    || die "no app container for $BUNDLE_ID on $udid (is the debug app installed and the sim booted?): $out"
  echo "$out"
}

cmd="${1:-}"
case "$cmd" in
  push-roster)
    [ $# -eq 3 ] || die "usage: push-roster <A_udid> <roster.json path>"
    udid="$2"; src="$3"
    [ -f "$src" ] || die "source roster not found: $src"
    dest_dir="$(container_path "$udid")/Documents/ab-rig"
    mkdir -p "$dest_dir"
    cp "$src" "$dest_dir/roster.json"
    echo "stage-files: pushed roster ($src) -> $dest_dir/roster.json"
    ;;

  relay-handoff)
    [ $# -eq 3 ] || die "usage: relay-handoff <A_udid> <B_udid>"
    a_udid="$2"; b_udid="$3"
    src="$(container_path "$a_udid")/Documents/ab-rig/handoff/invite.json"
    [ -f "$src" ] || die "A has not written a handoff yet (missing $src)"
    dest_dir="$(container_path "$b_udid")/Documents/ab-rig/handoff"
    mkdir -p "$dest_dir"
    cp "$src" "$dest_dir/invite.json"
    echo "stage-files: relayed handoff -> $dest_dir/invite.json"
    ;;

  push-fixture)
    [ $# -eq 3 ] || die "usage: push-fixture <B_udid> <image path>"
    udid="$2"; src="$3"
    [ -f "$src" ] || die "source fixture not found: $src"
    base="$(basename "$src")"
    dest_dir="$(container_path "$udid")/Documents/ab-rig/fixtures"
    mkdir -p "$dest_dir"
    cp "$src" "$dest_dir/$base"
    echo "stage-files: pushed fixture ($src) -> $dest_dir/$base"
    ;;

  *)
    die "usage: stage-files.sh <push-roster|relay-handoff|push-fixture> ... (see header for full usage)"
    ;;
esac
