# =====================================================================
# lib/admin/proc.sh
#
# Purpose:
#   "os-buddy proc": process management.
#
#   os-buddy proc              summary + top processes by CPU and memory
#   os-buddy proc find WORD    processes whose command line contains WORD
#   os-buddy proc kill PID     stop a process (asks first; --force for KILL)
#
# "ps -A -o ..." with these column names works the same on Linux and macOS.
# =====================================================================


# ---------------------------------------------------------------------
# proc_usage
#   Prints the help text.
# ---------------------------------------------------------------------
proc_usage() {
  cat <<'EOF'
Usage: os-buddy proc [find WORD | kill PID [--force]] [--yes] [--dry-run]

  (nothing)        summary, then the top 10 processes by CPU and by memory
  find WORD        processes whose command line contains WORD (any case)
  kill PID         ask, then stop the process politely (SIGTERM);
                   with --force, ask, then stop it at once (SIGKILL)

Exit code: 0 fine, 4 zombie processes found, 1 error, 2 usage error.
EOF
}


# ---------------------------------------------------------------------
# proc_list
#   Prints one line per process, tab-separated:
#     1 pid, 2 uid, 3 cpu %, 4 memory %, 5 memory KB, 6 running time,
#     7 state, 8 program name
# ---------------------------------------------------------------------
proc_list() {
  ps -A -o pid=,uid=,pcpu=,pmem=,rss=,etime=,stat=,comm= 2> /dev/null | awk -v OFS='\t' '
    {
      # A program name may contain spaces, so join fields 8 to the end.
      name = $8
      for (i = 9; i <= NF; i++) name = name " " $i

      # macOS gives the full path: keep only the last part.
      sub(/.*\//, "", name)

      print $1, $2, $3, $4, $5, $6, $7, name
    }'
}


# ---------------------------------------------------------------------
# proc_user UID
#   Prints the user name for a user id. (We ask ps for ids, because it
#   cuts long user names to 8 letters.)
# ---------------------------------------------------------------------
proc_user() {
  id -nu "$1" 2> /dev/null || echo "$1"
}


# ---------------------------------------------------------------------
# proc_table
#   Reads proc_list lines on stdin and prints them as a table.
# ---------------------------------------------------------------------
proc_table() {
  local pid uid cpu mem rss elapsed state name

  {
    printf 'PID\tUser\tCPU %%\tMem %%\tMemory\tRunning\tProgram\n'
    while IFS=$'\t' read -r pid uid cpu mem rss elapsed state name; do
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$pid" \
        "$(shorten "$(proc_user "$uid")" 12)" \
        "$cpu" \
        "$mem" \
        "$(human_kb "${rss:-0}")" \
        "$elapsed" \
        "$(shorten "$name" 28)"
    done
  } | report_table
}


# ---------------------------------------------------------------------
# proc_count_states
#   Reads proc_list lines on stdin and counts the processes by state.
#   Prints: "total running sleeping stopped zombies"
#   The state is column 7: R running, S or I sleeping, T stopped,
#   Z zombie (finished, but its parent has not collected it yet).
# ---------------------------------------------------------------------
proc_count_states() {
  awk -F'\t' '
                 { total++ }
    $7 ~ /^R/    { running++ }
    $7 ~ /^[SI]/ { sleeping++ }
    $7 ~ /^T/    { stopped++ }
    $7 ~ /^Z/    { zombies++ }
    END { printf "%d %d %d %d %d\n", total, running, sleeping, stopped, zombies }'
}


# ---------------------------------------------------------------------
# proc_overview
#   The summary and the two top-10 tables.
# ---------------------------------------------------------------------
proc_overview() {
  local list total running sleeping stopped zombies

  list="$(proc_list)"
  read -r total running sleeping stopped zombies < <(echo "$list" | proc_count_states)

  report_title "Processes"

  report_section "Summary"
  report_item "Total" "$total"
  report_item "Running" "$running"
  report_item "Sleeping" "$sleeping"
  report_item "Stopped" "$stopped"
  report_item "Zombies" "$zombies"

  # Sort by column 3 (CPU %) or column 5 (memory KB), biggest first.
  report_section "Top 10 by CPU"
  echo "$list" | sort -t $'\t' -k3,3 -rn | head -n 10 | proc_table
  echo "  Note: CPU can pass 100% for a program that uses several cores."

  report_section "Top 10 by memory"
  echo "$list" | sort -t $'\t' -k5,5 -rn | head -n 10 | proc_table

  report_section "Alerts"
  if (( zombies > 0 )); then
    report_alert warn "$zombies zombie process(es): finished, but the parent has not collected them"
  else
    report_message ok "No zombie processes"
  fi
  return "$REPORT_STATUS"
}


# ---------------------------------------------------------------------
# proc_find WORD
#   Prints the processes whose full command line contains WORD
#   (upper and lower case are treated the same).
# ---------------------------------------------------------------------
proc_find() {
  local word="$1"
  local snapshot matching_pids all_processes pid

  if [[ -z "$word" ]]; then
    ui_error "proc find needs a word"
    return 2
  fi

  report_title "Processes matching \"$word\""

  # Take a snapshot of every process: pid, parent pid, command line.
  # The snapshot also holds os-buddy itself (its command line contains
  # the word too), so skip our own PID, its children, and ps.
  snapshot="$(ps -A -o pid=,ppid=,args= 2> /dev/null)"
  matching_pids="$(echo "$snapshot" | awk -v word="$word" -v me="$$" '
    BEGIN { word = tolower(word) }
    $1 != me && $2 != me && $3 !~ /(^|\/)ps$/ {
      command_line = $0
      sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "", command_line)
      if (index(tolower(command_line), word) > 0) print $1
    }')"

  if [[ -z "$matching_pids" ]]; then
    report_message info "no process matches \"$word\""
    return 0
  fi

  # Print the full proc_list line of each matching process.
  all_processes="$(proc_list)"
  for pid in $matching_pids; do
    echo "$all_processes" | awk -F'\t' -v pid="$pid" '$1 == pid'
  done | proc_table
}


