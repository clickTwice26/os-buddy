# =====================================================================
# lib/admin/health.sh
#
# Purpose:
#   "os-buddy health": the system health report (uptime, CPU, load,
#   memory, swap and the fullest disk).
#
# Linux and macOS keep these numbers in different places:
#   Linux:  files under /proc (uptime, loadavg, meminfo, stat)
#   macOS:  the sysctl and vm_stat commands
#
# Structure of this file:
#   1. health_*  functions collect one fact each and hide that difference
#   2. parse_*   functions turn command output (stdin) into plain numbers;
#                the tests feed them sample macOS output, even on Linux
#   3. the report itself
# =====================================================================


# ---------------------------------------------------------------------
# health_usage
#   Prints the help text.
# ---------------------------------------------------------------------
health_usage() {
  cat <<'EOF'
Usage: os-buddy health

Shows uptime, CPU usage, load, memory, swap and the fullest disk,
then one overall verdict.

Exit code: 0 healthy, 4 warning, 5 critical, 1 error.
Levels: OSBUDDY_WARN_PCT (default 70) and OSBUDDY_CRIT_PCT (default 90).
EOF
}


# =====================================================================
# Part 1: collecting facts (one function per fact)
# =====================================================================

# ---------------------------------------------------------------------
# health_os
#   Prints the name of the operating system,
#   e.g. "Ubuntu 26.04.1 LTS" or "macOS 15.1".
# ---------------------------------------------------------------------
health_os() {
  if [[ -r /etc/os-release ]]; then
    awk -F= '$1 == "PRETTY_NAME" { gsub(/"/, "", $2); print $2 }' /etc/os-release
  elif command -v sw_vers > /dev/null 2>&1; then
    printf '%s %s\n' "$(sw_vers -productName)" "$(sw_vers -productVersion)"
  else
    uname -s
  fi
}


# ---------------------------------------------------------------------
# health_cores
#   Prints the number of CPU cores (getconf works on Linux and macOS).
# ---------------------------------------------------------------------
health_cores() {
  local cores
  cores="$(getconf _NPROCESSORS_ONLN 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null)"
  if [[ ! "$cores" =~ ^[0-9]+$ ]]; then
    cores=1
  fi
  echo "$cores"
}


# ---------------------------------------------------------------------
# health_uptime_seconds
#   Prints the number of seconds since the machine started.
# ---------------------------------------------------------------------
health_uptime_seconds() {
  local boot_time

  if [[ -r /proc/uptime ]]; then
    awk '{ printf "%d\n", $1 }' /proc/uptime          # Linux
  else
    boot_time="$(sysctl -n kern.boottime 2> /dev/null | parse_boottime)"   # macOS
    if [[ "$boot_time" =~ ^[0-9]+$ ]]; then
      echo $(( $(date +%s) - boot_time ))
    fi
  fi
}


# ---------------------------------------------------------------------
# health_load
#   Prints the load average for 1, 5 and 15 minutes: "0.64 0.65 0.69".
# ---------------------------------------------------------------------
health_load() {
  if [[ -r /proc/loadavg ]]; then
    awk '{ print $1, $2, $3 }' /proc/loadavg          # Linux
  else
    sysctl -n vm.loadavg 2> /dev/null | tr -d '{}' | awk '{ print $1, $2, $3 }'   # macOS
  fi
}


# ---------------------------------------------------------------------
# health_cpu_pct
#   Prints how busy the CPU is, in percent (0-100).
# ---------------------------------------------------------------------
health_cpu_pct() {
  local first second

  if [[ -r /proc/stat ]]; then
    # Linux: the first line of /proc/stat counts the time the CPU spent
    # in each state since boot. Two readings half a second apart show
    # how busy it was in between.
    first="$(head -n 1 /proc/stat)"
    sleep 0.5
    second="$(head -n 1 /proc/stat)"
    printf '%s\n%s\n' "$first" "$second" | parse_proc_stat
  else
    # macOS has no /proc: add up the CPU percent of every process and
    # divide by the number of cores.
    ps -A -o %cpu= | awk -v cores="$(health_cores)" '
      { sum = sum + $1 }
      END {
        percent = sum / cores
        if (percent > 100) percent = 100
        printf "%d\n", percent
      }'
  fi
}


# ---------------------------------------------------------------------
# health_memory
#   Prints memory facts in KB: "total used swap_total swap_used".
# ---------------------------------------------------------------------
health_memory() {
  local total_kb

  if [[ -r /proc/meminfo ]]; then
    parse_meminfo < /proc/meminfo                     # Linux
  else
    total_kb=$(( $(sysctl -n hw.memsize) / 1024 ))    # macOS
    printf '%s %s %s\n' "$total_kb" \
      "$(vm_stat | parse_vm_stat)" \
      "$(sysctl -n vm.swapusage | parse_swapusage)"
  fi
}


