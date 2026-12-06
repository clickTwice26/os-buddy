#!/usr/bin/env bash
# src/admin/proc.sh: standalone process management script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   proc.sh [find WORD | kill PID [--force]] [--yes] [--dry-run] [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_PROC_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_PROC_LOADED=1

  _PROC_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_PROC_DIR/common.sh"

  proc_usage() {
    cat <<'EOF'
Usage: proc.sh [find WORD | kill PID [--force]] [--yes] [--dry-run]

  (nothing)        summary, then the top 10 processes by CPU and by memory
  find WORD        processes whose command line contains WORD (case-insensitive)
  kill PID         ask, then stop the process politely (SIGTERM);
                   with --force, ask, then stop it immediately (SIGKILL)

Exit code: 0 fine, 4 warning (zombies or process still running), 1 error, 2 usage error.
EOF
  }

  # One line per process, tab-separated:
  #   pid, uid, cpu %, mem %, rss KB, running time, state, program name
  proc_list() {
    ps -A -o pid=,uid=,pcpu=,pmem=,rss=,etime=,stat=,comm= 2>/dev/null | awk -v OFS='\t' '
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

  proc_table() {
    local pid uid cpu mem rss etime stat name cpu_int mem_int
    {
      printf 'PID\tUser\tCPU\tMemory\tRSS\tRunning\tProgram\n'
      while IFS=$'\t' read -r pid uid cpu mem rss etime stat name; do
        [[ -n "$pid" ]] || continue
        cpu_int="${cpu%.*}"
        mem_int="${mem%.*}"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$pid" \
          "$(admin_cut "$(proc_user "$uid")" 12)" \
          "$(viz_bar "${cpu_int:-0}" 10)" \
          "$(viz_bar "${mem_int:-0}" 10)" \
          "$(admin_human_kb "${rss:-0}")" \
          "$etime" \
          "$(admin_cut "$name" 28)"
      done
    } | viz_table
  }

  proc_overview() {
    local list total running sleeping zombies stopped status="$ADMIN_OK"
    list="$(proc_list)"
    total="$(printf '%s\n' "$list" | grep -c . || true)"
    running="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^R/' | grep -c . || true)"
    sleeping="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^[SI]/' | grep -c . || true)"
    stopped="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^T/' | grep -c . || true)"
    zombies="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^Z/' | grep -c . || true)"

    viz_title "Processes"
    viz_section "Summary"
    viz_kv "Total" "$total"
    viz_kv "Running" "$running"
    viz_kv "Sleeping" "$sleeping"
    viz_kv "Stopped" "$stopped"
    viz_kv "Zombies" "$zombies"

    viz_section "Top 10 by CPU"
    printf '%s\n' "$list" | sort -t $'\t' -k3,3 -rn | head -n 10 | proc_table
    printf '  %sCPU can pass 100%% for a program that uses several cores.%s\n' "$VIZ_DIM" "$VIZ_RESET"

    viz_section "Top 10 by memory"
    printf '%s\n' "$list" | sort -t $'\t' -k5,5 -rn | head -n 10 | proc_table

    viz_section "Alerts"
    if (( zombies > 0 )); then
      viz_badge warn "$zombies zombie process(es): finished, but the parent has not collected them"
      status="$ADMIN_WARN"
    else
      viz_badge ok "No zombie processes"
    fi
    return "$status"
  }

  proc_find() {
    local word="${1:-}" rows
    [[ -n "$word" ]] || { admin_error "proc find needs a word"; return "$ADMIN_USAGE"; }
    viz_title "Processes matching \"$word\""

    rows="$(ps -A -o pid=,ppid=,args= 2>/dev/null)"
    rows="$(printf '%s\n' "$rows" | awk -v w="$word" -v me="$$" '
      BEGIN { w = tolower(w) }
      $1 != me && $2 != me && $3 !~ /(^|\/)ps$/ {
        line = $0
        sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", line)
        if (index(tolower(line), w)) print $1
      }')"
    if [[ -z "$rows" ]]; then
      viz_badge info "no process matches \"$word\""
      return 0
    fi
    proc_list | awk -F'\t' 'NR == FNR { want[$1] = 1; next } want[$1]' \
      <(printf '%s\n' "$rows") - | proc_table
  }

  # Stop one process cleanly.
  # Args: $1=pid, $2=force (0|1), $3=approved (0|1, optional; falls back to ADMIN_YES or prompt)
  proc_kill() {
    local pid="${1:-}" force="${2:-0}" approved="${3:-${ADMIN_YES:-0}}"
    local line uid name args signal="TERM" i

    [[ "$pid" =~ ^[0-9]+$ ]] || { admin_error "PID must be a number: ${pid:-<missing>}"; return "$ADMIN_USAGE"; }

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
    IFS=$'\t' read -r _ uid _ _ _ _ _ name <<< "$line"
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
    viz_badge warn "process $pid is still running; try: proc.sh kill $pid --force"
    return "$ADMIN_WARN"
  }

  admin_cmd_proc() {
    local force=0 approved="${ADMIN_YES:-0}"
    local -a pos=()
    local arg
    for arg in "$@"; do
      case "$arg" in
        --force) force=1 ;;
        *)       pos+=("$arg") ;;
      esac
    done

    case "${pos[0]:-}" in
      "")        proc_overview ;;
      find)      proc_find "${pos[1]:-}" ;;
      kill)      if (( ${#pos[@]} > 2 )); then
                   admin_error "unexpected argument: ${pos[2]}"
                   return "$ADMIN_USAGE"
                 fi
                 proc_kill "${pos[1]:-}" "$force" "$approved" ;;
      -h|--help) proc_usage ;;
      *)         admin_error "unknown proc action: ${pos[0]}"; proc_usage >&2; return "$ADMIN_USAGE" ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_proc ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
