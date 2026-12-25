#!/usr/bin/env bash
# Behavior test of bin/sf-status.sh on a throwaway spool. Needs no network and no rights beyond its own temp folder.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
status=$root/bin/sf-status.sh
tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT
export SF_SPOOL=$tmp/s SF_SLOTS=4 SF_NOW=2026-12-02T12:00:00Z
unset SF_STALL_MIN SF_STUCK_MIN

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1" >&2; exit 1; }
fresh() { rm -rf "$tmp/s"; mkdir -p "$tmp/s/chains"; }
run() { rc=0; out=$(bash "$status" "$@" 2>"$tmp/err") || rc=$?; }
piece() { # chain name [extra job line]; one waiting piece with ITEM=<name>
  mkdir -p "$SF_SPOOL/chains/$1/pieces"; printf 'ID=x\nITEM=%s\n' "${2:-$1}" > "$SF_SPOOL/chains/$1/pieces/${3:-001-a}.job"
}
row() { # time chain piece stage result
  printf '%s\t%s\t%s\t%s\t%s\t\n' "$1" "$2" "$3" "$4" "$5" >> "$SF_SPOOL/chains/ledger.tsv"
}
expect() { # description expected-output expected-rc
  [ "$out" = "$2" ] && [ "$rc" = "$3" ] || { echo "got rc=$rc:" >&2; echo "$out" >&2; fail "$1"; }
  pass "$1"
}

# empty spool
fresh; run
expect "empty spool: slots 0/4, exit 1" "slots 0/4 waiting=0 held=0 stalled=0 failed=0 stuck_push=0" 1

# two active chains, fresh rows, all slots full
fresh; export SF_SLOTS=2
piece alpha 0.P1 001-a; piece beta 0.P3 001-c; printf 'ITEM=0.P4\n' > "$SF_SPOOL/chains/beta/pieces/002-d.job"
row 2026-12-02T11:50:00Z alpha - build ok; row 2026-12-02T11:55:00Z alpha 001-a build ok
row 2026-12-02T11:50:00Z beta 001-c review pass
run
expect "two active chains, full slots: item, piece, last, age, exit 0" "slots 2/2 waiting=3 held=0 stalled=0 failed=0 stuck_push=0
alpha active item=0.P1 piece=001-a last=build:ok age=5m
beta active item=0.P3 piece=001-c last=review:pass age=10m" 0

# the same on a spool nobody may write to
chmod -R a-w "$tmp/s"; run; chmod -R u+w "$tmp/s"
[ "$rc" = 0 ] && [ "${out%%$'\n'*}" = "slots 2/2 waiting=3 held=0 stalled=0 failed=0 stuck_push=0" ] || fail "read-only spool"
pass "works on a spool that cannot be written"

# HOLD: held, not active
fresh; export SF_SLOTS=2
piece alpha; piece stopped X1; echo "wait" > "$SF_SPOOL/chains/stopped/HOLD"
row 2026-12-02T11:59:00Z alpha - build ok; row 2026-12-02T11:00:00Z stopped - build ok
run
expect "HOLD counts as held, not active, and is never stalled" "slots 1/2 waiting=1 held=1 stalled=0 failed=0 stuck_push=0
alpha active item=alpha piece=001-a last=build:ok age=1m
stopped held item=X1 piece=001-a last=build:ok age=60m" 1
mkdir -p "$SF_SPOOL/chains/onlyhold"; echo x > "$SF_SPOOL/chains/onlyhold/HOLD"; run
[[ $out != *onlyhold* ]] && [[ $out == "slots 1/2 waiting=1 held=1 "* ]] || fail "HOLD without a piece is not listed"
pass "HOLD without a piece is not listed or counted"