# =====================================================================
# Part 2: parsing (text on stdin, numbers on stdout)
# =====================================================================

# ---------------------------------------------------------------------
# parse_meminfo
#   Linux /proc/meminfo  ->  "total used swap_total swap_used" (KB).
#   "MemAvailable" is the memory the system can free at once (caches),
#   so  used = total - available  is what a person means by "used".
# ---------------------------------------------------------------------
parse_meminfo() {
  awk '
    $1 == "MemTotal:"     { total = $2 }
    $1 == "MemAvailable:" { available = $2 }
    $1 == "MemFree:"      { free = $2 }
    $1 == "Buffers:"      { buffers = $2 }
    $1 == "Cached:"       { cached = $2 }
    $1 == "SwapTotal:"    { swap_total = $2 }
    $1 == "SwapFree:"     { swap_free = $2 }
    END {
      # Very old kernels have no MemAvailable line: estimate it.
      if (available == "") available = free + buffers + cached
      printf "%d %d %d %d\n", total, total - available, swap_total, swap_total - swap_free
    }'
}


# ---------------------------------------------------------------------
# parse_proc_stat
#   Two "cpu ..." lines from /proc/stat  ->  busy percent.
#   Columns after "cpu": user nice system idle iowait irq softirq steal.
#   busy % = (time passed - idle time passed) / time passed * 100
# ---------------------------------------------------------------------
parse_proc_stat() {
  awk '
    {
      idle = $5 + $6                       # idle + iowait
      total = 0
      for (i = 2; i <= 9; i++) total = total + $i
      if (NR == 1) { idle1 = idle; total1 = total }
      else         { idle2 = idle; total2 = total }
    }
    END {
      passed = total2 - total1
      if (passed <= 0) { print 0; exit }
      printf "%d\n", (passed - (idle2 - idle1)) * 100 / passed + 0.5
    }'
}


# ---------------------------------------------------------------------
# parse_boottime
#   macOS "sysctl -n kern.boottime"  ->  boot time in seconds.
#   Input looks like:  { sec = 1731400000, usec = 0 } Tue Nov 12 ...
#   The first number is the answer.
# ---------------------------------------------------------------------
parse_boottime() {
  sed -E 's/^[^0-9]*([0-9]+).*/\1/'
}


# ---------------------------------------------------------------------
# parse_vm_stat
#   macOS vm_stat  ->  used memory in KB.
#   used = (active + wired + compressed pages) * page size
# ---------------------------------------------------------------------
parse_vm_stat() {
  awk '
    /page size of/                   { page_size = $8 }
    /^Pages active:/                 { active = $3 }
    /^Pages wired down:/             { wired = $4 }
    /^Pages occupied by compressor:/ { compressed = $5 }
    END {
      if (page_size == "") page_size = 4096
      # vm_stat ends each number with a dot: "100." -> "100"
      gsub(/\./, "", active); gsub(/\./, "", wired); gsub(/\./, "", compressed)
      printf "%d\n", (active + wired + compressed) * page_size / 1024
    }'
}


# ---------------------------------------------------------------------
# parse_swapusage
#   macOS "sysctl -n vm.swapusage"  ->  "swap_total swap_used" in KB.
#   Input looks like:  total = 2048.00M  used = 512.25M  free = 1535.75M
# ---------------------------------------------------------------------
parse_swapusage() {
  awk '
    function to_kb(value) {
      if (value ~ /G$/) return value * 1024 * 1024
      if (value ~ /M$/) return value * 1024
      if (value ~ /K$/) return value + 0
      return value / 1024                  # plain bytes
    }
    { printf "%d %d\n", to_kb($3), to_kb($6) }'
}


# =====================================================================
# Part 3: the report
# It is split into small parts, so "os-buddy status" can reuse them.
# =====================================================================

# ---------------------------------------------------------------------
# health_format_uptime SECONDS
#   Example: 93784  ->  "1 day, 2 h 3 min"
# ---------------------------------------------------------------------
health_format_uptime() {
  local seconds="${1:-0}"
  local days=$(( seconds / 86400 ))
  local hours=$(( seconds % 86400 / 3600 ))
  local minutes=$(( seconds % 3600 / 60 ))
  local text=""

  if (( days == 1 )); then
    text="1 day, "
  elif (( days > 1 )); then
    text="$days days, "
  fi
  printf '%s%d h %d min\n' "$text" "$hours" "$minutes"
}


