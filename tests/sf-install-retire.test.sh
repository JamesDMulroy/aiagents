#!/usr/bin/env bash
# Behavior test of "sf-install.sh --retire" in a throwaway folder. No sudo, no real target folder.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
install=$root/bin/sf-install.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SF_INSTALL_SRC=$tmp/src SF_INSTALL_DIR=$tmp/dst SF_SPOOL=$tmp/spool SF_INSTALL_PREFIX=
export SF_INSTALL_NAMES="sf-keep"

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1" >&2; exit 1; }
run() { rc=0; out=$(bash "$install" "$@" 2>"$tmp/err") || rc=$?; }
snap() { (cd "$SF_INSTALL_DIR" && find . -printf '%p %y %s\n' | sort); }
fill() {
  rm -rf "$SF_INSTALL_DIR"; mkdir -p "$SF_INSTALL_DIR/sf-old.bak.d"
  for f in sf-keep sf-keep.prev sf-old sf-old.prev sf-old.bak sf-old.bak-1123 sf-older sf-other sf-oldish; do
    printf '#!/bin/sh\necho %s\n' "$f" > "$SF_INSTALL_DIR/$f"
  done
}

mkdir -p "$SF_INSTALL_SRC" "$SF_SPOOL/chains"
printf '#!/bin/sh\necho keep\n' > "$SF_INSTALL_SRC/sf-keep.sh"

fill; before=$(snap)
export SF_RETIRE_NAMES="sf-old sf-gone"
run --dry-run --retire
[ "$rc" = 0 ] || fail "dry run exits 0"
[ "$(snap)" = "$before" ] || fail "dry run changes nothing"
for f in sf-old sf-old.prev sf-old.bak sf-old.bak-1123; do
  grep -qx "would retire $f" <<< "$out" || fail "dry run names $f"
done
grep -qx "absent sf-gone" <<< "$out" || fail "dry run reports a name with no files"
[ "$(grep -c . <<< "$out")" = 5 ] || fail "dry run prints nothing else"
pass "dry run lists the files and writes nothing"

run --retire
[ "$rc" = 0 ] || fail "retire exits 0"
for f in sf-old sf-old.prev sf-old.bak sf-old.bak-1123; do
  [ ! -e "$SF_INSTALL_DIR/$f" ] || fail "retire removes $f"
  grep -qx "retired $f" <<< "$out" || fail "retire prints a line for $f"
done
grep -qx "absent sf-gone" <<< "$out" || fail "retire reports a name with no files"
pass "retire removes the script, its .prev and its .bak files"

for f in sf-keep sf-keep.prev sf-older sf-other sf-oldish; do
  [ -f "$SF_INSTALL_DIR/$f" ] || fail "retire keeps $f"
done
[ -d "$SF_INSTALL_DIR/sf-old.bak.d" ] || fail "retire never removes a folder"
pass "retire touches nothing else"

run --retire
[ "$rc" = 0 ] || fail "second retire exits 0"
grep -qx "absent sf-old" <<< "$out" || fail "second retire reports absent"
pass "retire is safe to repeat"

fill; before=$(snap)
SF_RETIRE_NAMES="sf-old sf-keep" run --retire
[ "$rc" = 2 ] || fail "a name that is installed is refused with 2 (got $rc)"
[ "$(snap)" = "$before" ] || fail "a refused retire changes nothing"
pass "a name in SF_INSTALL_NAMES is never retired"

for bad in "../x" "sf-old/.." ".hidden" "-rf" "a*"; do
  SF_RETIRE_NAMES="sf-old $bad" run --retire
  [ "$rc" = 2 ] || fail "bad name '$bad' is refused with 2 (got $rc)"
  [ "$(snap)" = "$before" ] || fail "bad name '$bad' changes nothing"
done
SF_RETIRE_NAMES="" run --retire
[ "$rc" = 2 ] || fail "an empty SF_RETIRE_NAMES is refused with 2"
pass "bad and empty name lists are refused"

run --retire --rollback
[ "$rc" = 2 ] || fail "--retire with --rollback is refused with 2"
pass "--retire and --rollback do not combine"

mkdir -p "$SF_SPOOL/chains/c1/pieces"; : > "$SF_SPOOL/chains/c1/pieces/p.job"
run --retire
[ "$rc" = 3 ] || fail "a busy host is refused with 3 (got $rc)"
[ "$(snap)" = "$before" ] || fail "a busy host is not changed"
run --retire --force
[ "$rc" = 0 ] || fail "--force retires on a busy host"
[ ! -e "$SF_INSTALL_DIR/sf-old" ] || fail "--force removes the script"
pass "the BUSY rule applies to retire"

rm -rf "$SF_SPOOL/chains/c1"
run
[ "$rc" = 0 ] || fail "a plain install still works"
cmp -s "$SF_INSTALL_SRC/sf-keep.sh" "$SF_INSTALL_DIR/sf-keep" || fail "a plain install still installs"
pass "install is unchanged"
