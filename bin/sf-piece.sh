#!/usr/bin/env bash
# SF_PIECE_LOCK_DIR sets the folder that holds the per-DIR lock files.
# When unset or empty it is ${SF_STATE_DIR:-/var/lib/aiagents}/locks.
# SF_PIECE_LEDGER sets the ledger file. When unset or empty it is
# ${SF_STATE_DIR:-/var/lib/aiagents}/pieces.jsonl.
# SF_AGENT_PREFIX sets the command put in front of the worker launcher. When
# unset it is sudo. When set to an empty string there is no prefix and the
# launcher is started directly. Otherwise its words, split on spaces, are the
# prefix (for example "sudo -n").
# SF_MODEL_ALIASES is a space-separated list of short=full pairs (for example
# "fast=vendor-fast-1 big=vendor-big-2"). When --model equals a short name the
# full name is passed to the worker; any other name passes through unchanged.
# When unset or set to an empty string there are no aliases (a name passes
# through unchanged). A pair without "=" or with an empty side is ignored.
# SF_ACCOUNTS is a space-separated list of the worker account names that --to
# may name, or a comma-separated list of names. When unset it is "cj cf". When
# set to an empty string no account is allowed. SF_QUOTA_PATTERN is the
# case-insensitive extended regex used to recognize quota failures in launcher
# output; its default is "usage limit|rate limit|quota|out of credits|too many requests".
# With SF_CONFIDENTIAL=1, names in SF_PUBLIC_ACCOUNTS (space-separated, default
# "jimmy") are skipped without launching.
# SF_LAUNCHER_DIR is a folder of per-account launcher programs. When it is set
# and the file "$SF_LAUNCHER_DIR/<account>" exists and is executable, that file
# is run in place of the fixed worker command, after the same prefix, as
#   <launcher> DIR MODEL BRIEF_FILE
# where DIR is the folder, MODEL is the model name after alias mapping and
# BRIEF_FILE is the absolute path of the --brief-file. A launcher edits files in
# DIR and exits 0 on success; its output goes to DIR/.piece-run.log and its exit
# code is used like the worker's (124 timeout, 0 go on to the checks, other
# fail). When unset or empty, or the file is missing or not executable, the
# fixed worker command runs.
# SF_PREAMBLE_FILE names a file whose text is put in front of every brief,
# followed by one blank line, so all prompts start the same (prompt-cache
# friendly). When unset or empty the brief is sent unchanged. When set to a
# file that is missing or unreadable the piece is refused. The 12000-character (SF_BRIEF_MAX)
# limit applies to the brief alone; the preamble does not count.
# SF_CHECK_PREFIX sets the command put in front of the check (for example one
# that runs it as another account). Its words are split on spaces. When unset
# or empty the check runs directly, as the caller.
# --session ID resumes an earlier worker session. SF_SESSIONS_DIR (default
# ${CODEX_HOME:-$HOME/.codex}/sessions) must hold a non-empty transcript
# (*ID*.jsonl) for it. When the transcript is missing or empty (the earlier
# attempt ran on another machine) a note goes to stderr and a fresh session is
# started instead; the piece is not refused.
# SF_DEFAULT_MODEL is the model used when --model is not given; when it is unset or empty and there is no --model the script refuses with exit 2.
set -euo pipefail
# Optional machine settings file (NAME=value lines); the environment wins.
if [ -z "${SF_STATE_DIR:-}" ] && [ -r "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}" ]; then . "${AIAGENTS_ENV_FILE:-/etc/aiagents/env}"; fi

refuse() { printf 'sf-piece: REFUSED - %s\n' "$*" >&2; exit 2; }
account_allowed() { # name word...
  local name=$1 word
  shift
  for word in "$@"; do [[ $word == "$name" ]] && return 0; done
  return 1
}
# Only an explicit 1 enables Codex workspace network access.
case ${SF_NET:-0} in
  0) network_access=false ;;
  1) network_access=true ;;
  *) refuse "SF_NET must be 0 or 1" ;;
esac
to= dir= files_csv= check= brief_file= model=${SF_DEFAULT_MODEL:-} minutes=20 session=
while (($#)); do
  case "$1" in
    --to|--dir|--files|--check|--brief-file|--model|--minutes|--session)
      (($# >= 2)) || refuse "missing value for $1"
      key=$1; value=$2; shift 2
      case "$key" in
        --to) to=$value;; --dir) dir=$value;; --files) files_csv=$value;;
        --check) check=$value;; --brief-file) brief_file=$value;;
        --model) model=$value;; --minutes) minutes=$value;; --session) session=$value;;
      esac ;;
    *) refuse "unknown argument: $1";;
  esac
