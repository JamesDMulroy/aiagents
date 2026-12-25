#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/bin/sf-piece.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=$tmp/work
mkdir -p "$dir"
cat > "$tmp/fake-agent" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
printf 'ran\n' >> "$(dirname "$0")/ran-marker"
printf '%s' "${@: -1}" > "$(dirname "$0")/last-arg"
FAKE
chmod +x "$tmp/fake-agent"
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=
unset SF_PREAMBLE_FILE
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
base=(--to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check true --model m)
reset() { rm -f "$tmp/ran-marker" "$tmp/last-arg"; }

printf 'the brief\n' > "$tmp/brief"
printf 'fixed preamble\n' > "$tmp/preamble"

reset
bash "$gate" "${base[@]}" >/dev/null || fail 'expected pass without preamble'
[[ $(cat "$tmp/last-arg") == 'the brief' ]] || fail "argument without SF_PREAMBLE_FILE: $(cat "$tmp/last-arg")"

reset
SF_PREAMBLE_FILE=$tmp/preamble bash "$gate" "${base[@]}" >/dev/null || fail 'expected pass with preamble'
[[ $(cat "$tmp/last-arg") == $'fixed preamble\n\nthe brief' ]] || fail "argument with preamble: $(cat "$tmp/last-arg")"

reset
set +e
SF_PREAMBLE_FILE=$tmp/missing bash "$gate" "${base[@]}" >/dev/null 2>"$tmp/err"
rc=$?
set -e
[[ $rc == 2 ]] || fail "expected exit 2 for missing preamble, got $rc"
grep -q 'SF_PREAMBLE_FILE not readable' "$tmp/err" || fail 'missing refusal message'
[[ ! -e $tmp/ran-marker ]] || fail 'agent ran despite missing preamble'

reset
python3 - "$tmp/preamble-big" <<'PY'
import sys
open(sys.argv[1],"w").write("p"*5000)
PY
SF_PREAMBLE_FILE=$tmp/preamble-big bash "$gate" "${base[@]}" >/dev/null || fail 'expected pass with 5000-char preamble'
expected=$(printf 'p%.0s' $(seq 1 5000))$'\n\nthe brief'
[[ $(cat "$tmp/last-arg") == "$expected" ]] || fail 'big preamble argument mismatch'

printf 'ALL PASS\n'
