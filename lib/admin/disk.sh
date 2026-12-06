# =====================================================================
# lib/admin/disk.sh
#
# Purpose:
#   "os-buddy disk": the disk monitoring report.
#
#   os-buddy disk          how full every real disk is, with alerts
#   os-buddy disk PATH     the same, plus the biggest items inside PATH
# =====================================================================


# ---------------------------------------------------------------------
# disk_usage
#   Prints the help text.
# ---------------------------------------------------------------------
disk_usage() {
  cat <<'EOF'
Usage: os-buddy disk [PATH]

Shows how full each disk is, with an alert level.
With PATH, also lists the 10 biggest files and folders inside PATH.

Exit code: 0 all fine, 4 a disk is above the warning level,
5 a disk is above the critical level, 1 error.
Levels: OSBUDDY_WARN_PCT (default 70) and OSBUDDY_CRIT_PCT (default 90).
EOF
}


# ---------------------------------------------------------------------
# disk_list
#   Prints one line per real disk, tab-separated:
#     mount point, device, size, used, free (all in KB), use percent
#   "df -P" prints the same (POSIX) columns on Linux and macOS.
# ---------------------------------------------------------------------
disk_list() {
  df -P -k 2> /dev/null | awk -v OFS='\t' '
    NR == 1             { next }      # skip the header line
    $1 !~ /^\/dev\//    { next }      # skip tmpfs, proc and other virtual disks
    $1 ~ /^\/dev\/loop/ { next }      # skip snap images (always 100% full)
    {
      # A mount point may contain spaces, so join fields 6 to the end.
      mount = $6
      for (i = 7; i <= NF; i++) mount = mount " " $i

      percent = $5
      sub(/%/, "", percent)

      print mount, $1, $2, $3, $4, percent
    }'
}


# ---------------------------------------------------------------------
# disk_top FOLDER
#   Prints the 10 biggest files and folders directly inside FOLDER.
# ---------------------------------------------------------------------
disk_top() {
  local folder="$1"
  local rows total_kb size_kb item share

  report_section "Biggest items in $folder"

  # "du -sk" prints the size in KB of each item. The second pattern
  # also includes hidden items. Errors (no permission) are hidden.
  rows="$(du -sk "$folder"/* "$folder"/.[!.]* 2> /dev/null | sort -rn | head -n 10)"
  if [[ -z "$rows" ]]; then
    report_message info "nothing to show (empty folder, or no permission)"
    return 0
  fi

  total_kb="$(du -sk "$folder" 2> /dev/null | awk '{ print $1 }')"
  if (( ${total_kb:-0} <= 0 )); then
    total_kb=1                       # avoid dividing by zero
  fi

  {
    printf 'Size\tShare\tItem\n'
    while IFS=$'\t' read -r size_kb item; do
      share=$(( size_kb * 100 / total_kb ))
      printf '%s\t%s%%\t%s\n' "$(human_kb "$size_kb")" "$share" "${item#"$folder"/}"
    done <<< "$rows"
  } | report_table
}


# ---------------------------------------------------------------------
# admin_cmd_disk [PATH]
#   The "os-buddy disk" command.
# ---------------------------------------------------------------------
admin_cmd_disk() {
  local folder=""
  local mount device size used free percent level
  local found_problem=0

  case "${1:-}" in
    -h|--help)
      disk_usage
      return 0
      ;;
    -*)
      admin_usage_error "unknown option: $1" disk_usage
      return
      ;;
    "")
      ;;
    *)
      folder="$1"
      if [[ ! -d "$folder" ]]; then
        ui_error "not a folder: $folder"
        return 1
      fi
      ;;
  esac

  report_title "Disk usage"

  report_section "Filesystems"
  {
    printf 'Mount\tDevice\tSize\tUsed\tFree\tUse\tStatus\n'
    while IFS=$'\t' read -r mount device size used free percent; do
      printf '%s\t%s\t%s\t%s\t%s\t%s%%\t%s\n' "$mount" "$device" \
        "$(human_kb "$size")" "$(human_kb "$used")" "$(human_kb "$free")" \
        "$percent" "$(report_level_word "$percent")"
    done < <(disk_list)
  } | report_table

  report_section "Alerts"
  while IFS=$'\t' read -r mount device size used free percent; do
    level="$(report_level "$percent")"
    if [[ "$level" == crit ]]; then
      report_alert crit "$mount is $percent% full, only $(human_kb "$free") left"
      found_problem=1
    elif [[ "$level" == warn ]]; then
      report_alert warn "$mount is $percent% full"
      found_problem=1
    fi
  done < <(disk_list)

  if (( found_problem == 0 )); then
    report_message ok "All disks are below ${OSBUDDY_WARN_PCT}%"
  fi

  if [[ -n "$folder" ]]; then
    disk_top "$folder"
  fi
  return "$REPORT_STATUS"
}
