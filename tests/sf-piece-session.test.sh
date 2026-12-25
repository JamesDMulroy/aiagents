#!/usr/bin/env bash
# A --session whose transcript is missing or empty starts a fresh session; a good one resumes.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/bin/sf-piece.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=$tmp/work; mkdir -p "$dir" "$tmp/sessions"
printf 'brief\n' > "$tmp/brief"
cat > "$tmp/fake-agent" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$(dirname "$0")/args-seen"
FAKE
chmod +x "$tmp/fake-agent"
if ! command -v flock >/dev/null 2>&1; then # Windows Git Bash has no flock: stub it
  mkdir -p "$tmp/bin"; printf '#!/bin/sh
exit 0
' > "$tmp/bin/flock"; chmod +x "$tmp/bin/flock"; export PATH="$tmp/bin:$PATH"
fi
if ! python3 -c 1 >/dev/null 2>&1 && command -v python >/dev/null 2>&1; then # Windows: python3 is a Store stub
  mkdir -p "$tmp/bin"; printf '#!/bin/sh
exec python "$@"
' > "$tmp/bin/python3"; chmod +x "$tmp/bin/python3"; export PATH="$tmp/bin:$PATH"
fi
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX= SF_SESSIONS_DIR=$tmp/sessions
status=0
check() { if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi; }
run_gate() { bash "$gate" --to cj --model m --dir "$dir" --files a --brief-file "$tmp/brief" --check true "$@"; }

rc=0; run_gate --session abc123 >/dev/null 2>"$tmp/err" || rc=$?
check missing-transcript-not-refused 0 "$rc"
check missing-transcript-noted yes "$(grep -q 'starting a fresh session' "$tmp/err" && echo yes || echo no)"
check missing-transcript-no-resume no "$(grep -q ' resume ' "$tmp/args-seen" && echo yes || echo no)"

: > "$tmp/sessions/rollout-abc123.jsonl"
rc=0; run_gate --session abc123 >/dev/null 2>"$tmp/err" || rc=$?
check empty-transcript-fresh yes "$(grep -q 'starting a fresh session' "$tmp/err" && echo yes || echo no)"

printf '{}\n' > "$tmp/sessions/rollout-abc123.jsonl"
rc=0; run_gate --session abc123 >/dev/null 2>"$tmp/err" || rc=$?
check good-transcript-resumes yes "$(grep -q 'exec resume abc123 ' "$tmp/args-seen" && echo yes || echo no)"
check good-transcript-silent no "$(grep -q 'fresh session' "$tmp/err" && echo yes || echo no)"
exit "$status"
