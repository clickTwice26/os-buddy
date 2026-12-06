# =====================================================================
# lib/admin/status.sh
#
# Purpose:
#   "os-buddy status": one dashboard for everything.
#
#   It reuses parts of the other reports (the health table, the process
#   table, the user and backup lists), so it is loaded after them.
# =====================================================================


# ---------------------------------------------------------------------
# status_usage
#   Prints the help text.
# ---------------------------------------------------------------------
status_usage() {
  cat <<'EOF'
Usage: os-buddy status

One screen with system health, top processes, users and backups,
then one overall verdict. For details use: health, disk, proc, users, backup.

Exit code: 0 all fine, 4 warning, 5 critical.
EOF
}


# ---------------------------------------------------------------------
# admin_cmd_status
#   The "os-buddy status" command.
# ---------------------------------------------------------------------
admin_cmd_status() {
  local now processes zombies admins archive modified
  local backups=0 newest=0

  case "${1:-}" in
    -h|--help) status_usage; return 0 ;;
    "")        ;;
    *)         admin_usage_error "unknown argument: $1" status_usage; return ;;
  esac

  now="$(date +%s)"

  report_title "System status"
  report_item "OS" "$(health_os), $(uname -m)"
  report_item "Uptime" "$(health_format_uptime "$(health_uptime_seconds)")"

  # 1. Health: CPU, load, memory, swap, fullest disk.
  health_collect
  report_section "Health"
  health_table

  # 2. The 5 busiest processes (sorted by CPU, column 3).
  processes="$(proc_list)"
  read -r _ _ _ _ zombies < <(echo "$processes" | proc_count_states)
  report_section "Top 5 processes by CPU"
  echo "$processes" | sort -t $'\t' -k3,3 -rn | head -n 5 | proc_table

  # 3. Users: counts only (details: os-buddy users).
  admins="$(users_admins | tr '\n' ' ')"
  report_section "Users"
  report_item "People accounts" "$(users_people | grep -c .) (including root)"
  report_item "Logged in now" "$(who 2> /dev/null | awk '{ print $1 }' | sort -u | grep -c .)"
  report_item "Administrators" "${admins:-none}"

  # 4. Backups: how many, how old the newest one is, any schedules.
  while IFS= read -r archive; do
    if [[ -z "$archive" ]]; then
      continue
    fi
    backups=$(( backups + 1 ))
    modified="$(backup_mtime "$archive")"
    if (( modified > newest )); then
      newest=$modified
    fi
  done < <(backup_files)

  report_section "Backups"
  report_item "Backups" "$backups in $OSBUDDY_BACKUP_DIR"
  if (( backups > 0 )); then
    report_item "Newest" "$(human_age $(( now - newest ))) ago"
  fi
  report_item "Schedules" "$(backup_crontab_read | grep -cF "$BACKUP_CRON_MARK")"

  # 5. One verdict for everything.
  report_section "Verdict"
  health_issues
  if (( zombies > 0 )); then
    report_alert warn "$zombies zombie process(es)"
  fi
  if (( backups == 0 )); then
    report_alert warn "no backups yet: os-buddy backup create ~/Documents"
  elif (( now - newest > 7 * 86400 )); then
    report_alert warn "newest backup is $(human_age $(( now - newest ))) old"
  fi
  report_verdict "Everything looks good" "Some things need attention soon" "Something needs attention now"
  return "$REPORT_STATUS"
}
