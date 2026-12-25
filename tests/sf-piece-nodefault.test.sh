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
prev=
for arg in "$@"; do
  if [[ $prev == -m ]]; then printf '%s\n' "$arg" > "$(dirname "$0")/model-seen"; fi
  prev=$arg
done
FAKE
chmod +x "$tmp/fake-agent"
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=
unset SF_MODEL_ALIASES SF_DEFAULT_MODEL

status=0
run_gate() { # extra gate args...
  bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check true "$@"
}
check() { # name expected actual
  if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi
}

rc=0
run_gate >/dev/null 2>&1 || rc=$?
check unset-default-no-model-refused 2 "$rc"

rc=0
SF_DEFAULT_MODEL= run_gate >/dev/null 2>&1 || rc=$?
check empty-default-no-model-refused 2 "$rc"

rm -f "$tmp/model-seen"
SF_DEFAULT_MODEL=m-one run_gate >/dev/null 2>&1 || true
got=$(cat "$tmp/model-seen" 2>/dev/null || true)
check default-setting-used m-one "$got"

rm -f "$tmp/model-seen"
SF_DEFAULT_MODEL=m-one run_gate --model m-two >/dev/null 2>&1 || true
got=$(cat "$tmp/model-seen" 2>/dev/null || true)
check flag-overrides-default m-two "$got"

exit "$status"
