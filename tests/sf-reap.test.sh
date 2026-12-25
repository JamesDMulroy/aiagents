#!/usr/bin/env bash
# Tests for bin/sf-reap.sh
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=${SF_REAP_SCRIPT:-$here/../bin/sf-reap.sh}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*"; exit 1; }

spool=$tmp/spool
fakebin=$tmp/fakebin
calls=$tmp/calls
cmds=$tmp/reap.cmds
mkdir -p "$spool" "$fakebin"

cat >"$fakebin/aiagents" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$calls"
echo "fake-aiagents-output"
EOF
chmod +x "$fakebin/aiagents"

allow_all=$tmp/allow-all.sh
printf '#!/usr/bin/env bash\nexit 0\n' >"$allow_all"
chmod +x "$allow_all"

out=$tmp/out
err=$tmp/err

# run_reap [env assignments...]: runs the script with the isolated environment
run_reap() {
  : >"$out"; : >"$err"
  env PATH="$fakebin:$PATH" SF_SPOOL="$spool" SF_REAP_FILE="$cmds" "$@" \
    bash "$script" >"$out" 2>"$err"
  rc=$?
}

reset() { rm -rf "$spool"; mkdir -p "$spool"; rm -f "$calls"; }

# 1. allowed command runs with its arguments
reset
printf '# comment\n\naiagents reap --x\n' >"$cmds"
run_reap
[ "$rc" = 0 ] || fail "allowed command: exit $rc, want 0"
[ -f "$calls" ] || fail "allowed command: fake aiagents was not run"
[ "$(cat "$calls")" = "reap --x" ] || fail "allowed command: arguments were '$(cat "$calls")'"
grep -q ' reaped=1 failed=0$' "$out" || fail "allowed command: stdout was '$(cat "$out")'"
grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z reaped=1 failed=0$' "$out" \
  || fail "allowed command: bad line format '$(cat "$out")'"
[ "$(wc -l <"$out")" = 1 ] || fail "stdout must hold only the REAP line"
grep -q fake-aiagents-output "$out" && fail "command output leaked to stdout"
grep -q fake-aiagents-output "$err" || fail "command output should go to stderr"
[ -f "$spool/plan/REAP" ] || fail "REAP file was not created"
[ "$(cat "$spool/plan/REAP")" = "$(cat "$out")" ] || fail "REAP file differs from stdout line"

# 2. refused command is not run and counts failed
reset
touch "$tmp/nothing"
printf 'rm -rf %s\n' "$tmp/nothing" >"$cmds"
run_reap
[ "$rc" = 1 ] || fail "refused command: exit $rc, want 1"
[ -e "$tmp/nothing" ] || fail "refused command was run"
grep -q ' reaped=0 failed=1$' "$out" || fail "refused command: stdout was '$(cat "$out")'"
grep -q '^refused: ' "$err" || fail "refused command: no refusal on stderr"

# 3. failing command counts failed and does not stop the next line
reset
printf 'bash -c "exit 3"\naiagents reap --y\n' >"$cmds"
run_reap SF_REAP_ALLOW_CMD="$allow_all"
[ "$rc" = 1 ] || fail "failing command: exit $rc, want 1"
[ "$(cat "$calls" 2>/dev/null)" = "reap --y" ] || fail "following line did not run"
grep -q ' reaped=1 failed=1$' "$out" || fail "failing command: stdout was '$(cat "$out")'"

# 4. timed-out command counts failed
reset
printf 'sleep 5\n' >"$cmds"
run_reap SF_REAP_ALLOW_CMD="$allow_all" SF_REAP_TIMEOUT=1
[ "$rc" = 1 ] || fail "timeout: exit $rc, want 1"
grep -q ' reaped=0 failed=1$' "$out" || fail "timeout: stdout was '$(cat "$out")'"

# 5. missing file
reset
rm -f "$cmds"
run_reap
[ "$rc" = 0 ] || fail "missing file: exit $rc, want 0"
[ "$(cat "$out")" = "reap: none" ] || fail "missing file: stdout was '$(cat "$out")'"

# 6. bad timeout
reset
printf 'aiagents reap --z\n' >"$cmds"
run_reap SF_REAP_TIMEOUT=abc
[ "$rc" = 2 ] || fail "bad timeout: exit $rc, want 2"
grep -q '^sf-reap: SF_REAP_TIMEOUT must be a number$' "$err" || fail "bad timeout: message was '$(cat "$err")'"
[ ! -f "$calls" ] || fail "bad timeout: a command ran"
[ ! -s "$out" ] || fail "bad timeout: stdout not empty"

echo PASS
