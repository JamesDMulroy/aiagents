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
cat > "$tmp/fake-agent" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
printf 'called\n' > "$(dirname "$0")/agent-called"
FAKE
chmod +x "$tmp/fake-agent"
write_launcher() { # name
  cat > "$launchers/$1" <<'LAUNCHER'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$(dirname "$0")/args-seen"
printf 'launcher says hi\n'
[[ ${MAKE_STRAY:-0} == 1 ]] && printf 'stray\n' > "$1/stray.txt"
exit "${LAUNCHER_RC:-0}"
LAUNCHER
}
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=
export SF_MODEL_ALIASES="fast=vendor-fast-1"
unset SF_LAUNCHER_DIR

status=0
# usage: run_gate ; runs the gate and returns its exit code, clearing earlier traces
run_gate() {
  rm -f "$tmp/agent-called" "$launchers/args-seen" "$dir/.piece-run.log"
  bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check true --model fast >/dev/null 2>&1
}
check() { # name expected actual
  if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi
}
agent_called() { [[ -e $tmp/agent-called ]] && echo yes || echo no; }

write_launcher cj
chmod +x "$launchers/cj"
rc=0; SF_LAUNCHER_DIR=$launchers run_gate || rc=$?
check launcher-run-succeeds 0 "$rc"
check launcher-gets-three-args "$dir
vendor-fast-1
$tmp/brief" "$(cat "$launchers/args-seen" 2>/dev/null || true)"
check launcher-replaces-agent-stub no "$(agent_called)"
check launcher-output-in-run-log "launcher says hi" "$(cat "$dir/.piece-run.log" 2>/dev/null || true)"
run_outside() {
  MAKE_STRAY=1 bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check true --model fast >/dev/null 2>&1
}
ledger_outside() {
  python3 -c 'import json,sys; print(json.dumps(json.loads(open(sys.argv[1]).readlines()[-1])["outside"]))' "$SF_PIECE_LEDGER"
}
check run-log-not-outside '[]' "$(ledger_outside)"
rc=0; MAKE_STRAY=1 SF_LAUNCHER_DIR=$launchers run_outside || rc=$?
check stray-run-succeeds 0 "$rc"
check stray-reported-without-run-log '["stray.txt"]' "$(ledger_outside)"

rc=0; (cd "$tmp" && SF_LAUNCHER_DIR=$launchers bash "$gate" --to cj --dir "$dir" --files a --brief-file brief --check true --model gpt-6-luna >/dev/null 2>&1) || rc=$?
check relative-brief-path-is-made-absolute "$dir
gpt-6-luna
$tmp/brief" "$(cat "$launchers/args-seen" 2>/dev/null || true)"

rc=0; LAUNCHER_RC=3 SF_LAUNCHER_DIR=$launchers run_gate || rc=$?
check launcher-exit-3-is-failure 1 "$rc"

rc=0; SF_LAUNCHER_DIR=$tmp/empty run_gate || rc=$?
check missing-folder-runs-agent-stub yes "$(agent_called)"

mkdir -p "$tmp/other"
rc=0; SF_LAUNCHER_DIR=$tmp/other run_gate || rc=$?
check no-file-for-account-runs-agent-stub yes "$(agent_called)"

mkdir -p "$tmp/plain"
write_launcher cj
cp "$launchers/cj" "$tmp/plain/cj"
chmod -x "$tmp/plain/cj"
rc=0; SF_LAUNCHER_DIR=$tmp/plain run_gate || rc=$?
check non-executable-file-ignored yes "$(agent_called)"
check non-executable-file-run-succeeds 0 "$rc"
check non-executable-file-launcher-not-run no "$([[ -e $tmp/plain/args-seen ]] && echo yes || echo no)"

rc=0; SF_LAUNCHER_DIR= run_gate || rc=$?
check empty-setting-runs-agent-stub yes "$(agent_called)"

rc=0; run_gate || rc=$?
check unset-runs-agent-stub yes "$(agent_called)"
check unset-run-succeeds 0 "$rc"

exit "$status"
