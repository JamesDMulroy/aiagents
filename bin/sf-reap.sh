#!/usr/bin/env bash
# Run the toolkit sweeper commands once.
# Env: SF_REAP_FILE (command list), SF_REAP_TIMEOUT (seconds per command),
#      SF_REAP_ALLOW_CMD (allow script), SF_SPOOL (spool folder).
#      SF_STATE_DIR (default /var/lib/aiagents) gives the default spool: $SF_STATE_DIR/spool.
set -u
# Optional machine settings file (NAME=value lines); the environment wins.
if [ -z "${SF_STATE_DIR:-}" ] && [ -r "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}" ]; then . "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}"; fi

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
file=${SF_REAP_FILE:-/etc/sf-agents/reap.cmds}
limit=${SF_REAP_TIMEOUT:-60}
allow=${SF_REAP_ALLOW_CMD:-$here/sf-reap-allow.sh}
spool=${SF_SPOOL:-${SF_STATE_DIR:-/var/lib/aiagents}/spool}

case $limit in
  ''|*[!0-9]*)
    echo "sf-reap: SF_REAP_TIMEOUT must be a number" >&2
    exit 2
    ;;
esac

if [ ! -f "$file" ]; then
  echo "reap: none"
  exit 0
fi

ok=0
bad=0
while IFS= read -r line <&3 || [ -n "$line" ]; do
  case $line in
    ''|'#'*) continue ;;
  esac
  if ! bash "$allow" "$line" </dev/null >&2; then
    bad=$((bad + 1))
    continue
  fi
  if timeout "$limit" bash -c "$line" </dev/null >&2; then
    ok=$((ok + 1))
  else
    bad=$((bad + 1))
  fi
done 3<"$file"

stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
result="$stamp reaped=$ok failed=$bad"

mkdir -p "$spool/plan" || exit 1
printf '%s\n' "$result" >>"$spool/plan/REAP" || exit 1
printf '%s\n' "$result"

[ "$bad" -eq 0 ]