# ---------------------------------------------------------------------
# proc_kill PID FORCE
#   Stops one process, after safety checks and a question.
#   FORCE is 1 for SIGKILL (stop at once), 0 for SIGTERM (ask politely).
# ---------------------------------------------------------------------
proc_kill() {
  local pid="$1"
  local force="$2"
  local signal=TERM
  local line uid name command_line i

  # Safety checks.
  if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
    ui_error "PID must be a number: ${pid:-<missing>}"
    return 2
  fi
  if (( pid <= 1 )); then
    ui_error "refusing to stop PID $pid (the system needs it)"
    return 1
  fi
  if (( pid == $$ || pid == PPID )); then
    ui_error "refusing to stop os-buddy or its own shell"
    return 1
  fi

  line="$(proc_list | awk -F'\t' -v pid="$pid" '$1 == pid')"
  if [[ -z "$line" ]]; then
    ui_error "no process with PID $pid"
    return 1
  fi
  IFS=$'\t' read -r _ uid _ _ _ _ _ name <<< "$line"
  command_line="$(ps -o args= -p "$pid" 2> /dev/null)"

  # Show the process.
  report_title "Stop process $pid"
  echo "$line" | proc_table
  report_item "Command" "$(shorten "$command_line" 70)"
  if (( uid == 0 && EUID != 0 )); then
    report_message warn "it belongs to root: you will get 'permission denied' without sudo"
  fi

  # Ask, then send the signal.
  if [[ "$force" == 1 ]]; then
    signal=KILL
  fi
  admin_exec "Send SIG$signal to $name ($pid)" kill -s "$signal" "$pid" || return 1
  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    return 0                         # nothing was sent, nothing to wait for
  fi

  # Give the process up to 5 seconds (10 x 0.5 s) to finish cleanly.
  for (( i = 0; i < 10; i++ )); do
    if ! kill -0 "$pid" 2> /dev/null; then
      report_message ok "process $pid has stopped"
      return 0
    fi
    sleep 0.5
  done
  report_message warn "process $pid is still running; try: os-buddy proc kill $pid --force"
  return "$STATUS_WARN"
}


# ---------------------------------------------------------------------
# admin_cmd_proc [find WORD | kill PID [--force]]
#   The "os-buddy proc" command.
# ---------------------------------------------------------------------
admin_cmd_proc() {
  local action="${1:-}"

  case "$action" in
    "")
      proc_overview
      ;;
    find)
      proc_find "${2:-}"
      ;;
    kill)
      case "${3:-}" in
        "")      proc_kill "${2:-}" 0 ;;
        --force) proc_kill "${2:-}" 1 ;;
        *)       ui_error "unknown option: $3"; return 2 ;;
      esac
      ;;
    -h|--help)
      proc_usage
      ;;
    *)
      admin_usage_error "unknown proc action: $action" proc_usage
      ;;
  esac
}
