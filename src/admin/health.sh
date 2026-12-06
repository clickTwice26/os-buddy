#!/usr/bin/env bash
# src/admin/health.sh: standalone system health report script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   health.sh [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_HEALTH_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_HEALTH_LOADED=1

  _HEALTH_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_HEALTH_DIR/common.sh"
  # shellcheck source=src/admin/disk.sh
  source "$_HEALTH_DIR/disk.sh"

  health_usage() {
    cat <<'EOF'
Usage: health.sh

Shows uptime, CPU usage, load, memory, swap and the fullest disk,
each with a bar, then one overall verdict.

Exit code: 0 healthy, 4 warning, 5 critical, 1 error, 2 usage error.
Levels: OSBUDDY_WARN_PCT (default 70) and OSBUDDY_CRIT_PCT (default 90).
EOF
  }

  # ---- platform data collectors ----

  health_os() {
    if [[ -r /etc/os-release ]]; then
      awk -F= '$1 == "PRETTY_NAME" { gsub(/"/, "", $2); print $2 }' /etc/os-release
    elif command -v sw_vers >/dev/null 2>&1; then
      printf '%s %s\n' "$(sw_vers -productName)" "$(sw_vers -productVersion)"
    else
      uname -s
    fi
  }

  health_cores() {
    local n
    n="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || true)"
    [[ "$n" =~ ^[0-9]+$ ]] || n=1
    printf '%s\n' "$n"
  }

  health_parse_boottime() {
    sed -E 's/^[^0-9]*([0-9]+).*/\1/'
  }

  health_uptime_seconds() {
    local boot
    if [[ -r /proc/uptime ]]; then
      awk '{ printf "%d\n", $1 }' /proc/uptime
    else
      boot="$(sysctl -n kern.boottime 2>/dev/null | health_parse_boottime || true)"
      [[ "$boot" =~ ^[0-9]+$ ]] && printf '%s\n' $(( $(date +%s) - boot )) || printf '0\n'
    fi
  }

  health_load() {
    if [[ -r /proc/loadavg ]]; then
      awk '{ print $1, $2, $3 }' /proc/loadavg
    else
      sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{ print $1, $2, $3 }'
    fi
  }

  health_parse_proc_stat() {
    awk '
      {
        idle = $5 + $6; total = 0
        for (i = 2; i <= 9; i++) total += $i
        if (NR == 1) { idle1 = idle; total1 = total }
        else         { idle2 = idle; total2 = total }
      }
      END {
        dt = total2 - total1
        if (dt <= 0) { print 0; exit }
        printf "%d\n", (dt - (idle2 - idle1)) * 100 / dt + 0.5
      }'
  }

  health_cpu_pct() {
    local a b
    if [[ -r /proc/stat ]]; then
      a="$(head -n 1 /proc/stat)"
      sleep 0.5
      b="$(head -n 1 /proc/stat)"
      printf '%s\n%s\n' "$a" "$b" | health_parse_proc_stat
    else
      ps -A -o %cpu= 2>/dev/null | awk -v cores="$(health_cores)" '
        { sum += $1 }
        END { p = sum / cores; if (p > 100) p = 100; printf "%d\n", p }'
    fi
  }

  health_parse_meminfo() {
    awk '
      $1 == "MemTotal:"     { total = $2 }
      $1 == "MemAvailable:" { avail = $2 }
      $1 == "MemFree:"      { free = $2 }
      $1 == "Buffers:"      { buf = $2 }
      $1 == "Cached:"       { cached = $2 }
      $1 == "SwapTotal:"    { st = $2 }
      $1 == "SwapFree:"     { sf = $2 }
      END {
        if (avail == "") avail = free + buf + cached
        printf "%d %d %d %d\n", total, total - avail, st, st - sf
      }'
  }

  health_parse_vm_stat() {
    awk '
      /page size of/                  { size = $8 }
      /^Pages active:/                { act = $3 }
      /^Pages wired down:/            { wired = $4 }
      /^Pages occupied by compressor:/ { comp = $5 }
      END {
        if (size == "") size = 4096
        gsub(/\./, "", act); gsub(/\./, "", wired); gsub(/\./, "", comp)
        printf "%d\n", (act + wired + comp) * size / 1024
      }'
  }

  health_parse_swapusage() {
    awk '
      function kb(v) {
        if (v ~ /G$/) return v * 1024 * 1024
        if (v ~ /M$/) return v * 1024
        if (v ~ /K$/) return v + 0
        return v / 1024
      }
      { printf "%d %d\n", kb($3), kb($6) }'
  }

  health_memory() {
    local total
    if [[ -r /proc/meminfo ]]; then
      health_parse_meminfo < /proc/meminfo
    else
      total=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1024 ))
      printf '%s %s %s\n' "$total" \
        "$(vm_stat 2>/dev/null | health_parse_vm_stat)" \
        "$(sysctl -n vm.swapusage 2>/dev/null | health_parse_swapusage)"
    fi
  }

  # ---- formatting helpers ----

  health_format_uptime() {
    local s="${1:-0}" d h m out=""
    d=$(( s / 86400 ))
    h=$(( s % 86400 / 3600 ))
    m=$(( s % 3600 / 60 ))
    (( d == 1 )) && out="1 day, "
    (( d > 1 )) && out="$d days, "
    printf '%s%d h %d min\n' "$out" "$h" "$m"
  }

  health_pct() {
    if (( $2 > 0 )); then printf '%d\n' $(( $1 * 100 / $2 )); else printf '0\n'; fi
  }

  # ---- collection and report ----

  HEALTH_CORES=1
  HEALTH_ROWS=()

  health_collect() {
    local load l1 l5 l15 load_pct cpu mem total used st su disk mount dsize dused dpct
    HEALTH_CORES="$(health_cores)"
    load="$(health_load)"
    read -r l1 l5 l15 <<< "${load:-0 0 0}"
    load_pct="$(awk -v l="${l1:-0}" -v c="$HEALTH_CORES" 'BEGIN { printf "%d", l * 100 / c + 0.5 }')"
    cpu="$(health_cpu_pct)"
    mem="$(health_memory)"
    read -r total used st su <<< "${mem:-0 0 0 0}"

    disk="$(disk_list | sort -t $'\t' -k6,6n | tail -n 1 || true)"
    IFS=$'\t' read -r mount _ dsize dused _ dpct <<< "${disk:-/	-	0	0	0	0}"

    HEALTH_ROWS=()
    HEALTH_ROWS+=("CPU usage|${cpu:-0}|measured over 0.5 s")
    HEALTH_ROWS+=("Load (1 min)|${load_pct:-0}|$l1 / $l5 / $l15 on $HEALTH_CORES cores")
    HEALTH_ROWS+=("Memory|$(health_pct "${used:-0}" "${total:-0}")|$(admin_human_kb "${used:-0}") of $(admin_human_kb "${total:-0}")")
    if (( ${st:-0} > 0 )); then
      HEALTH_ROWS+=("Swap|$(health_pct "${su:-0}" "$st")|$(admin_human_kb "${su:-0}") of $(admin_human_kb "$st")")
    fi
    HEALTH_ROWS+=("Disk ${mount:-/}|${dpct:-0}|$(admin_human_kb "${dused:-0}") of $(admin_human_kb "${dsize:-0}")")
  }

  health_table() {
    local row name pct detail level
    {
      printf 'Resource\tUsage\tDetail\tStatus\n'
      for row in ${HEALTH_ROWS[@]+"${HEALTH_ROWS[@]}"}; do
        IFS='|' read -r name pct detail <<< "$row"
        level="$(viz_level "$pct")"
        printf '%s\t%s\t%s\t%s\n' "$name" "$(viz_bar "$pct" 20)" "$detail" \
          "$(viz_level_color "$pct")$(admin_upper "$level")$VIZ_RESET"
      done
    } | viz_table
  }

  health_issues() {
    local row name pct detail level text status="$ADMIN_OK"
    for row in ${HEALTH_ROWS[@]+"${HEALTH_ROWS[@]}"}; do
      IFS='|' read -r name pct detail <<< "$row"
      level="$(viz_level "$pct")"
      [[ "$level" == ok ]] && continue
      if (( pct > 100 )); then
        text="$name is $(awk -v p="$pct" 'BEGIN { printf "%.1f", p / 100 }')x what the cores can run ($detail)"
      else
        text="$name is at $pct% ($detail)"
      fi
      viz_badge "$level" "$text"
      if [[ "$level" == crit ]]; then
        status="$(admin_worse "$status" "$ADMIN_CRIT")"
      else
        status="$(admin_worse "$status" "$ADMIN_WARN")"
      fi
    done
    return "$status"
  }

  admin_cmd_health() {
    local status
    case "${1:-}" in
      -h|--help) health_usage; return 0 ;;
      "")        ;;
      *)         admin_error "unknown argument: $1"; health_usage >&2; return "$ADMIN_USAGE" ;;
    esac

    health_collect

    viz_title "System health"
    viz_section "System"
    viz_kv "Host" "$(uname -n)"
    viz_kv "OS" "$(health_os)"
    viz_kv "Kernel" "$(uname -sr) ($(uname -m))"
    viz_kv "Uptime" "$(health_format_uptime "$(health_uptime_seconds)")"
    viz_kv "CPU cores" "$HEALTH_CORES"

    viz_section "Resources"
    health_table

    viz_section "Verdict"
    health_issues
    status=$?
    case "$status" in
      "$ADMIN_OK")   viz_badge ok   "System is healthy" ;;
      "$ADMIN_WARN") viz_badge warn "System needs attention soon" ;;
      *)             viz_badge crit "System needs attention now" ;;
    esac
    return "$status"
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_health ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
