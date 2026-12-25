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
printf '%s\n' "$1" > "$(dirname "$0")/account-seen"
FAKE
chmod +x "$tmp/fake-agent"
export SF_AGENT_RUN=$tmp/fake-agent SF_PIECE_LEDGER=$tmp/ledger.jsonl SF_PIECE_LOCK_DIR=$tmp/locks
export SF_AGENT_PREFIX=
unset SF_ACCOUNTS

status=0
rc=0
err=
seen=
# usage: run_gate NAME ; runs the gate with --to NAME, sets rc, err (stderr) and seen (account the worker got)
run_gate() {
  rm -f "$tmp/account-seen"
  rc=0
  err=$(bash "$gate" --to "$1" --dir "$dir" --files a --brief-file "$tmp/brief" --check true --model m 2>&1 >/dev/null) || rc=$?
  seen=
  if [[ -f $tmp/account-seen ]]; then seen=$(cat "$tmp/account-seen"); fi
}
check() { # name expected actual
  if [[ $2 == "$3" ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (expected %q, got %q)\n' "$1" "$2" "$3"; status=1; fi
}
contains() { # name text haystack
  if [[ $3 == *"$2"* ]]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s (%q not in %q)\n' "$1" "$2" "$3"; status=1; fi
}

run_gate cj
check default-cj-accepted-rc 0 "$rc"
check default-cj-accepted-worker-account cj "$seen"

run_gate zz
check default-zz-refused-rc 2 "$rc"
contains default-zz-refused-names-list 'must be one of: cj cf' "$err"
check default-zz-refused-worker-not-called "" "$seen"

SF_ACCOUNTS="w1 w2" run_gate w2
check custom-w2-accepted-rc 0 "$rc"
check custom-w2-accepted-worker-account w2 "$seen"

SF_ACCOUNTS="w1 w2" run_gate cj
check custom-cj-refused-rc 2 "$rc"
contains custom-cj-refused-names-list 'must be one of: w1 w2' "$err"

SF_ACCOUNTS="" run_gate cj
check empty-setting-refuses-cj-rc 2 "$rc"
check empty-setting-refuses-cj-worker-not-called "" "$seen"

run_gate "a b"
check name-with-space-refused-rc 2 "$rc"
contains name-with-space-refused-text 'not a valid account name' "$err"

run_gate "../x"
check name-with-dots-refused-rc 2 "$rc"
contains name-with-dots-refused-text 'not a valid account name' "$err"

exit "$status"