# stalled: old row, boundary, no row
fresh; export SF_SLOTS=3
piece old; piece edge; piece norow
row 2026-12-02T11:00:00Z old - build ok; row 2026-12-02T11:15:00Z edge - build ok
run
expect "old row is stalled, exactly 45 minutes is not, no row is stalled" "slots 3/3 waiting=3 held=0 stalled=2 failed=0 stuck_push=0
edge active item=edge piece=001-a last=build:ok age=45m
norow stalled item=norow piece=001-a last=- age=-
old stalled item=old piece=001-a last=build:ok age=60m" 1
SF_STALL_MIN=90 run
[[ $out == *"stalled=1 "* ]] && [[ $out == *"old active"* ]] || fail "SF_STALL_MIN is honoured"
pass "SF_STALL_MIN is honoured"
# the newest row counts, whatever the order in the file
fresh; export SF_SLOTS=1; piece one
row 2026-12-02T11:58:00Z one - review pass; row 2026-12-02T09:00:00Z one - build ok
run
expect "the newest ledger row counts, not the last line" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=0
one active item=one piece=001-a last=review:pass age=2m" 0

# a chain with only done jobs is not listed
fresh; export SF_SLOTS=2; piece alpha
mkdir -p "$SF_SPOOL/chains/finished/done" "$SF_SPOOL/chains/finished/pieces"; echo ITEM=Z > "$SF_SPOOL/chains/finished/done/001-z.job"
row 2026-12-02T11:59:00Z alpha - build ok
run
expect "a chain with only done jobs is not listed" "slots 1/2 waiting=1 held=0 stalled=0 failed=0 stuck_push=0
alpha active item=alpha piece=001-a last=build:ok age=1m" 1

# --failed
fresh; export SF_SLOTS=2; piece alpha
mkdir -p "$SF_SPOOL/chains/alpha/failed" "$SF_SPOOL/chains/gone/failed"
printf 'ITEM=0.P7\n' > "$SF_SPOOL/chains/alpha/failed/002-b.job"
printf 'check failed\nline two\n' > "$SF_SPOOL/chains/alpha/failed/002-b.reason"
printf 'ITEM=0.P8\n' > "$SF_SPOOL/chains/gone/failed/001-c.job"
printf 'z%.0s' $(seq 130) > "$SF_SPOOL/chains/gone/failed/001-c.reason"
printf 'no item here\n' > "$SF_SPOOL/chains/gone/failed/003-d.job"
printf 'other reason\n' > "$SF_SPOOL/chains/gone/failed/001-c.job.reason"
row 2026-12-02T11:59:00Z alpha - build ok
run --failed
long=$(printf 'z%.0s' $(seq 120))
expect "--failed: piece, item and reason on one line each, 120 characters, newlines as spaces" "slots 1/2 waiting=1 held=0 stalled=0 failed=3 stuck_push=0
alpha 002-b item=0.P7 check failed line two
gone 001-c item=0.P8 $long
gone 003-d item=-" 1

