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
unset SF_MODEL_ALIASES

status=0
# usage: model_seen NAME... ; runs the gate with --model $1, prints model the worker got
model_seen() {
  rm -f "$tmp/model-seen"
  bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check true --model "$1" >/dev/null 2>&1 || return 1
  cat "$tmp/model-seen"
}
check() { # name expected actual
  if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi
}

got=$(SF_MODEL_ALIASES="fast=vendor-fast-1 big=vendor-big-2" model_seen big || true)
check custom-pair-maps-short-to-full vendor-big-2 "$got"

got=$(SF_MODEL_ALIASES="fast=vendor-fast-1 big=vendor-big-2" model_seen other-model || true)
check unlisted-name-passes-through other-model "$got"

got=$(SF_MODEL_ALIASES="" model_seen reserve || true)
check empty-setting-means-no-aliases reserve "$got"

got=$(model_seen reserve || true)
check unset-means-no-aliases reserve "$got"

got=$(SF_MODEL_ALIASES="nopair =novalue noname= fast=vendor-fast-1" model_seen fast || true)
check malformed-pair-ignored-others-work vendor-fast-1 "$got"
got=$(SF_MODEL_ALIASES="nopair =novalue noname= fast=vendor-fast-1" model_seen nopair || true)
check malformed-pair-name-passes-through nopair "$got"

exit "$status"
