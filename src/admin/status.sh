#!/usr/bin/env bash
# src/admin/status.sh: standalone unified system status dashboard for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   status.sh [--brief] [--watch [SEC]] [--count N] [--json] [-h|--help]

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

  : "${OSBUDDY_BACKUP_MAX_AGE_DAYS:=7}"
  admin_is_uint "$OSBUDDY_BACKUP_MAX_AGE_DAYS" || OSBUDDY_BACKUP_MAX_AGE_DAYS=7

  status_usage() {
    cat <<'EOF'
Usage: status.sh [--brief] [--watch [SEC]] [--count N] [--json]

One screen with system health, top processes, users and backups,
then one overall verdict. For details use: health.sh, disk.sh, proc.sh, users.sh, backup.sh.

  -b, --brief        print a single-line status summary instead of the full dashboard
  -w, --watch [SEC]  refresh continuously every SEC seconds (default 5)
  -c, --count N      stop after N watch iterations (default: unlimited)
  -j, --json         emit machine-readable JSON output

Exit code: 0 all fine, 4 warning, 5 critical, 2 usage error.
EOF
  }

  status_render_once() {
    local brief="$1"
    local status="$ADMIN_OK" rc=0 list total_procs zombies top_mem top_mem_name top_mem_rss
    local people logged admins f m newest=0 count=0 now schedules max_age_sec
    local mount dev size used free pct ipct level disk_warns=0 disk_crits=0 disk_total=0
    local health_rc=0 badge="ok" h_label="OK" top_cpu_rows

    now="$(date +%s)"
    max_age_sec=$(( OSBUDDY_BACKUP_MAX_AGE_DAYS * 86400 ))

    health_collect
    health_status_only || health_rc=$?
    status="$(admin_worse "$status" "$health_rc")"

    # Check all disk & inode levels so status verdict matches disk.sh.
    while IFS=$'\t' read -r mount dev size used free pct; do
      [[ -n "$mount" ]] || continue
      disk_total=$(( disk_total + 1 ))
      level="$(viz_level "$pct")"
      case "$level" in
        crit) disk_crits=$(( disk_crits + 1 )); status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) disk_warns=$(( disk_warns + 1 )); status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
    done < <(disk_list)

    while IFS=$'\t' read -r mount dev ipct; do
      [[ -n "$mount" && -n "$ipct" ]] || continue
      level="$(viz_level "$ipct")"
      case "$level" in
        crit) disk_crits=$(( disk_crits + 1 )); status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) disk_warns=$(( disk_warns + 1 )); status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
    done < <(disk_inode_list)

    list="$(proc_list)"
    total_procs="$(printf '%s\n' "$list" | grep -c . || true)"
    zombies="$(printf '%s\n' "$list" | awk -F'\t' '$7 ~ /^Z/' | grep -c . || true)"
    (( zombies > 0 )) && status="$(admin_worse "$status" "$ADMIN_WARN")"
    top_cpu_rows="$(printf '%s\n' "$list" | LC_NUMERIC=C sort -t $'\t' -k3,3 -rn | head -n 5 || true)"
    top_mem="$(printf '%s\n' "$list" | LC_NUMERIC=C sort -t $'\t' -k5,5 -rn | head -n 1 || true)"

    people="$(users_people | grep -c . || true)"
    logged="$(who 2>/dev/null | awk '{ print $1 }' | sort -u | grep -c . || true)"
    admins="$(users_admins | tr '\n' ' ')"
    admins="${admins% }"

    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      count=$(( count + 1 ))
      m="$(admin_mtime "$f")"
      (( m > newest )) && newest=$m
    done < <(backup_files)
    schedules="$(backup_crontab_read | grep -cF "$BACKUP_CRON_MARK" || true)"

    if (( count == 0 )) || (( max_age_sec > 0 && now - newest > max_age_sec )); then
      status="$(admin_worse "$status" "$ADMIN_WARN")"
    fi

    if (( ${ADMIN_JSON:-0} == 1 )); then
      local overall="ok" newest_age=0 h_json d_json p_json u_json b_json
      (( status == ADMIN_WARN )) && overall="warn"
      (( status == ADMIN_CRIT )) && overall="crit"
      (( count > 0 )) && newest_age=$(( now - newest ))
      h_json="$(health_to_json "$health_rc" | tr -d '\n')"
      d_json="$(admin_json_object \
        "$(admin_json_kv monitored "$disk_total" num)" \
        "$(admin_json_kv warnings "$disk_warns" num)" \
        "$(admin_json_kv critical "$disk_crits" num)")"
      p_json="$(admin_json_object \
        "$(admin_json_kv total "$total_procs" num)" \
        "$(admin_json_kv zombies "$zombies" num)" \
        "$(admin_json_kv top_cpu "$(printf '%s\n' "$top_cpu_rows" | proc_rows_to_json)" raw)")"
      u_json="$(admin_json_object \
        "$(admin_json_kv people "$people" num)" \
        "$(admin_json_kv logged_in "$logged" num)")"
      b_json="$(admin_json_object \
        "$(admin_json_kv count "$count" num)" \
        "$(admin_json_kv newest_age_seconds "$newest_age" num)" \
        "$(admin_json_kv schedules "$schedules" num)")"
      admin_json_object \
        "$(admin_json_kv status "$overall")" \
        "$(admin_json_kv health "$h_json" raw)" \
        "$(admin_json_kv disks "$d_json" raw)" \
        "$(admin_json_kv processes "$p_json" raw)" \
        "$(admin_json_kv users "$u_json" raw)" \
        "$(admin_json_kv backups "$b_json" raw)"
      printf '\n'
      return "$status"
    fi

    if (( brief == 1 )); then
      case "$health_rc" in
        "$ADMIN_OK")   h_label="OK" ;;
        "$ADMIN_WARN") h_label="WARN" ;;
        *)             h_label="CRIT" ;;
      esac
      case "$status" in
        "$ADMIN_OK")   badge="ok" ;;
        "$ADMIN_WARN") badge="warn" ;;
        *)             badge="crit" ;;
      esac
      viz_badge "$badge" "health=$h_label | disks=${disk_total} (${disk_warns}w/${disk_crits}c) | procs=${total_procs} (${zombies}z) | users=${people} (${logged} online) | backups=${count}"
      return "$status"
    fi

    viz_title "System status"
    viz_kv "OS" "$(health_os), $(uname -m)"
    viz_kv "Uptime" "$(health_format_uptime "$HEALTH_UPTIME_SEC")"

    viz_section "Health"
    health_table

    viz_section "Disks"
    viz_kv "Monitored" "$disk_total filesystem(s) ($disk_warns warning, $disk_crits critical)"

    viz_section "Top 5 processes by CPU"
    printf '%s\n' "$top_cpu_rows" | proc_table
    if [[ -n "$top_mem" ]]; then
      IFS=$'\t' read -r _ _ _ _ top_mem_rss _ _ top_mem_name <<< "$top_mem"
      viz_kv "Top memory" "$(admin_cut "$top_mem_name" 32) ($(admin_human_kb "${top_mem_rss:-0}"))"
    fi

    viz_section "Users"
    viz_kv "People accounts" "$people (including root)"
    viz_kv "Logged in now" "$logged"
    viz_kv "Administrators" "${admins:-none}"

    viz_section "Backups"
    viz_kv "Backups" "$count in $OSBUDDY_BACKUP_DIR"
    if (( count > 0 )); then
      viz_kv "Newest" "$(admin_human_age $(( now - newest ))) ago"
    fi
    viz_kv "Schedules" "$schedules"

    viz_section "Verdict"
    rc=0
    health_issues || rc=$?
    if (( disk_crits > 0 || disk_warns > 0 )); then
      viz_badge "$( (( disk_crits > 0 )) && echo crit || echo warn )" \
        "disk/inode check: $disk_warns warning(s), $disk_crits critical (run disk.sh for details)"
    fi
    if (( zombies > 0 )); then
      viz_badge warn "$zombies zombie process(es)"
    fi
    if (( count == 0 )); then
      viz_badge warn "no backups yet: backup.sh create ~/Documents"
    elif (( max_age_sec > 0 && now - newest > max_age_sec )); then
      viz_badge warn "newest backup is $(admin_human_age $(( now - newest ))) old (limit: ${OSBUDDY_BACKUP_MAX_AGE_DAYS}d)"
    fi

    case "$status" in
      "$ADMIN_OK")   viz_badge ok   "Everything looks good" ;;
      "$ADMIN_WARN") viz_badge warn "Some things need attention soon" ;;
      *)             viz_badge crit "Something needs attention now" ;;
    esac
    return "$status"
  }

  admin_cmd_status() {
    local brief=0 watch=0 interval=5 count=0 i=0 iter=0 status=0 arg next
    local -a args=("$@")
    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          status_usage
          return 0
          ;;
        -b|--brief)
          brief=1
          ;;
        -w|--watch)
          watch=1
          next="${args[i+1]:-}"
          if [[ -n "$next" && "$next" != -* ]]; then
            admin_is_uint "$next" && (( next > 0 )) || {
              admin_error "--watch interval must be a positive integer: $next"
              return "$ADMIN_USAGE"
            }
            interval="$next"
            i=$(( i + 1 ))
          fi
          ;;
        --watch=*)
          watch=1
          next="${arg#--watch=}"
          admin_is_uint "$next" && (( next > 0 )) || {
            admin_error "--watch interval must be a positive integer: $next"
            return "$ADMIN_USAGE"
          }
          interval="$next"
          ;;
        -c|--count)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--count requires a number"; return "$ADMIN_USAGE"; }
          next="${args[i]}"
          admin_is_uint "$next" && (( next > 0 )) || {
            admin_error "--count must be a positive integer: $next"
            return "$ADMIN_USAGE"
          }
          count="$next"
          ;;
        --count=*)
          next="${arg#--count=}"
          admin_is_uint "$next" && (( next > 0 )) || {
            admin_error "--count must be a positive integer: $next"
            return "$ADMIN_USAGE"
          }
          count="$next"
          ;;
        *)
          admin_error "unknown argument: $arg"
          status_usage >&2
          return "$ADMIN_USAGE"
          ;;
      esac
      i=$(( i + 1 ))
    done

    if (( watch == 0 )); then
      status_render_once "$brief"
      return $?
    fi

    trap 'return 0' INT TERM
    while true; do
      (( iter > 0 )) && [[ -t 1 ]] && printf '\033[H\033[J'
      status=0
      status_render_once "$brief" || status=$?
      iter=$(( iter + 1 ))
      if (( count > 0 && iter >= count )); then
        break
      fi
      sleep "$interval"
    done
    trap - INT TERM
    return "$status"
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_status ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