# --json
fresh; export SF_SLOTS=2
piece 'q"b\s' 'a"b\c' 001-a; piece beta 0.P3
mkdir -p "$SF_SPOOL/chains/beta/failed"; echo ITEM=F > "$SF_SPOOL/chains/beta/failed/009-f.job"
row 2026-12-02T11:50:00Z 'q"b\s' - build ok
run --json
[ "$rc" = 1 ] && [[ $out != *$'\n'* ]] || fail "--json: one line"
printf '%s\n' "$out" | python3 -c 'import json,sys; json.load(sys.stdin)' || fail "--json: valid JSON"
got=$(printf '%s\n' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
c = d["chains"]
print(d["slots"], d["active"], d["waiting"], d["held"], d["stalled"], d["failed"], d["stuck_push"], len(c))
print(c[0]["chain"], c[0]["state"], c[0]["item"], c[0]["piece"], c[0]["last"], c[0]["age_min"])
print(c[1]["chain"], c[1]["state"], c[1]["item"], c[1]["piece"], c[1]["last"], c[1]["age_min"])')
want='2 2 2 0 1 1 0 2
beta stalled 0.P3 001-a - None
q"b\s active a"b\c 001-a build:ok 10'
[ "$got" = "$want" ] || { echo "$got" >&2; fail "--json: counts and chains"; }
pass "--json: one valid line with the right counts"
fresh; export SF_SLOTS=4; run --json
[ "$out" = '{"slots":4,"active":0,"waiting":0,"held":0,"stalled":0,"failed":0,"stuck_push":0,"chains":[]}' ] || fail "--json: empty spool"
pass "--json: empty spool"

# --stuck: accepted pieces that were never pushed
fresh; export SF_SLOTS=1; piece alpha
row 2026-12-02T11:59:00Z alpha - build ok
row 2026-12-02T11:00:00Z alpha 001-a qc ACCEPT; row 2026-12-02T11:05:00Z alpha 001-a push pass
run --stuck
expect "accepted and pushed is not stuck" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=0" 0
row 2026-12-02T11:10:00Z alpha 002-b qc ACCEPT; row 2026-12-02T11:12:00Z alpha 002-b push fail
run --stuck
expect "accepted, push failed is stuck: reason push failed, exit 1" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=1
alpha	002-b	2026-12-02T11:10:00Z	push failed" 1
row 2026-12-02T11:20:00Z alpha 002-b push pass
run --stuck
expect "a later push pass clears a failed push" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=0" 0
row 2026-12-02T11:50:00Z alpha 003-c qc ACCEPT
run --stuck
expect "accepted 10 minutes ago, no push row is not stuck" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=0" 0
fresh; export SF_SLOTS=1; piece alpha
row 2026-12-02T11:59:00Z alpha - build ok; row 2026-12-02T10:30:00Z alpha 004-d qc ACCEPT
run --stuck
expect "accepted 90 minutes ago, no push row is stuck: reason no push row, exit 1" "slots 1/1 waiting=1 held=0 stalled=0 failed=0 stuck_push=1
alpha	004-d	2026-12-02T10:30:00Z	no push row" 1
run --json
got=$(printf '%s\n' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["stuck_push"])')
[ "$got" = 1 ] || fail "--json: stuck_push count"
SF_STUCK_MIN=120 run --stuck
[ "$rc" = 0 ] && [[ $out == *"stuck_push=0" ]] || fail "SF_STUCK_MIN is honoured"
pass "--json stuck_push, SF_STUCK_MIN is honoured"

# usage errors and bad settings
export SF_SLOTS=4
SF_SPOOL=$tmp/nowhere run
[ "$rc" = 2 ] && [[ $(<"$tmp/err") == "sf-status: "* ]] && [ -z "$out" ] || fail "missing spool exits 2"
[ ! -e "$tmp/nowhere" ] || fail "missing spool is not created"
pass "missing spool: exit 2, message on stderr"
fresh; run --bogus
[ "$rc" = 2 ] && [[ $(<"$tmp/err") == "sf-status: "* ]] && [ -z "$out" ] || fail "unknown argument exits 2"
pass "unknown argument: exit 2"
run --json --failed
[ "$rc" = 2 ] || fail "two arguments exit 2"
SF_SLOTS=x run
[ "$rc" = 2 ] && [[ $(<"$tmp/err") == "sf-status: "* ]] || fail "bad SF_SLOTS exits 2"
SF_STALL_MIN=-1 run
[ "$rc" = 2 ] || fail "bad SF_STALL_MIN exits 2"
SF_STUCK_MIN=abc run
[ "$rc" = 2 ] && [[ $(<"$tmp/err") == "sf-status: "* ]] || fail "bad SF_STUCK_MIN exits 2"
SF_NOW=yesterday run
[ "$rc" = 2 ] || fail "bad SF_NOW exits 2"
pass "two arguments, bad SF_SLOTS, SF_STALL_MIN, SF_STUCK_MIN and SF_NOW: exit 2"

echo "all tests passed"

# Gregorian validation in the shared parser, including century exceptions.
fresh
for SF_NOW in 2025-02-29T10:00:00Z 2100-02-29T10:00:00Z 2026-04-31T10:00:00Z; do
  run; [ "$rc" = 2 ] || fail "invalid date $SF_NOW"
done
SF_NOW=2000-02-29T10:00:00Z; run; [ "$rc" = 1 ] || fail "valid leap date"
pass "Gregorian days and leap years"