done
accounts=${SF_ACCOUNTS-cj cf}
read -r -a account_list <<< "$accounts" || true
IFS=, read -r -a requested_accounts <<< "$to"
((${#requested_accounts[@]})) || refuse "--to is not a valid account name"
for requested in "${requested_accounts[@]}"; do
  [[ $requested =~ ^[a-z0-9][a-z0-9_-]*$ ]] || refuse "--to is not a valid account name"
  account_allowed "$requested" ${account_list[@]+"${account_list[@]}"} || refuse "--to must be one of: $accounts"
done
read -r -a public_accounts <<< "${SF_PUBLIC_ACCOUNTS-jimmy}" || true
active_accounts=()
for requested in "${requested_accounts[@]}"; do
  if [[ ${SF_CONFIDENTIAL:-0} == 1 ]] && account_allowed "$requested" ${public_accounts[@]+"${public_accounts[@]}"}; then
    printf 'sf-piece: %s skipped (confidential)\n' "$requested" >&2
    continue
  fi
  active_accounts+=("$requested")
done
((${#active_accounts[@]})) || refuse "no eligible account remains"
[[ -n $dir && -d $dir ]] || refuse "DIR missing"
[[ -n $check ]] || refuse "--check is required"
[[ -n $brief_file && -f $brief_file ]] || refuse "brief file missing"
[[ $minutes =~ ^[1-9][0-9]*$ ]] || refuse "--minutes must be a positive integer"
[[ -n $model ]] || refuse "no model: pass --model or set SF_DEFAULT_MODEL"
read -r -a model_aliases <<< "${SF_MODEL_ALIASES-}" || true
for pair in ${model_aliases[@]+"${model_aliases[@]}"}; do
  [[ $pair == *=* && -n ${pair%%=*} && -n ${pair#*=} ]] || continue
  if [[ $model == "${pair%%=*}" ]]; then model=${pair#*=}; break; fi
done
if [[ -n $session ]]; then
  [[ $session =~ ^[A-Za-z0-9._-]+$ ]] || refuse "--session is not a valid session id"
  transcript=
  while IFS= read -r -d '' f; do
    if [[ -s $f ]]; then transcript=$f; break; fi
  done < <(find "${SF_SESSIONS_DIR:-${CODEX_HOME:-$HOME/.codex}/sessions}" -type f -name "*${session}*.jsonl" -print0 2>/dev/null || true)
  if [[ -z $transcript ]]; then
    printf "sf-piece: session '%s' has no transcript on this machine; starting a fresh session.
" "$session" >&2
    session=
  fi
fi
resume_args=()
[[ -n $session ]] && resume_args=(resume "$session")
IFS=, read -r -a files <<< "$files_csv"
((${#files[@]} <= 12)) || refuse "at most 12 files are allowed"
[[ -n $files_csv ]] || refuse "--files is required"
brief=$(cat -- "$brief_file")
(( ${#brief} <= ${SF_BRIEF_MAX:-12000} )) || refuse "brief exceeds ${SF_BRIEF_MAX:-12000} characters"
if [[ -n ${SF_PREAMBLE_FILE:-} ]]; then
  [[ -f $SF_PREAMBLE_FILE && -r $SF_PREAMBLE_FILE ]] || refuse "SF_PREAMBLE_FILE not readable"
  preamble=$(cat -- "$SF_PREAMBLE_FILE") || refuse "SF_PREAMBLE_FILE not readable"
  brief=$preamble$'\n\n'$brief
fi

dir=$(cd -- "$dir" && pwd)
lock_dir=${SF_PIECE_LOCK_DIR:-${SF_STATE_DIR:-/var/lib/aiagents}/locks}
mkdir -p "$lock_dir"
dir_hash=$(printf '%s' "$dir" | sha1sum | cut -d' ' -f1)
lock_path=$lock_dir/${dir_hash}.lock
exec {lock_fd}>"$lock_path"
flock -n "$lock_fd" || refuse "another piece is running for DIR"

started=$SECONDS
result=fail
outside=()
syntax_error=
tried=()
to=${active_accounts[0]}
for file in "${files[@]}"; do
  [[ -e "$dir/$file" ]] || continue
  case "$file" in
    *.py) msg=$(python3 -c 'import ast,sys; p=sys.argv[1]; s=open(p, encoding="utf-8").read(); ast.parse(s, filename=p); compile(s,p,"exec")' "$dir/$file" 2>&1) || { syntax_error="$file: $msg"; break; } ;;
    *.json) msg=$(python3 -m json.tool "$dir/$file" >/dev/null 2>&1) || { syntax_error="$file: invalid JSON"; break; } ;;
    *.sh) msg=$(bash -n "$dir/$file" 2>&1) || { syntax_error="$file: $msg"; break; } ;;
  esac
done
if [[ -n $syntax_error ]]; then
  printf 'sf-piece: syntax: %s\n' "$syntax_error" >&2
else
  agent=${SF_AGENT_RUN:-sf-agent-run}
  if [[ -z ${SF_AGENT_PREFIX+x} ]]; then
    prefix=(sudo)
  else
    read -r -a prefix <<< "$SF_AGENT_PREFIX" || true
  fi
  quota_pattern=${SF_QUOTA_PATTERN:-'usage limit|rate limit|quota|out of credits|too many requests'}
  for account_index in "${!active_accounts[@]}"; do
    to=${active_accounts[$account_index]}
    tried+=("$to")
    launcher=${SF_LAUNCHER_DIR:+$SF_LAUNCHER_DIR/$to}
    set +e
    if [[ -n $launcher && -f $launcher && -x $launcher ]]; then
      brief_abs=$(cd -- "$(dirname -- "$brief_file")" && pwd)/$(basename -- "$brief_file")
      timeout "${minutes}m" ${prefix[@]+"${prefix[@]}"} "$launcher" "$dir" "$model" "$brief_abs" >"$dir/.piece-run.log" 2>&1
    else
      timeout "${minutes}m" ${prefix[@]+"${prefix[@]}"} "$agent" "$to" "$dir" exec ${resume_args[@]+"${resume_args[@]}"} --skip-git-repo-check -s workspace-write -m "$model" -c "sandbox_workspace_write.network_access=$network_access" "$brief" >"$dir/.piece-run.log" 2>&1
    fi
    agent_rc=$?
    set -e
    quota_out=false
    if ((agent_rc != 0)) && { ((agent_rc == 75)) || grep -Eiq -- "$quota_pattern" "$dir/.piece-run.log"; }; then
      quota_out=true
    fi
    if $quota_out; then
      if ((account_index + 1 < ${#active_accounts[@]})); then
        printf 'sf-piece: %s is out, trying %s\n' "$to" "${active_accounts[$((account_index + 1))]}" >&2
        continue
      fi
      result=quota-out
    elif ((agent_rc == 124)); then
      result=timeout
    elif ((agent_rc == 0)); then
      mapfile -t status_lines < <(git -C "$dir" status --porcelain 2>/dev/null || true)
      for line in "${status_lines[@]}"; do
        [[ -z $line ]] && continue
        path=${line:3}
        [[ $path == .piece-run.log ]] && continue
        permitted=false
        for file in "${files[@]}"; do [[ $path == "$file" ]] && permitted=true; done
        $permitted || outside+=("$path")
      done
      if ((${#outside[@]})); then
        printf 'sf-piece: warning: edits outside --files: %s\n' "${outside[*]}" >&2
      fi
      read -r -a check_prefix <<< "${SF_CHECK_PREFIX-}" || true
      (cd "$dir" && ${check_prefix[@]+"${check_prefix[@]}"} bash -c "$check") && result=pass || result=fail
    fi
    break
  done
fi
secs=$((SECONDS-started))
ledger=${SF_PIECE_LEDGER:-${SF_STATE_DIR:-/var/lib/aiagents}/pieces.jsonl}
mkdir -p "$(dirname -- "$ledger")"
tried_csv=${tried[*]}
python3 - "$ledger" "$to" "$model" "$dir" "$files_csv" "$result" "$secs" "$tried_csv" "${outside[@]}" <<'PY'
import datetime,json,sys
ledger,to,model,directory,files,result,secs,tried=sys.argv[1:9]
outside=sys.argv[9:]
row={"at":datetime.datetime.now(datetime.timezone.utc).isoformat(),"to":to,"model":model,"dir":directory,"files":files.split(","),"result":result,"secs":int(secs),"outside":outside,"tried":tried}
with open(ledger,"a",encoding="utf-8") as f: f.write(json.dumps(row,ensure_ascii=False)+"\n")
PY
printf 'sf-piece: to=%s model=%s secs=%s result=%s\n' "$to" "$model" "$secs" "$result"
case "$result" in pass) exit 0;; timeout) exit 3;; quota-out) exit 75;; *) exit 1;; esac
