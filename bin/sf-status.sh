#!/usr/bin/env bash
# sf-status: shows what every worker slot is doing. Read-only: it never writes, moves or deletes anything.
#
# Usage: sf-status.sh [--failed | --stuck | --json | --leftovers]
#   (no argument)  a summary line, then one line per active or held chain
#   --failed       a summary line, then one line per failed piece
#   --stuck        a summary line, then one line per accepted piece that was never pushed: chain, piece, qc time, reason
#   --json         the summary and the chain lines as one JSON object on one line
#   --leftovers    one line with disk use and leftover entry counts
#
# Settings (environment):
#   SF_SPOOL      spool root, default /var/lib/aiagents/spool (chains are read from $SF_SPOOL/chains)
#   SF_STATE_DIR  shared state folder, default /var/lib/aiagents (spool is $SF_STATE_DIR/spool)
#   SF_SLOTS      number of chains that should be active, default 4
#   SF_STALL_MIN  minutes without a ledger row after which an active chain is stalled, default 45
#   SF_STUCK_MIN  minutes after which an accepted piece with no push row is stuck, default 30
#   SF_REASON_MAX longest failure reason printed, in characters, default 120
#   SF_NOW        fixed "now" as ISO 8601 UTC, e.g. 2026-12-02T09:00:00Z; default: the clock (for tests)
#   SF_WORK       work folder for leftover counts, default $SF_STATE_DIR/work
#   SF_TMP        temporary folder for aia-* leftover counts, default /tmp
#   SF_DISK_ALERT disk use percentage that returns exit 1, default 80
#   SF_DISK_PCT   disk use override (tests only; digits only)
#
# Exit code: 0 when active equals SF_SLOTS and nothing is stalled; 1 when a slot is empty or a chain is
#   stalled or a piece is stuck; 2 on a usage error or a missing spool folder.
set -euo pipefail
# Optional machine settings file (NAME=value lines); the environment wins.
if [ -z "${SF_STATE_DIR:-}" ] && [ -r "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}" ]; then . "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}"; fi
export LC_COLLATE=C
shopt -s nullglob

die() { echo "sf-status: $*" >&2; exit 2; }

mode=text
case $# in
  0) ;;
  1) case $1 in
       --failed) mode=failed ;;
       --stuck) mode=stuck ;;
       --json) mode=json ;;
       --leftovers) mode=leftovers ;;
       *) die "unknown argument: $1 (use --failed, --stuck, --json or --leftovers)" ;;
     esac ;;
  *) die "too many arguments (use --failed, --stuck, --json or --leftovers)" ;;
esac

