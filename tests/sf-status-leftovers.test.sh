#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
status=$root/bin/sf-status.sh
tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1" >&2; exit 1; }
run() {
  local before after
  before=$(tree_entries)
  rc=0
  out=$(bash "$status" "$@" 2>"$tmp/err") || rc=$?
  after=$(tree_entries)
  [ "$before" = "$after" ] || fail "tree entry count changed for arguments: $*: before=$before after=$after"
}
expect_line() {
  local expected_disk=$1 expected_rc=$2
  [[ $out =~ ^disk=${expected_disk}%\ work_entries=3\ spool_kb=([0-9]+)\ tmp_aia=2$ ]] || fail "leftovers output format/counts: $out"
  [ "${BASH_REMATCH[1]}" -ge 2 ] || fail "spool size is below 2 KB: $out"
  [ "$rc" = "$expected_rc" ] || fail "leftovers exit: expected $expected_rc, got $rc"
  pass "leftovers disk=$expected_disk%, exit $expected_rc"
}

mkdir -p "$tmp/state/spool/chains" "$tmp/state/work/one" "$tmp/state/work/two" "$tmp/tmpdir/aia-one" "$tmp/tmpdir/aia-two" "$tmp/tmpdir/other"
printf x > "$tmp/state/work/three"
dd if=/dev/zero of="$tmp/state/spool/payload" bs=2048 count=1 2>/dev/null
export SF_STATE_DIR=$tmp/state SF_TMP=$tmp/tmpdir SF_DISK_PCT=91

tree_entries() { find "$tmp" -mindepth 1 | wc -l; }
touch "$tmp/err"
run --leftovers
expect_line 91 1

SF_DISK_PCT=40 run --leftovers
expect_line 40 0

SF_DISK_ALERT=30 SF_DISK_PCT=40 run --leftovers
expect_line 40 1

rm -rf "$tmp/state/work"
SF_DISK_ALERT=80 SF_DISK_PCT=40 run --leftovers
[[ $out =~ ^disk=40%\ work_entries=0\ spool_kb=[0-9]+\ tmp_aia=2$ ]] || fail "missing work directory count: $out"
[ -z "$(<"$tmp/err")" ] || fail "missing work directory wrote stderr: $(<"$tmp/err")"
[ "$rc" = 0 ] || fail "missing work directory exit: $rc"
pass "missing work directory counts as zero without stderr"

unset SF_DISK_PCT
mkdir -p "$tmp/state/work/one" "$tmp/state/work/two"
printf x > "$tmp/state/work/three"
SF_DISK_ALERT=101 run --leftovers
[[ $out =~ ^disk=[0-9]+%\ work_entries=3\ spool_kb=[0-9]+\ tmp_aia=2$ ]] || fail "real disk percentage output: $out"
[ "$rc" = 0 ] || fail "real disk percentage exit: $rc"
pass "real disk percentage below alert"

SF_DISK_ALERT=0 run --leftovers
[[ $out =~ ^disk=[0-9]+%\ work_entries=3\ spool_kb=[0-9]+\ tmp_aia=2$ ]] || fail "real disk percentage output: $out"
[ "$rc" = 1 ] || fail "real disk percentage exit at zero alert: $rc"
pass "real disk percentage at zero alert"

run --leftovers extra
[ "$rc" = 2 ] || fail "extra argument exit: $rc"
[ -z "$out" ] && [[ $(<"$tmp/err") == "sf-status: "* ]] || fail "extra argument usage error output"
pass "extra argument is a usage error"

echo "all tests passed"