# ---------------------------------------------------------------------
# health_pct PART WHOLE
#   Prints PART as a whole-number percent of WHOLE.
#   Example: health_pct 5 20  ->  25
# ---------------------------------------------------------------------
health_pct() {
  local part="$1"
  local whole="$2"

  if (( whole > 0 )); then
    echo $(( part * 100 / whole ))
  else
    echo 0
  fi
}


# ---------------------------------------------------------------------
# health_collect
#   Collects every number for the report. Sets two global variables:
#     HEALTH_CORES  number of CPU cores
#     HEALTH_ROWS   one "name|percent|detail" entry per resource
# ---------------------------------------------------------------------
health_collect() {
  local load load_1 load_5 load_15 load_pct cpu_pct
  local memory mem_total mem_used swap_total swap_used
  local fullest_disk mount disk_size disk_used disk_pct

  HEALTH_CORES="$(health_cores)"

  # Load as a percent of what the cores can run (100% = all cores busy).
  load="$(health_load)"
  read -r load_1 load_5 load_15 <<< "${load:-0 0 0}"
  load_pct="$(awk -v load="$load_1" -v cores="$HEALTH_CORES" \
              'BEGIN { printf "%d", load * 100 / cores + 0.5 }')"

  cpu_pct="$(health_cpu_pct)"

  memory="$(health_memory)"
  read -r mem_total mem_used swap_total swap_used <<< "${memory:-0 0 0 0}"

  # The fullest real disk: sort the disk list by its use % (column 6).
  fullest_disk="$(disk_list | sort -t $'\t' -k6,6n | tail -n 1)"
  IFS=$'\t' read -r mount _ disk_size disk_used _ disk_pct <<< "${fullest_disk:-/	-	0	0	0	0}"

  HEALTH_ROWS=()
  HEALTH_ROWS+=("CPU usage|$cpu_pct|measured over 0.5 s")
  HEALTH_ROWS+=("Load (1 min)|$load_pct|$load_1 / $load_5 / $load_15 on $HEALTH_CORES cores")
  HEALTH_ROWS+=("Memory|$(health_pct "$mem_used" "$mem_total")|$(human_kb "$mem_used") of $(human_kb "$mem_total")")
  if (( swap_total > 0 )); then
    HEALTH_ROWS+=("Swap|$(health_pct "$swap_used" "$swap_total")|$(human_kb "$swap_used") of $(human_kb "$swap_total")")
  fi
  HEALTH_ROWS+=("Disk $mount|${disk_pct:-0}|$(human_kb "$disk_used") of $(human_kb "$disk_size")")
}


# ---------------------------------------------------------------------
# health_table
#   Prints HEALTH_ROWS as a table with a status column.
# ---------------------------------------------------------------------
health_table() {
  local row name percent detail

  {
    printf 'Resource\tUsage\tDetail\tStatus\n'
    for row in "${HEALTH_ROWS[@]}"; do
      IFS='|' read -r name percent detail <<< "$row"
      printf '%s\t%s%%\t%s\t%s\n' "$name" "$percent" "$detail" "$(report_level_word "$percent")"
    done
  } | report_table
}


# ---------------------------------------------------------------------
# health_issues
#   Prints one alert for every resource above the warning level.
# ---------------------------------------------------------------------
health_issues() {
  local row name percent detail level times

  for row in "${HEALTH_ROWS[@]}"; do
    IFS='|' read -r name percent detail <<< "$row"
    level="$(report_level "$percent")"
    if [[ "$level" == ok ]]; then
      continue
    fi

    if (( percent > 100 )); then
      # Only the load can pass 100%. "2.5x" reads better than "250%".
      times="$(awk -v p="$percent" 'BEGIN { printf "%.1f", p / 100 }')"
      report_alert "$level" "$name is ${times}x what the cores can run ($detail)"
    else
      report_alert "$level" "$name is at $percent% ($detail)"
    fi
  done
}


# ---------------------------------------------------------------------
# admin_cmd_health [--help]
#   The "os-buddy health" command.
# ---------------------------------------------------------------------
admin_cmd_health() {
  case "${1:-}" in
    -h|--help) health_usage; return 0 ;;
    "")        ;;
    *)         admin_usage_error "unknown argument: $1" health_usage; return ;;
  esac

  health_collect

  report_title "System health"
  report_section "System"
  report_item "Host" "$(uname -n)"
  report_item "OS" "$(health_os)"
  report_item "Kernel" "$(uname -sr) ($(uname -m))"
  report_item "Uptime" "$(health_format_uptime "$(health_uptime_seconds)")"
  report_item "CPU cores" "$HEALTH_CORES"

  report_section "Resources"
  health_table

  report_section "Verdict"
  health_issues
  report_verdict "System is healthy" "System needs attention soon" "System needs attention now"
  return "$REPORT_STATUS"
}
