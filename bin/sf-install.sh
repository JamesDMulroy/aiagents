#!/usr/bin/env bash
# sf-install: installs the harness scripts on this host from the repo, safely. No model runs here.
#
# Usage: sf-install.sh [--dry-run | --rollback | --retire] [--force]
#   (none)      install every name whose target is missing or differs from the source
#   --dry-run   print what would be installed; write nothing; exit 0
#   --rollback  put each <name>.prev back over its target
#   --retire    remove retired scripts named by SF_RETIRE_NAMES
#   --force     install or roll back even when the host is BUSY
# Exit codes: 0 done, 2 refused (bad argument, missing or broken source, bad settings), 3 host BUSY.
#
# The host is BUSY when a chain folder without a HOLD file holds a piece job:
#   $SF_SPOOL/chains/*/pieces/*.job. A busy host is never changed without --force.
# Each target is replaced by a rename, so a running reader never sees half a file. The file it
#   replaces is kept as <name>.prev (one generation) for --rollback.
#
# Settings (environment):
#   SF_INSTALL_SRC     folder with the source scripts <name>.sh, default: the bin folder of this script
#   SF_INSTALL_DIR     target folder, files are written as <name> (no extension), default /usr/local/bin
#   SF_INSTALL_NAMES   space-separated names, default "sf-piece"
#   SF_RETIRE_NAMES    space-separated retired names for --retire
#   SF_SPOOL           spool root used for the BUSY check, default /var/lib/aiagents/spool
#   SF_STATE_DIR       shared state folder, default /var/lib/aiagents
#   SF_INSTALL_PREFIX  command put in front of every write to the target folder; unset: sudo,
#                      set to an empty string: no prefix
set -euo pipefail
# Optional machine settings file (NAME=value lines); the environment wins.
if [ -z "${SF_STATE_DIR:-}" ] && [ -r "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}" ]; then . "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}"; fi

usage() { echo "usage: sf-install.sh [--dry-run | --rollback | --retire] [--force]" >&2; exit 2; }
die() { echo "sf-install: $*" >&2; exit "${2:-2}"; }

dry=0 roll=0 retire=0 force=0
for a in "$@"; do
  case $a in
    --dry-run) dry=1 ;;
    --rollback) roll=1 ;;
    --retire) retire=1 ;;
    --force) force=1 ;;
    *) usage ;;
  esac
done
[ "$dry" = 0 ] || [ "$roll" = 0 ] || usage
[ "$retire" = 0 ] || [ "$roll" = 0 ] || usage

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=${SF_INSTALL_SRC:-$here}
dir=${SF_INSTALL_DIR:-/usr/local/bin}
spool=${SF_SPOOL:-${SF_STATE_DIR:-/var/lib/aiagents}/spool}
if [ -z "${SF_INSTALL_PREFIX+x}" ]; then
  pfx=(sudo)
else
  read -r -a pfx <<< "$SF_INSTALL_PREFIX" || true
fi
read -r -a names <<< "${SF_INSTALL_NAMES:-sf-piece}" || true
[ "${#names[@]}" -gt 0 ] || die "SF_INSTALL_NAMES is empty"
for n in "${names[@]}"; do
  case $n in ''|.*|-*|*[!A-Za-z0-9._-]*) die "bad name: $n" ;; esac
done

if [ "$retire" = 1 ]; then
  read -r -a retire_names <<< "${SF_RETIRE_NAMES:-}" || true
  [ "${#retire_names[@]}" -gt 0 ] || die "SF_RETIRE_NAMES is empty"
  for n in "${retire_names[@]}"; do
    case $n in ''|.*|-*|*[!A-Za-z0-9._-]*) die "bad name: $n" ;; esac
    for installed in "${names[@]}"; do
      [ "$n" != "$installed" ] || die "cannot retire installed name: $n"
    done
  done
fi

w() { "${pfx[@]+"${pfx[@]}"}" "$@"; }

busy() {
  local c f
  for c in "$spool"/chains/*/; do
    [ -d "$c" ] && [ ! -e "$c/HOLD" ] || continue
    for f in "$c"pieces/*.job; do
      [ -e "$f" ] && return 0
    done
  done
  return 1
}

if [ "$roll" = 0 ] && [ "$retire" = 0 ]; then
  bad=0
  for n in "${names[@]}"; do
    f=$src/$n.sh
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then
      echo "sf-install: missing source $f" >&2; bad=1
    elif ! bash -n "$f" >/dev/null 2>&1; then
      echo "sf-install: syntax error in $f" >&2; bad=1
    fi
  done
  [ "$bad" = 0 ] || exit 2
fi

if [ "$dry" = 1 ]; then
  if [ "$retire" = 1 ]; then
    for n in "${retire_names[@]}"; do
      found=0
      for f in "$dir/$n" "$dir/$n.prev" "$dir/$n.bak"*; do
        [ -f "$f" ] || continue
        found=1
        echo "would retire ${f##*/}"
      done
      [ "$found" = 1 ] || echo "absent $n"
    done
    if busy; then echo busy; fi
    exit 0
  fi
  for n in "${names[@]}"; do
    s=$(sha256sum < "$src/$n.sh"); s=${s%% *}
    if [ -f "$dir/$n" ] && [ "$(sha256sum < "$dir/$n")" = "$s  -" ]; then
      echo "unchanged $n $s"
    else
      echo "would install $n"
    fi
  done
  if busy; then echo busy; fi
  exit 0
fi

if [ "$force" = 0 ] && busy; then
  die "host is busy: a chain has pieces waiting (use --force to override)" 3
fi
[ -d "$dir" ] || die "target folder missing: $dir"

if [ "$retire" = 1 ]; then
  for n in "${retire_names[@]}"; do
    found=0
    for f in "$dir/$n" "$dir/$n.prev" "$dir/$n.bak"*; do
      [ -f "$f" ] || continue
      found=1
      w rm -f -- "$f" || die "cannot retire ${f##*/}" 1
      echo "retired ${f##*/}"
    done
    [ "$found" = 1 ] || echo "absent $n"
  done
  exit 0
fi

if [ "$roll" = 1 ]; then
  for n in "${names[@]}"; do
    if [ -f "$dir/$n.prev" ]; then
      w mv -fT "$dir/$n.prev" "$dir/$n" || die "cannot roll back $n" 1
      echo "rolled back $n"
    else
      echo "no previous $n"
    fi
  done
  exit 0
fi

for n in "${names[@]}"; do
  s=$(sha256sum < "$src/$n.sh"); s=${s%% *}
  if [ -f "$dir/$n" ] && [ "$(sha256sum < "$dir/$n")" = "$s  -" ]; then
    echo "unchanged $n $s"
    continue
  fi
  new=$dir/.$n.new
  if ! { w cp "$src/$n.sh" "$new" && w chmod 755 "$new" \
      && { [ ! -f "$dir/$n" ] || { w cp "$dir/$n" "$dir/$n.prev" && w chmod 755 "$dir/$n.prev"; }; } \
      && w mv -fT "$new" "$dir/$n"; }; then
    w rm -f "$new" || true
    die "cannot install $n" 1
  fi
  echo "installed $n $s"
done
