#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/bin/sf-piece.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=$tmp/work
mkdir -p "$dir"
printf 'brief\n' > "$tmp/brief"
cat > "$tmp/fake-agent" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
dir=$2
printf 'created\n' > "$dir/created.txt"
FAKE
chmod +x "$tmp/fake-agent"
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=
export SF_DEFAULT_MODEL=test-model
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
refused() { set +e; "$@" >/dev/null 2>&1; rc=$?; set -e; [[ $rc == 2 ]] || fail "expected refusal, got $rc"; }
base=(--to cj --dir "$dir" --files a,b,c --brief-file "$tmp/brief")
refused bash "$gate" "${base[@]}" --check true --files a,b,c,d,e,f,g,h,i,j,k,l,m
refused bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief"
python3 - "$tmp/brief" <<'PY'
import sys
open(sys.argv[1],"w").write("x"*12001)
PY
refused bash "$gate" "${base[@]}" --check true
printf 'brief\n' > "$tmp/brief"
bash "$gate" "${base[@]}" --check true >/dev/null || fail 'expected pass'
compgen -G "$SF_PIECE_LOCK_DIR/*.lock" >/dev/null || fail 'lock file missing under SF_PIECE_LOCK_DIR'
printf '{broken' > "$dir/bad.json"
set +e
bash "$gate" --to cj --dir "$dir" --files bad.json --brief-file "$tmp/brief" --check true >/dev/null 2>&1
rc=$?
set -e
[[ $rc == 1 ]] || fail "expected syntax fail, got $rc"
hash=$(printf '%s' "$(cd "$dir" && pwd)" | sha1sum | cut -d' ' -f1)
mkdir -p "$SF_PIECE_LOCK_DIR"
exec {fd}>"$SF_PIECE_LOCK_DIR/$hash.lock"
flock "$fd"
refused bash "$gate" "${base[@]}" --check true
flock -u "$fd"
exec {fd}>&-
[[ -s $SF_PIECE_LEDGER ]] || fail 'ledger missing'
[[ $(wc -l < "$SF_PIECE_LEDGER") -ge 2 ]] || fail 'ledger line missing'
mkdir -p "$tmp/state"
env -u SF_PIECE_LOCK_DIR SF_STATE_DIR="$tmp/state" bash "$gate" "${base[@]}" --check true >/dev/null || fail 'expected pass with SF_STATE_DIR'
compgen -G "$tmp/state/locks/*.lock" >/dev/null || fail 'lock file missing under SF_STATE_DIR/locks'
cat > "$tmp/fake-prefix" <<'FAKE'
#!/usr/bin/env bash
printf 'used\n' >> "$(dirname "$0")/prefix-marker"
exec "$@"
FAKE
chmod +x "$tmp/fake-prefix"
mkdir -p "$tmp/work-prefix"
out=$(SF_AGENT_PREFIX="$tmp/fake-prefix" bash "$gate" --to cj --dir "$tmp/work-prefix" --files a --brief-file "$tmp/brief" --check true) || fail 'expected pass with SF_AGENT_PREFIX script'
[[ $out == *result=pass* ]] || fail "expected result=pass with prefix, got: $out"
[[ -s $tmp/prefix-marker ]] || fail 'prefix script was not used'
[[ -f $tmp/work-prefix/created.txt ]] || fail 'launcher did not run behind the prefix'
mkdir -p "$tmp/work-empty"
out=$(SF_AGENT_PREFIX= bash "$gate" --to cj --dir "$tmp/work-empty" --files a --brief-file "$tmp/brief" --check true) || fail 'expected pass with empty SF_AGENT_PREFIX'
[[ $out == *result=pass* ]] || fail "expected result=pass with empty prefix, got: $out"
[[ -f $tmp/work-empty/created.txt ]] || fail 'launcher did not run with empty prefix'
printf 'ALL PASS\n'
