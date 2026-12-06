#!/usr/bin/env bash
# src/admin/disk.sh: standalone disk monitoring script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   disk.sh [PATH] [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_DISK_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_DISK_LOADED=1

  _DISK_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_DISK_DIR/common.sh"

  disk_usage() {
    cat <<'EOF'
Usage: disk.sh [PATH]

Shows how full each real disk is, with a bar and an alert level.
With PATH, also lists the 10 biggest files and folders inside PATH.

Exit code: 0 all fine, 4 a disk is above warning level,
5 a disk is above critical level, 1 error, 2 usage error.
Levels: OSBUDDY_WARN_PCT (default 70) and OSBUDDY_CRIT_PCT (default 90).
EOF
  }

  # One line per real disk, tab-separated: mount, device, size_kb, used_kb, free_kb, use_pct.
  # "df -P -k" uses the portable POSIX layout on both Linux and macOS.
  disk_list() {
    df -P -k 2>/dev/null | awk -v OFS='\t' '
      NR == 1 { next }
      $1 !~ /^\/dev\// { next }
      $1 ~ /^\/dev\/loop/ { next }
      {
        mount = $6
        for (i = 7; i <= NF; i++) mount = mount " " $i
        pct = $5
        sub(/%/, "", pct)
        print mount, $1, $2, $3, $4, pct
      }'
  }

  # List the 10 biggest files and folders directly inside a folder.
  disk_top() {
    local dir="$1" total kb item rows
    viz_section "Biggest items in $dir"

    rows="$(du -sk "$dir"/* "$dir"/.[!.]* 2>/dev/null | sort -rn | head -n 10 || true)"
    if [[ -z "$rows" ]]; then
      viz_badge info "nothing to show (empty folder, or no permission)"
      return 0
    fi
    total="$(du -sk "$dir" 2>/dev/null | awk '{ print $1 }' || true)"
    (( ${total:-0} > 0 )) || total=1

    {
      printf 'Size\tShare\tItem\n'
      while IFS=$'\t' read -r kb item; do
        [[ -n "$kb" ]] || continue
        printf '%s\t%s\t%s\n' "$(admin_human_kb "$kb")" \
          "$(viz_bar $(( kb * 100 / total )) 20)" "${item#"$dir"/}"
      done <<< "$rows"
    } | viz_table
  }

  admin_cmd_disk() {
    local path="" mount dev size used free pct level status="$ADMIN_OK"
    local -a alerts=()

    case "${1:-}" in
      -h|--help) disk_usage; return 0 ;;
      -*)        admin_error "unknown option: $1"; disk_usage >&2; return "$ADMIN_USAGE" ;;
      "")        ;;
      *)         path="$1"
                 [[ -d "$path" ]] || { admin_error "not a folder: $path"; return "$ADMIN_ERR"; } ;;
    esac

    viz_title "Disk usage"
    viz_section "Filesystems"

    {
      printf 'Mount\tDevice\tSize\tUsed\tFree\tUse\tStatus\n'
      while IFS=$'\t' read -r mount dev size used free pct; do
        [[ -n "$mount" ]] || continue
        level="$(viz_level "$pct")"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mount" "$dev" \
          "$(admin_human_kb "$size")" "$(admin_human_kb "$used")" \
          "$(admin_human_kb "$free")" "$(viz_bar "$pct" 20)" \
          "$(viz_level_color "$pct")$(admin_upper "$level")$VIZ_RESET"
      done < <(disk_list)
    } | viz_table

    while IFS=$'\t' read -r mount dev size used free pct; do
      [[ -n "$mount" ]] || continue
      level="$(viz_level "$pct")"
      case "$level" in
        crit) alerts+=("crit|$mount is $pct% full, only $(admin_human_kb "$free") left")
              status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) alerts+=("warn|$mount is $pct% full")
              status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
    done < <(disk_list)

    viz_section "Alerts"
    if (( ${#alerts[@]} == 0 )); then
      viz_badge ok "All disks are below ${OSBUDDY_WARN_PCT}%"
    else
      local a
      for a in "${alerts[@]}"; do
        viz_badge "${a%%|*}" "${a#*|}"
      done
    fi

    [[ -n "$path" ]] && disk_top "$path"
    return "$status"
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_disk ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