number() { # name value
  case $2 in ''|*[!0-9]*) die "$1 must be a number" ;; esac
  [ "${#2}" -le 9 ] || die "$1 is too large"
}
SPOOL=${SF_SPOOL:-${SF_STATE_DIR:-/var/lib/aiagents}/spool}
number SF_SLOTS "${SF_SLOTS:-4}";         SLOTS=$((10#${SF_SLOTS:-4}))
number SF_STALL_MIN "${SF_STALL_MIN:-45}"; STALL=$((10#${SF_STALL_MIN:-45}))
number SF_STUCK_MIN "${SF_STUCK_MIN:-30}"; STUCK=$((10#${SF_STUCK_MIN:-30}))
number SF_REASON_MAX "${SF_REASON_MAX:-120}"; REASON_MAX=$((10#${SF_REASON_MAX:-120}))
if [ "$mode" = leftovers ]; then
  alert=${SF_DISK_ALERT:-80}
  number SF_DISK_ALERT "$alert"
  alert=$((10#$alert))
  if [ "${SF_DISK_PCT+x}" = x ]; then
    number SF_DISK_PCT "$SF_DISK_PCT"
    disk=$((10#$SF_DISK_PCT))
  else
    disk=$(df -P "${SF_STATE_DIR:-/var/lib/aiagents}" 2>/dev/null | awk 'NR == 2 { sub(/%$/, "", $5); print $5 }')
    case $disk in ''|*[!0-9]*) die "could not determine disk use for ${SF_STATE_DIR:-/var/lib/aiagents}" ;; esac
  fi
  work=${SF_WORK:-${SF_STATE_DIR:-/var/lib/aiagents}/work}
  tmpdir=${SF_TMP:-/tmp}
  work_entries=0
  if [ -d "$work" ]; then
    entries=("$work"/* "$work"/.[!.]* "$work"/..?*)
    work_entries=${#entries[@]}
  fi
  spool_kb=0
  if [ -d "$SPOOL" ]; then spool_kb=$(du -sk "$SPOOL" | awk '{print $1}'); fi
  tmp_aia=0
  if [ -d "$tmpdir" ]; then
    for entry in "$tmpdir"/aia-*; do [ -e "$entry" ] || continue; tmp_aia=$((tmp_aia + 1)); done
  fi
  printf 'disk=%s%% work_entries=%s spool_kb=%s tmp_aia=%s\n' "$disk" "$work_entries" "$spool_kb" "$tmp_aia"
  [ "$disk" -lt "$alert" ] && exit 0 || exit 1
fi
[ -d "$SPOOL" ] || die "spool folder not found: $SPOOL"
C=$SPOOL/chains

# awk: seconds since 1970 for an ISO 8601 UTC time, -1 when it does not parse
EPOCH='function epoch(s,  y, m, d, hh, mm, ss, era, yoe, doy, doe, days) {
  if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) return -1
  if (substr(s, 20) !~ /^(\.[0-9]+)?Z?$/) return -1
  y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
  hh = substr(s, 12, 2) + 0; mm = substr(s, 15, 2) + 0; ss = substr(s, 18, 2) + 0
  if (m < 1 || m > 12 || d < 1 || d > 31 || hh > 23 || mm > 59 || ss > 60) return -1
  if (y < 1) return -1
  days = (m == 2 ? 28 + (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) : \
          (m == 4 || m == 6 || m == 9 || m == 11 ? 30 : 31))
  if (d > days) return -1
  if (m <= 2) y--
  era = int(y / 400); yoe = y - era * 400
  doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
  doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
  return (era * 146097 + doe - 719468) * 86400 + hh * 3600 + mm * 60 + ss
}'

if [ -n "${SF_NOW:-}" ]; then
  now=$(awk -v t="$SF_NOW" "$EPOCH"' BEGIN { printf "%.0f\n", epoch(t) }')
  [ "$now" -ge 0 ] || die "SF_NOW is not an ISO 8601 UTC time: $SF_NOW"
else
  now=$(date -u +%s)
fi

# newest ledger row per chain: chain, epoch, stage, result
declare -A led_t led_s led_r
if [ -r "$C/ledger.tsv" ]; then
  while IFS=$'\t' read -r c t s r; do
    led_t[$c]=$t; led_s[$c]=$s; led_r[$c]=$r
  done < <(awk -F'\t' "$EPOCH"'
    { t = epoch($1); if (t < 0 || $2 == "") next
      if (!($2 in best) || t >= best[$2]) { best[$2] = t; st[$2] = $4; rs[$2] = $5 } }
    END { for (c in best) printf "%s\t%.0f\t%s\t%s\n", c, best[c], (st[c] == "" ? "-" : st[c]), (rs[c] == "" ? "-" : rs[c]) }
  ' "$C/ledger.tsv")
fi

# accepted pieces whose push never passed: chain, piece, qc time, reason (sorted)
s_line=()
if [ -r "$C/ledger.tsv" ]; then
  while IFS= read -r line; do
    s_line+=("$line")
  done < <(awk -F'\t' -v now="$now" -v lim=$((STUCK * 60)) "$EPOCH"'
    { t = epoch($1); if (t < 0 || $2 == "" || $3 == "") next
      k = $2 SUBSEP $3
      if ($4 == "qc") {
        if (!(k in qt) || t > qt[k] || (t == qt[k] && NR > qn[k])) { qt[k] = t; qn[k] = NR; qr[k] = $5; qw[k] = $1 }
      } else if ($4 == "push") { n = ++np[k]; pt[k, n] = t; pn[k, n] = NR; pr[k, n] = $5 }
    }
    END {
      for (k in qt) {
        if (qr[k] != "ACCEPT") continue
        after = 0; pass = 0
        for (i = 1; i <= np[k]; i++)
          if (pt[k, i] > qt[k] || (pt[k, i] == qt[k] && pn[k, i] > qn[k])) { after++; if (pr[k, i] == "pass") pass = 1 }
        if (after == 0) { if (now - qt[k] <= lim) continue; why = "no push row" }
        else if (pass) continue
        else why = "push failed"
        split(k, a, SUBSEP)
        m++; out[m] = a[1] "\t" a[2] "\t" qw[k] "\t" why
      }
      for (i = 2; i <= m; i++) { v = out[i]; for (j = i - 1; j > 0 && out[j] > v; j--) out[j + 1] = out[j]; out[j + 1] = v }
      for (i = 1; i <= m; i++) print out[i]
    }
  ' "$C/ledger.tsv")
fi
stuck=${#s_line[@]}

# first ITEM= line of a job file, quotes removed, "-" when there is none; result in ITEM_V
item_of() {
  local line v=-
  if [ -r "$1" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in ITEM=*) v=${line#ITEM=}; break ;; esac
    done < "$1"
  fi
  v=${v%$'\r'}
  case $v in
    \'*\') v=${v#\'}; v=${v%\'} ;;
    \"*\") v=${v#\"}; v=${v%\"} ;;
  esac
  [ -n "$v" ] || v=-
  ITEM_V=$v
}

active=0 waiting=0 held=0 stalled=0 failed=0
r_chain=() r_state=() r_item=() r_piece=() r_last=() r_age=() f_line=()
for d in "$C"/*/; do
  d=${d%/}; name=${d##*/}

  fj=("$d"/failed/*.job)
  for f in "${fj[@]+"${fj[@]}"}"; do
    base=${f##*/}; base=${base%.job}
    item_of "$f"
    reason=
    if [ -r "$d/failed/$base.reason" ]; then
      IFS= read -r -d '' reason < "$d/failed/$base.reason" || true
      while [[ $reason == *$'\n' ]]; do reason=${reason%$'\n'}; done
      reason=${reason//$'\n'/ }
      reason=${reason:0:REASON_MAX}
    fi
    line="$name $base item=$ITEM_V"
    [ -z "$reason" ] || line="$line $reason"
    f_line+=("$line")
    failed=$((failed + 1))
  done

  pj=("$d"/pieces/*.job)
  [ "${#pj[@]}" -gt 0 ] || continue
  piece=${pj[0]##*/}; piece=${piece%.job}
  item_of "${pj[0]}"

  if [ -e "$d/HOLD" ]; then
    state=held; held=$((held + 1))
  else
    state=active; active=$((active + 1)); waiting=$((waiting + ${#pj[@]}))
  fi

  last=- age=-
  if [ -n "${led_t[$name]+x}" ]; then
    secs=$((now - ${led_t[$name]}))
    [ "$secs" -ge 0 ] || secs=0
    last=${led_s[$name]}:${led_r[$name]}; age=$((secs / 60))
    if [ "$state" = active ] && [ "$secs" -gt $((STALL * 60)) ]; then state=stalled; fi
  elif [ "$state" = active ]; then
    state=stalled
  fi
  [ "$state" != stalled ] || stalled=$((stalled + 1))

  r_chain+=("$name"); r_state+=("$state"); r_item+=("$ITEM_V"); r_piece+=("$piece"); r_last+=("$last"); r_age+=("$age")
done

summary="slots $active/$SLOTS waiting=$waiting held=$held stalled=$stalled failed=$failed stuck_push=$stuck"

jesc() { # text; result in J
  local s=$1
  s=${s//\\/\\\\}; s=${s//\"/\\\"}
  s=${s//$'\t'/\\t}; s=${s//$'\r'/\\r}; s=${s//$'\n'/\\n}
  J=${s//[[:cntrl:]]/?}
}

case $mode in
  json)
    chains=
    for ((i = 0; i < ${#r_chain[@]}; i++)); do
      jesc "${r_chain[i]}"; a=$J; jesc "${r_item[i]}"; b=$J; jesc "${r_piece[i]}"; e=$J; jesc "${r_last[i]}"; g=$J
      age=${r_age[i]}; [ "$age" != - ] || age=null
      printf -v obj '{"chain":"%s","state":"%s","item":"%s","piece":"%s","last":"%s","age_min":%s}' \
        "$a" "${r_state[i]}" "$b" "$e" "$g" "$age"
      chains=${chains:+$chains,}$obj
    done
    printf '{"slots":%s,"active":%s,"waiting":%s,"held":%s,"stalled":%s,"failed":%s,"stuck_push":%s,"chains":[%s]}\n' \
      "$SLOTS" "$active" "$waiting" "$held" "$stalled" "$failed" "$stuck" "$chains"
    ;;
  failed)
    echo "$summary"
    for ((i = 0; i < ${#f_line[@]}; i++)); do echo "${f_line[i]}"; done
    ;;
  stuck)
    echo "$summary"
    for ((i = 0; i < ${#s_line[@]}; i++)); do echo "${s_line[i]}"; done
    ;;
  *)
    echo "$summary"
    for ((i = 0; i < ${#r_chain[@]}; i++)); do
      age=${r_age[i]}; [ "$age" = - ] || age=${age}m
      echo "${r_chain[i]} ${r_state[i]} item=${r_item[i]} piece=${r_piece[i]} last=${r_last[i]} age=$age"
    done
    ;;
esac

if [ "$active" -eq "$SLOTS" ] && [ "$stalled" -eq 0 ] && [ "$stuck" -eq 0 ]; then exit 0; fi
exit 1
