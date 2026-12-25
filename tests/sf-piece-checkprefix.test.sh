#!/usr/bin/env bash
# SF_CHECK_PREFIX: the command put in front of the check.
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
exit 0
FAKE
cat > "$tmp/prefix" <<'PREFIX'
#!/usr/bin/env bash
# Records the words it was given and where it ran, drops its own two words, then runs the rest.
printf '%s\n' "$PWD" > "$(dirname "$0")/prefix-cwd"
printf '%s\n' "$@" > "$(dirname "$0")/prefix-args"
shift 2
exec "$@"
PREFIX
chmod +x "$tmp/fake-agent" "$tmp/prefix"
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=

status=0
# usage: run_gate CHECK ; runs the gate with that check and returns its exit code
run_gate() {
  rm -f "$tmp/prefix-cwd" "$tmp/prefix-args"
  bash "$gate" --to cj --dir "$dir" --files a --brief-file "$tmp/brief" --check "$1" --model m >/dev/null 2>&1
}
check() { # name expected actual
  if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi
}

unset SF_CHECK_PREFIX
rc=0; run_gate true || rc=$?
check "unset: the check runs directly and passes" 0 "$rc"
check "unset: the prefix is not called" no "$([[ -e $tmp/prefix-args ]] && echo yes || echo no)"

export SF_CHECK_PREFIX=
rc=0; run_gate true || rc=$?
check "empty: the check runs directly and passes" 0 "$rc"

export SF_CHECK_PREFIX="$tmp/prefix one two"
rc=0; run_gate 'echo checked > check-ran' || rc=$?
check "set: the gate passes" 0 "$rc"
check "set: the prefix gets its own words, then bash -c and the check" \
  "one two bash -c echo checked > check-ran" "$(tr '\n' ' ' < "$tmp/prefix-args" | sed 's/ $//')"
check "set: the prefix runs in the piece folder" "$(cd "$dir" && pwd)" "$(cat "$tmp/prefix-cwd")"
check "set: the check ran through the prefix" yes "$([[ -e $dir/check-ran ]] && echo yes || echo no)"

rc=0; run_gate false || rc=$?
check "set: a failing check still fails the piece" 1 "$rc"

exit "$status"
