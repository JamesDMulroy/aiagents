#!/usr/bin/env bash
# Behavior test of bin/sf-install.sh in a throwaway folder. No sudo, no real target folder.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
install=$root/bin/sf-install.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SF_INSTALL_SRC=$tmp/src SF_INSTALL_DIR=$tmp/dst SF_SPOOL=$tmp/spool SF_INSTALL_PREFIX=
export SF_INSTALL_NAMES="sf-a sf-b"

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1" >&2; exit 1; }
run() { rc=0; out=$(bash "$install" "$@" 2>"$tmp/err") || rc=$?; }
snap() { (cd "$SF_INSTALL_DIR" && find . -type f -printf '%p %T@ %m\n' | sort); }
mode() { stat -c %a "$1"; }
sha() { local s; s=$(sha256sum < "$1"); echo "${s%% *}"; }

mkdir -p "$SF_INSTALL_SRC" "$SF_INSTALL_DIR" "$SF_SPOOL/chains"
printf '#!/bin/sh\necho a1\n' > "$SF_INSTALL_SRC/sf-a.sh"
printf '#!/bin/sh\necho b1\n' > "$SF_INSTALL_SRC/sf-b.sh"

run
[ "$rc" = 0 ] || fail "fresh install exits 0"
for n in sf-a sf-b; do
  cmp -s "$SF_INSTALL_SRC/$n.sh" "$SF_INSTALL_DIR/$n" || fail "fresh install: content of $n"
  [ "$(mode "$SF_INSTALL_DIR/$n")" = 755 ] || fail "fresh install: mode of $n"
  grep -qx "installed $n $(sha "$SF_INSTALL_SRC/$n.sh")" <<< "$out" || fail "fresh install: line for $n"
done
[ "$(ls -A "$SF_INSTALL_DIR" | wc -l)" = 2 ] || fail "fresh install leaves no extra files"
pass "fresh install creates all targets with mode 755"

before=$(snap)
sleep 1.1
run
[ "$rc" = 0 ] || fail "second run exits 0"
[ "$(grep -c '^unchanged ' <<< "$out")" = 2 ] && [ "$(wc -l <<< "$out")" = 2 ] || fail "second run prints unchanged for all"
[ "$(snap)" = "$before" ] || fail "second run changes nothing"
pass "second run prints unchanged and changes no mtime"

printf '#!/bin/sh\necho a2\n' > "$SF_INSTALL_SRC/sf-a.sh"
run
[ "$rc" = 0 ] || fail "changed source exits 0"
grep -q '^installed sf-a ' <<< "$out" && grep -q '^unchanged sf-b ' <<< "$out" || fail "changed source: only sf-a installed"
grep -q a2 "$SF_INSTALL_DIR/sf-a" && grep -q a1 "$SF_INSTALL_DIR/sf-a.prev" || fail "changed source keeps old content in .prev"
[ ! -e "$SF_INSTALL_DIR/sf-b.prev" ] || fail "unchanged name gets no .prev"
[ "$(mode "$SF_INSTALL_DIR/sf-a.prev")" = 755 ] || fail "prev mode"
pass "changed source installs and keeps the old content in .prev"

run --rollback
[ "$rc" = 0 ] || fail "rollback exits 0"
grep -qx 'rolled back sf-a' <<< "$out" && grep -qx 'no previous sf-b' <<< "$out" || fail "rollback output"
grep -q a1 "$SF_INSTALL_DIR/sf-a" && [ ! -e "$SF_INSTALL_DIR/sf-a.prev" ] || fail "rollback restores the old content"
pass "rollback restores the old content"

printf '#!/bin/sh\nif then fi (\n' > "$SF_INSTALL_SRC/sf-b.sh"
printf '#!/bin/sh\necho a3\n' > "$SF_INSTALL_SRC/sf-a.sh"
before=$(snap)
run
[ "$rc" = 2 ] || fail "syntax error exits 2"
[ "$(snap)" = "$before" ] || fail "syntax error changes no target"
grep -q '^sf-install: ' "$tmp/err" && [ -z "$out" ] || fail "syntax error output"
pass "syntax error refuses with exit 2 and changes no target"

printf '#!/bin/sh\necho b2\n' > "$SF_INSTALL_SRC/sf-b.sh"
mv "$SF_INSTALL_SRC/sf-b.sh" "$tmp/sf-b.hold"
run
[ "$rc" = 2 ] || fail "missing source exits 2"
[ "$(snap)" = "$before" ] || fail "missing source changes no target"
pass "missing source refuses with exit 2"
mv "$tmp/sf-b.hold" "$SF_INSTALL_SRC/sf-b.sh"

mkdir -p "$SF_SPOOL/chains/c1/pieces"; touch "$SF_SPOOL/chains/c1/pieces/001-x.job"
run
[ "$rc" = 3 ] || fail "busy exits 3"
[ "$(snap)" = "$before" ] || fail "busy changes no target"
run --rollback
[ "$rc" = 3 ] || fail "busy refuses rollback"
pass "BUSY refuses with exit 3"

run --force
[ "$rc" = 0 ] && grep -q a3 "$SF_INSTALL_DIR/sf-a" && grep -q b2 "$SF_INSTALL_DIR/sf-b" || fail "force installs"
pass "BUSY with --force installs"

touch "$SF_SPOOL/chains/c1/HOLD"
printf '#!/bin/sh\necho a4\n' > "$SF_INSTALL_SRC/sf-a.sh"
run
[ "$rc" = 0 ] && grep -q a4 "$SF_INSTALL_DIR/sf-a" || fail "HOLD chain is not busy"
pass "a chain with a HOLD file is not BUSY"

printf '#!/bin/sh\necho a5\n' > "$SF_INSTALL_SRC/sf-a.sh"
rm "$SF_SPOOL/chains/c1/HOLD"
before=$(snap)
run --dry-run
[ "$rc" = 0 ] || fail "dry run exits 0 on a busy host"
[ "$out" = "would install sf-a
unchanged sf-b $(sha "$SF_INSTALL_SRC/sf-b.sh")
busy" ] || fail "dry run output: $out"
[ "$(snap)" = "$before" ] || fail "dry run writes nothing"
rm "$SF_SPOOL/chains/c1/pieces/001-x.job"
run --dry-run
[ "$rc" = 0 ] && ! grep -qx busy <<< "$out" || fail "dry run prints no busy on an idle host"
[ "$(snap)" = "$before" ] || fail "dry run writes nothing (idle)"
pass "--dry-run writes nothing"

before=$(snap)
for a in --bogus x --dry-run=1 "--dry-run --rollback"; do
  rc=0; bash "$install" $a >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] && [ ! -s "$tmp/out" ] && [ "$(wc -l < "$tmp/err")" = 1 ] || fail "bad argument '$a' exits 2"
done
[ "$(snap)" = "$before" ] || fail "bad argument writes nothing"
pass "an unknown argument exits 2"

echo "all tests passed"
