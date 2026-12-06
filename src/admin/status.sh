#!/usr/bin/env bash
# src/admin/status.sh: standalone unified system status dashboard for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   status.sh [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_STATUS_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_STATUS_LOADED=1

  _STATUS_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_STATUS_DIR/common.sh"
  # shellcheck source=src/admin/health.sh
  source "$_STATUS_DIR/health.sh"
  # shellcheck source=src/admin/proc.sh
  source "$_STATUS_DIR/proc.sh"
  # shellcheck source=src/admin/users.sh
  source "$_STATUS_DIR/users.sh"
  # shellcheck source=src/admin/backup.sh
  source "$_STATUS_DIR/backup.sh"

  status_usage() {
    cat <<'EOF'
Usage: status.sh

One screen with system health, top processes, users and backups,
then one overall verdict. For details use: health.sh, disk.sh, proc.sh, users.sh, backup.sh.

Exit code: 0 all fine, 4 warning, 5 critical, 2 usage error.
EOF
  }

  admin_cmd_status() {
    case "${1:-}" in
      -h|--help) status_usage; return 0 ;;
      "")        ;;
      *)         admin_error "unknown argument: $1"; status_usage >&2; return "$ADMIN_USAGE" ;;
    esac

    local status="$ADMIN_OK" rc list zombies people logged admins f m newest=0 count=0 now schedules
    now="$(date +%s)"

    viz_title "System status"
    viz_kv "OS" "$(health_os), $(uname -m)"
    viz_kv "Uptime" "$(health_format_uptime "$(health_uptime_seconds)")"

    # 1. Health summary
    health_collect
    viz_section "Health"
    health_table

    # 2. Top 5 processes by CPU
    list="$(proc_list)"
    zombies="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^Z/' | grep -c . || true)"
    viz_section "Top 5 processes by CPU"
    printf '%s\n' "$list" | sort -t $'\t' -k3,3 -rn | head -n 5 | proc_table

    # 3. Users summary
    people="$(users_people | grep -c . || true)"
    logged="$(who 2>/dev/null | awk '{ print $1 }' | sort -u | grep -c . || true)"
    admins="$(users_admins | tr '\n' ' ')"
    viz_section "Users"
    viz_kv "People accounts" "$people (including root)"
    viz_kv "Logged in now" "$logged"
    viz_kv "Administrators" "${admins:-none}"

    # 4. Backups summary
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      count=$(( count + 1 ))
      m="$(admin_mtime "$f")"
      (( m > newest )) && newest=$m
    done < <(backup_files)
    schedules="$(backup_crontab_read | grep -cF "$BACKUP_CRON_MARK" || true)"
    viz_section "Backups"
    viz_kv "Backups" "$count in $OSBUDDY_BACKUP_DIR"
    if (( count > 0 )); then
      viz_kv "Newest" "$(admin_human_age $(( now - newest ))) ago"
    fi
    viz_kv "Schedules" "$schedules"

    # 5. Unified verdict
    viz_section "Verdict"
    rc=0
    health_issues || rc=$?
    status="$(admin_worse "$status" "$rc")"
    if (( zombies > 0 )); then
      viz_badge warn "$zombies zombie process(es)"
      status="$(admin_worse "$status" "$ADMIN_WARN")"
    fi
    if (( count == 0 )); then
      viz_badge warn "no backups yet: backup.sh create ~/Documents"
      status="$(admin_worse "$status" "$ADMIN_WARN")"
    elif (( now - newest > 7 * 86400 )); then
      viz_badge warn "newest backup is $(admin_human_age $(( now - newest ))) old"
      status="$(admin_worse "$status" "$ADMIN_WARN")"
    fi

    case "$status" in
      "$ADMIN_OK")   viz_badge ok   "Everything looks good" ;;
      "$ADMIN_WARN") viz_badge warn "Some things need attention soon" ;;
      *)             viz_badge crit "Something needs attention now" ;;
    esac
    return "$status"
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_status ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
