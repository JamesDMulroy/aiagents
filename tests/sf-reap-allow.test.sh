#!/usr/bin/env bash
# Behavior test of bin/sf-reap-allow.sh. No network, no git.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
allow=$root/bin/sf-reap-allow.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unset SF_REAP_ALLOW SF_REAP_SEP

run() { rc=0; bash "$allow" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?; }
fail() { echo "FAIL: $1"; exit 1; }
expect() { # name rc
  [ "$rc" = "$2" ] || fail "$1: exit $rc, wanted $2"
}

run "aiagents reap"; expect "exact prefix" 0
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "exact prefix: output not empty"
run "aiagents reap --all"; expect "prefix with args" 0
run "aiagents reaper"; expect "longer word" 1
run "rm -rf x"; expect "other command" 1
grep -q 'refused: rm -rf x' "$tmp/err" || fail "refused message missing"
run ""; expect "empty line" 1
run; expect "no arguments" 2
grep -q 'sf-reap-allow: usage: sf-reap-allow.sh <line>' "$tmp/err" || fail "usage message missing"

export SF_REAP_ALLOW="aiagents reap;sf-status.sh"
run "sf-status.sh -q"; expect "second prefix with args" 0
run "sf-status.shx"; expect "second prefix longer word" 1

echo PASS
