#!/usr/bin/env bash
# Decide whether one command line may be run by the reaper.
# Usage: sf-reap-allow.sh "<line>"
# Env: SF_REAP_ALLOW (list of allowed prefixes), SF_REAP_SEP (list separator).
set -u

if [ "$#" -lt 1 ]; then
  echo "sf-reap-allow: usage: sf-reap-allow.sh <line>" >&2
  exit 2
fi

line=$1
sep=${SF_REAP_SEP:-;}
list=${SF_REAP_ALLOW:-aiagents reap}

rest=$list
while :; do
  case $rest in
    *"$sep"*) item=${rest%%"$sep"*}; rest=${rest#*"$sep"}; more=1 ;;
    *) item=$rest; rest=; more=0 ;;
  esac
  item=${item#"${item%%[! ]*}"}
  item=${item%"${item##*[! ]}"}
  if [ -n "$item" ]; then
    case $line in
      "$item"|"$item "*) exit 0 ;;
    esac
  fi
  [ "$more" = 1 ] || break
done

echo "refused: $line" >&2
exit 1
