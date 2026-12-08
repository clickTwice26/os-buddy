#!/usr/bin/env bash
# src/admin/proc.sh: standalone process management script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   proc.sh [top [cpu|mem] [N] | tree [PID] | info PID | find WORD | kill PID [--force]] [--user USER] [--json] [--yes] [--dry-run] [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_PROC_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_PROC_LOADED=1

  _PROC_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_PROC_DIR/common.sh"

  proc_usage() {
    cat <<'EOF'
Usage: proc.sh [ACTION ...] [--user USER] [--json] [--yes] [--dry-run]

  (nothing)            summary, then the top 10 processes by CPU and by memory
  top [cpu|mem] [N]    top N processes by cpu or mem (default: cpu 10)
  tree [PID]           process hierarchy tree (all processes or rooted at PID)
  info PID             detailed view of PID, its command line, and child PIDs
  find WORD            processes whose command line contains WORD (case-insensitive)
  kill PID [--force]   ask, then stop the process (SIGTERM; --force uses SIGKILL)

  -u, --user USER      filter overview/top by username or numeric UID
  -j, --json           emit machine-readable JSON output

Exit code: 0 fine, 4 warning (zombies or process still running), 1 error, 2 usage error.
EOF
  }

  # One line per process, tab-separated:
  #   pid, uid, cpu %, mem %, rss KB, running time, state, program name
  proc_list() {
    LC_NUMERIC=C ps -A -o pid=,uid=,pcpu=,pmem=,rss=,etime=,stat=,comm= 2>/dev/null | awk -v OFS='\t' '
      {
        name = $8
        for (i = 9; i <= NF; i++) name = name " " $i
        sub(/.*\//, "", name)
        print $1, $2, $3, $4, $5, $6, $7, name
      }'
  }

  proc_user() {
    id -nu "$1" 2>/dev/null || printf '%s' "$1"
  }

  proc_resolve_uid() {
    local spec="${1:-}"
    if admin_is_uint "$spec"; then
      printf '%s\n' "$spec"
      return 0
    fi
    id -u "$spec" 2>/dev/null || return 1
  }

  proc_rows_to_json() {
    local pid uid cpu mem rss etime stat name uname
    local -a items=()
    while IFS=$'\t' read -r pid uid cpu mem rss etime stat name; do
      [[ -n "$pid" ]] || continue
      uname="$(proc_user "$uid")"
      items+=("$(admin_json_object \
        "$(admin_json_kv pid "$pid" num)" \
        "$(admin_json_kv uid "$uid" num)" \
        "$(admin_json_kv user "$uname")" \
        "$(admin_json_kv cpu_pct "$cpu" num)" \
        "$(admin_json_kv mem_pct "$mem" num)" \
        "$(admin_json_kv rss_kb "$rss" num)" \
        "$(admin_json_kv elapsed "$etime")" \
        "$(admin_json_kv state "$stat")" \
        "$(admin_json_kv command "$name")")")
    done
    admin_json_array ${items[@]+"${items[@]}"}
  }

  proc_table() {
    local pid uid cpu mem rss etime stat name cpu_int mem_int
    {
      printf 'PID\tUser\tCPU\tMemory\tRSS\tRunning\tProgram\n'
      while IFS=$'\t' read -r pid uid cpu mem rss etime stat name; do
        [[ -n "$pid" ]] || continue
        cpu_int="${cpu%%[.,]*}"
        mem_int="${mem%%[.,]*}"
        admin_is_uint "$cpu_int" || cpu_int=0
        admin_is_uint "$mem_int" || mem_int=0
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$pid" \
          "$(admin_cut "$(proc_user "$uid")" 12)" \
          "$(viz_bar "$cpu_int" 10)" \
          "$(viz_bar "$mem_int" 10)" \
          "$(admin_human_kb "${rss:-0}")" \
          "$etime" \
          "$(admin_cut "$name" 28)"
      done
    } | viz_table
  }

  proc_overview() {
    local filter_uid="${1:-}" list total running sleeping zombies stopped status="$ADMIN_OK"
    local top_cpu_rows top_mem_rows
    list="$(proc_list)"
    if [[ -n "$filter_uid" ]]; then
      list="$(printf '%s\n' "$list" | awk -F'\t' -v u="$filter_uid" '$2 == u' || true)"
    fi
    total="$(printf '%s\n' "$list" | grep -c . || true)"
    running="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^R/' | grep -c . || true)"
    sleeping="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^[SI]/' | grep -c . || true)"
    stopped="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^T/' | grep -c . || true)"
    zombies="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^Z/' | grep -c . || true)"

    top_cpu_rows="$(printf '%s\n' "$list" | LC_NUMERIC=C sort -t $'\t' -k3,3 -rn | head -n 10 || true)"
    top_mem_rows="$(printf '%s\n' "$list" | LC_NUMERIC=C sort -t $'\t' -k5,5 -rn | head -n 10 || true)"
    (( zombies > 0 )) && status="$ADMIN_WARN"

    if (( ${ADMIN_JSON:-0} == 1 )); then
      admin_json_object \
        "$(admin_json_kv total "$total" num)" \
        "$(admin_json_kv running "$running" num)" \
        "$(admin_json_kv sleeping "$sleeping" num)" \
        "$(admin_json_kv stopped "$stopped" num)" \
        "$(admin_json_kv zombies "$zombies" num)" \
        "$(admin_json_kv top_cpu "$(printf '%s\n' "$top_cpu_rows" | proc_rows_to_json)" raw)" \
        "$(admin_json_kv top_mem "$(printf '%s\n' "$top_mem_rows" | proc_rows_to_json)" raw)"
      printf '\n'
      return "$status"
    fi

    viz_title "Processes${filter_uid:+ (user $(proc_user "$filter_uid"))}"
    viz_section "Summary"
    viz_kv "Total" "$total"
    viz_kv "Running" "$running"
    viz_kv "Sleeping" "$sleeping"
    viz_kv "Stopped" "$stopped"
    viz_kv "Zombies" "$zombies"

    viz_section "Top 10 by CPU"
    printf '%s\n' "$top_cpu_rows" | proc_table
    printf '  %sCPU can pass 100%% for a program that uses several cores.%s\n' "$VIZ_DIM" "$VIZ_RESET"

    viz_section "Top 10 by memory"
    printf '%s\n' "$top_mem_rows" | proc_table

    viz_section "Alerts"
    if (( zombies > 0 )); then
      viz_badge warn "$zombies zombie process(es): finished, but the parent has not collected them"
    else
      viz_badge ok "No zombie processes"
    fi
    return "$status"
  }

  proc_top() {
    local metric="${1:-cpu}" n="${2:-10}" filter_uid="${3:-}" col list rows
    if admin_is_uint "$metric"; then
      n="$metric"
      metric="cpu"
    fi
    case "$metric" in
      cpu) col=3 ;;
      mem) col=5 ;;
      *)   admin_error "top metric must be 'cpu' or 'mem': $metric"; return "$ADMIN_USAGE" ;;
    esac
    admin_is_uint "$n" && (( n > 0 )) || { admin_error "count must be a positive integer: $n"; return "$ADMIN_USAGE"; }

    list="$(proc_list)"
    if [[ -n "$filter_uid" ]]; then
      list="$(printf '%s\n' "$list" | awk -F'\t' -v u="$filter_uid" '$2 == u' || true)"
    fi
    rows="$(printf '%s\n' "$list" | LC_NUMERIC=C sort -t $'\t' -k"${col},${col}" -rn | head -n "$n" || true)"

    if (( ${ADMIN_JSON:-0} == 1 )); then
      admin_json_object \
        "$(admin_json_kv metric "$metric")" \
        "$(admin_json_kv limit "$n" num)" \
        "$(admin_json_kv processes "$(printf '%s\n' "$rows" | proc_rows_to_json)" raw)"
      printf '\n'
      return 0
    fi

    viz_title "Top $n processes by $metric${filter_uid:+ (user $(proc_user "$filter_uid"))}"
    printf '%s\n' "$rows" | proc_table
    return 0
  }

  proc_tree() {
    local root_pid="${1:-}" snap branch_mid branch_end pipe_bar
    if [[ -n "$root_pid" ]]; then
      admin_is_uint "$root_pid" && (( root_pid > 0 )) || {
        admin_error "PID must be a positive number: $root_pid"
        return "$ADMIN_USAGE"
      }
      ps -p "$root_pid" >/dev/null 2>&1 || {
        admin_error "no process with PID $root_pid"
        return "$ADMIN_ERR"
      }
    fi

    if [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *[Uu][Tt][Ff]* ]]; then
      branch_mid="├─ " branch_end="└─ " pipe_bar="│  "
    else
      branch_mid="|- " branch_end="\\\\- " pipe_bar="|  "
    fi

    viz_title "Process tree${root_pid:+ (PID $root_pid)}"
    snap="$(ps -A -o pid=,ppid=,comm= 2>/dev/null || true)"
    printf '%s\n' "$snap" | awk -v root="$root_pid" \
      -v mid="$branch_mid" -v end="$branch_end" -v bar="$pipe_bar" '
      {
        pid = $1 + 0; ppid = $2 + 0
        cmd = $3
        for (i = 4; i <= NF; i++) cmd = cmd " " $i
        sub(/.*\//, "", cmd)
        order[++total] = pid
        seen[pid] = 1
        parent[pid] = ppid
        name[pid] = cmd
        ccount[ppid]++
        child[ppid, ccount[ppid]] = pid
      }
      function draw(p, prefix, is_last, is_root,   i, n, cp, npfx) {
        if (is_root) {
          printf "  %d %s\n", p, name[p]
          npfx = "  "
        } else {
          printf "%s%s%d %s\n", prefix, (is_last ? end : mid), p, name[p]
          npfx = prefix (is_last ? "   " : bar)
        }
        n = ccount[p] + 0
        for (i = 1; i <= n; i++) {
          cp = child[p, i]
          draw(cp, npfx, (i == n), 0)
        }
      }
      END {
        if (root != "") {
          draw(root + 0, "", 1, 1)
        } else {
          for (i = 1; i <= total; i++) {
            p = order[i]
            if (!(parent[p] in seen)) {
              draw(p, "", 1, 1)
            }
          }
        }
      }'
    return 0
  }

  proc_info() {
    local pid="${1:-}" line uid cpu mem rss etime stat name ppid args children
    local -a child_json=()
    local c
    admin_is_uint "$pid" && (( pid > 0 )) || { admin_error "PID must be a positive number: ${pid:-<missing>}"; return "$ADMIN_USAGE"; }

    line="$(proc_list | awk -F'\t' -v p="$pid" '$1 == p')"
    [[ -n "$line" ]] || { admin_error "no process with PID $pid"; return "$ADMIN_ERR"; }
    IFS=$'\t' read -r _ uid cpu mem rss etime stat name <<< "$line"

    ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    args="$(ps -o args= -p "$pid" 2>/dev/null || true)"
    children="$(ps -A -o pid=,ppid= 2>/dev/null | awk -v p="$pid" '$2 == p { printf "%s ", $1 }' || true)"
    children="${children% }"

    if (( ${ADMIN_JSON:-0} == 1 )); then
      for c in $children; do
        child_json+=("$c")
      done
      admin_json_object \
        "$(admin_json_kv pid "$pid" num)" \
        "$(admin_json_kv ppid "${ppid:-0}" num)" \
        "$(admin_json_kv uid "$uid" num)" \
        "$(admin_json_kv user "$(proc_user "$uid")")" \
        "$(admin_json_kv state "$stat")" \
        "$(admin_json_kv cpu_pct "$cpu" num)" \
        "$(admin_json_kv mem_pct "$mem" num)" \
        "$(admin_json_kv rss_kb "${rss:-0}" num)" \
        "$(admin_json_kv elapsed "$etime")" \
        "$(admin_json_kv name "$name")" \
        "$(admin_json_kv command "$args")" \
        "$(admin_json_kv children "$(admin_json_array ${child_json[@]+"${child_json[@]}"})" raw)"
      printf '\n'
      return 0
    fi

    viz_title "Process $pid ($name)"
    printf '%s\n' "$line" | proc_table
    viz_section "Details"
    viz_kv "PID" "$pid"
    viz_kv "Parent PID" "${ppid:--}"
    viz_kv "User" "$(proc_user "$uid") ($uid)"
    viz_kv "State" "$stat"
    viz_kv "CPU / Mem" "${cpu}% / ${mem}% ($(admin_human_kb "${rss:-0}"))"
    viz_kv "Elapsed" "$etime"
    viz_kv "Children" "${children:-none}"
    viz_kv "Command" "${args:--}"
    [[ "$stat" == Z* ]] && viz_badge warn "zombie process: already exited; parent PID ${ppid:-?} has not reaped it"
    return 0
  }

  proc_find() {
    local word="${1:-}" rows matched
    [[ -n "$word" ]] || { admin_error "proc find needs a word"; return "$ADMIN_USAGE"; }

    rows="$(ps -A -o pid=,ppid=,args= 2>/dev/null)"
    rows="$(printf '%s\n' "$rows" | awk -v w="$word" -v me="$$" '
      BEGIN { w = tolower(w) }
      $1 != me && $2 != me && $3 !~ /(^|\/)ps$/ {
        line = $0
        sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", line)
        if (index(tolower(line), w)) print $1
      }')"

    if [[ -n "$rows" ]]; then
      matched="$(proc_list | awk -F'\t' 'NR == FNR { want[$1] = 1; next } want[$1]' \
        <(printf '%s\n' "$rows") - || true)"
    else
      matched=""
    fi

    if (( ${ADMIN_JSON:-0} == 1 )); then
      admin_json_object \
        "$(admin_json_kv query "$word")" \
        "$(admin_json_kv processes "$(printf '%s\n' "$matched" | proc_rows_to_json)" raw)"
      printf '\n'
      return 0
    fi

    viz_title "Processes matching \"$word\""
    if [[ -z "$matched" ]]; then
      viz_badge info "no process matches \"$word\""
      return 0
    fi
    printf '%s\n' "$matched" | proc_table
  }

  # Stop one process cleanly.
  # Args: $1=pid, $2=force (0|1), $3=approved (0|1, optional; falls back to ADMIN_YES or prompt)
  proc_kill() {
    local pid="${1:-}" force="${2:-0}" approved="${3:-${ADMIN_YES:-0}}"
    local line uid stat name args ppid signal="TERM" i

    admin_is_uint "$pid" || { admin_error "PID must be a number: ${pid:-<missing>}"; return "$ADMIN_USAGE"; }

    if (( pid <= 1 )); then
      admin_error "refusing to stop PID $pid (the system needs it)"
      return "$ADMIN_ERR"
    fi
    if (( pid == $$ || pid == PPID )); then
      admin_error "refusing to stop os-buddy or its own shell"
      return "$ADMIN_ERR"
    fi

    line="$(proc_list | awk -F'\t' -v p="$pid" '$1 == p')"
    [[ -n "$line" ]] || { admin_error "no process with PID $pid"; return "$ADMIN_ERR"; }
    IFS=$'\t' read -r _ uid _ _ _ _ stat name <<< "$line"

    if [[ "$stat" == Z* ]]; then
      ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
      viz_title "Process $pid is a zombie"
      printf '%s\n' "$line" | proc_table
      viz_badge warn "PID $pid is already dead (zombie); kill cannot remove it—parent PID ${ppid:-?} must reap or be restarted"
      return "$ADMIN_WARN"
    fi

    args="$(ps -o args= -p "$pid" 2>/dev/null || true)"

    viz_title "Stop process $pid"
    printf '%s\n' "$line" | proc_table
    viz_kv "Command" "$(admin_cut "$args" 70)"
    (( uid == 0 && EUID != 0 )) && viz_badge warn "it belongs to root: you will get 'permission denied' without sudo"

    [[ "$force" == 1 ]] && signal="KILL"
    admin_exec "Send SIG$signal to $name ($pid)" --approved "$approved" kill -s "$signal" "$pid" || return "$ADMIN_ERR"
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && return 0

    for (( i = 0; i < 10; i++ )); do
      kill -0 "$pid" 2>/dev/null || { viz_badge ok "process $pid has stopped"; return 0; }
      sleep 0.5
    done
    if [[ "$force" == 1 ]]; then
      viz_badge crit "process $pid is still running even after SIGKILL (likely uninterruptible I/O)"
      return "$ADMIN_ERR"
    fi
    viz_badge warn "process $pid is still running; try: proc.sh kill $pid --force"
    return "$ADMIN_WARN"
  }

  admin_cmd_proc() {
    local force=0 approved="${ADMIN_YES:-0}" user_spec="" filter_uid=""
    local -a pos=() args=("$@")
    local i=0 arg
    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          proc_usage
          return 0
          ;;
        --force)
          force=1
          ;;
        -u|--user)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--user requires a username or UID"; return "$ADMIN_USAGE"; }
          user_spec="${args[i]}"
          ;;
        --user=*)
          user_spec="${arg#--user=}"
          ;;
        -*)
          admin_error "unknown option: $arg"
          proc_usage >&2
          return "$ADMIN_USAGE"
          ;;
        *)
          pos+=("$arg")
          ;;
      esac
      i=$(( i + 1 ))
    done

    if [[ -n "$user_spec" ]]; then
      filter_uid="$(proc_resolve_uid "$user_spec")" || {
        admin_error "unknown user: $user_spec"
        return "$ADMIN_ERR"
      }
    fi

    case "${pos[0]:-}" in
      "")        proc_overview "$filter_uid" ;;
      top)       (( ${#pos[@]} <= 3 )) || { admin_error "unexpected argument: ${pos[3]}"; return "$ADMIN_USAGE"; }
                 proc_top "${pos[1]:-cpu}" "${pos[2]:-10}" "$filter_uid" ;;
      tree)      (( ${#pos[@]} <= 2 )) || { admin_error "unexpected argument: ${pos[2]}"; return "$ADMIN_USAGE"; }
                 proc_tree "${pos[1]:-}" ;;
      info)      (( ${#pos[@]} <= 2 )) || { admin_error "unexpected argument: ${pos[2]}"; return "$ADMIN_USAGE"; }
                 proc_info "${pos[1]:-}" ;;
      find)      proc_find "${pos[1]:-}" ;;
      kill)      if (( ${#pos[@]} > 2 )); then
                   admin_error "unexpected argument: ${pos[2]}"
                   return "$ADMIN_USAGE"
                 fi
                 proc_kill "${pos[1]:-}" "$force" "$approved" ;;
      *)         admin_error "unknown proc action: ${pos[0]}"; proc_usage >&2; return "$ADMIN_USAGE" ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_proc ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
