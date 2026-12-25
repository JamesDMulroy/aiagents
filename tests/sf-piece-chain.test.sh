#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/bin/sf-piece.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=$tmp/work
launchers=$tmp/launchers
mkdir -p "$dir" "$launchers"
git -C "$dir" init -q
git -C "$dir" config user.name "Piece Test"
git -C "$dir" config user.email "piece-test@example.invalid"
printf 'brief\n' > "$tmp/brief"
export SF_AGENT_PREFIX= SF_ACCOUNTS='jimmy cf cj oc'
export SF_STATE_DIR=$tmp/state SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
write_launcher() {
  cat > "$launchers/$1" <<'LAUNCHER'
#!/usr/bin/env bash
set -euo pipefail
account=$(basename "$0" | tr '[:lower:]' '[:upper:]')
rc_name=LAUNCHER_RC_$account
output_name=LAUNCHER_OUTPUT_$account
printf '%s\n' "$(basename "$0")" >> "$MARKERS"
printf '%s\n' "${!output_name:-${LAUNCHER_OUTPUT:-}}"
exit "${!rc_name:-${LAUNCHER_RC:-0}}"
LAUNCHER
  chmod +x "$launchers/$1"
}
status=0
case_status=0
check() {
  if [[ $1 == "$2" ]]; then
    printf 'ok %s\n' "$3"
  else
    printf 'FAIL %s\n' "$3" >&2
    status=1
    case_status=1
  fi
}
run_piece() { bash "$gate" --to "$1" --dir "$dir" --files a --brief-file "$tmp/brief" --check "printf check >> \"$CHECK_MARKER\"" --model test >/dev/null 2>&1; }
ledger_field() { python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readlines()[-1])[sys.argv[2]])' "$SF_PIECE_LEDGER" "$1"; }
write_launcher cf; write_launcher cj; write_launcher oc; write_launcher jimmy
export SF_LAUNCHER_DIR=$launchers MARKERS=$tmp/markers CHECK_MARKER=$tmp/check

: > "$MARKERS"; : > "$CHECK_MARKER"; : > "$SF_PIECE_LEDGER"; case_status=0; rc=0; LAUNCHER_RC_CF=75 run_piece cf,cj || rc=$?
check 0 "$rc" a-quota-fallback-exit
check cj "$(tail -n 1 "$MARKERS")" a-second-ran
check check "$(cat "$CHECK_MARKER")" a-check-ran
check cj "$(ledger_field to)" a-ledger-to
check 'cf cj' "$(ledger_field tried)" a-ledger-tried
((case_status)) && printf 'FAIL a\n' >&2 || printf 'PASS a\n'

: > "$MARKERS"; : > "$CHECK_MARKER"; : > "$SF_PIECE_LEDGER"; case_status=0; LAUNCHER_RC_CF=1 LAUNCHER_OUTPUT_CF='Usage limit reached' run_piece cf,cj
check cj "$(tail -n 1 "$MARKERS")" b-falls-through
check 2 "$(wc -l < "$MARKERS")" b-two-ran
((case_status)) && printf 'FAIL b\n' >&2 || printf 'PASS b\n'

: > "$MARKERS"; : > "$SF_PIECE_LEDGER"; case_status=0; rc=0; LAUNCHER_RC_CF=1 LAUNCHER_OUTPUT_CF='ordinary error' run_piece cf,cj || rc=$?
check 1 "$rc" c-ordinary-failure
check cf "$(cat "$MARKERS")" c-second-not-launched
((case_status)) && printf 'FAIL c\n' >&2 || printf 'PASS c\n'

: > "$MARKERS"; : > "$SF_PIECE_LEDGER"; case_status=0; LAUNCHER_RC_CF=0 run_piece cf,cj
check cf "$(cat "$MARKERS")" d-second-not-launched
((case_status)) && printf 'FAIL d\n' >&2 || printf 'PASS d\n'

: > "$MARKERS"; : > "$CHECK_MARKER"; : > "$SF_PIECE_LEDGER"; case_status=0; rc=0; LAUNCHER_RC_CF=75 LAUNCHER_RC_CJ=75 run_piece cf,cj || rc=$?
check 75 "$rc" e-all-out
check quota-out "$(ledger_field result)" e-quota-result
check '' "$(cat "$CHECK_MARKER")" e-check-not-run
((case_status)) && printf 'FAIL e\n' >&2 || printf 'PASS e\n'

: > "$MARKERS"; : > "$SF_PIECE_LEDGER"; case_status=0; SF_CONFIDENTIAL=1 LAUNCHER_RC_CF=0 run_piece jimmy,cf
check cf "$(cat "$MARKERS")" f-public-skipped
((case_status)) && printf 'FAIL f\n' >&2 || printf 'PASS f\n'

: > "$MARKERS"; case_status=0; rc=0; run_piece cf,nope || rc=$?
check 2 "$rc" g-invalid-refused
check '' "$(cat "$MARKERS")" g-nothing-launched
((case_status)) && printf 'FAIL g\n' >&2 || printf 'PASS g\n'

exit "$status"
