#!/usr/bin/env bash
# src/admin/health.sh: standalone system health report script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   health.sh [--short] [--watch [SEC]] [--count N] [--json] [-h|--help]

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
Usage: health.sh [--short] [--watch [SEC]] [--count N] [--json]

Shows uptime, CPU usage, load, memory, swap and the fullest disk,
each with a bar, then one overall verdict.

  -s, --short        print a single-line summary instead of the full report
  -w, --watch [SEC]  refresh continuously every SEC seconds (default 2)
  -c, --count N      stop after N watch iterations (default: unlimited)
  -j, --json         emit machine-readable JSON output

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
    admin_is_uint "$n" && (( n > 0 )) || n=1
    printf '%s\n' "$n"
  }

  health_parse_boottime() {
    sed -E 's/^[^0-9]*([0-9]+).*/\1/'
  }

  health_uptime_seconds() {
    local boot
    if [[ -r /proc/uptime ]]; then
      LC_NUMERIC=C awk '{ printf "%d\n", $1 }' /proc/uptime
    else
      boot="$(sysctl -n kern.boottime 2>/dev/null | health_parse_boottime || true)"
      if admin_is_uint "$boot"; then
        printf '%s\n' $(( $(date +%s) - boot ))
      else
        printf '0\n'
      fi
    fi
  }

  health_load() {
    if [[ -r /proc/loadavg ]]; then
      LC_NUMERIC=C awk '{ print $1, $2, $3 }' /proc/loadavg
    else
      LC_NUMERIC=C sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{ print $1, $2, $3 }' || printf '0 0 0\n'
    fi
  }

  health_parse_proc_stat() {
    LC_NUMERIC=C awk '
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

  # Parse macOS `top -l 2 -n 0` output (uses the final CPU usage sample).
  health_parse_macos_top() {
    LC_NUMERIC=C awk '
      /CPU usage:/ {
        for (i = 1; i <= NF; i++) {
          if ($(i+1) ~ /^idle/) {
            val = $i
            sub(/%/, "", val)
            idle = val + 0
          }
        }
      }
      END {
        if (idle == "") exit 1
        busy = 100 - idle
        if (busy < 0) busy = 0
        if (busy > 100) busy = 100
        printf "%d\n", busy + 0.5
      }'
  }

  health_cpu_pct() {
    local a b pct=""
    if [[ -r /proc/stat ]]; then
      a="$(head -n 1 /proc/stat)"
      sleep 0.5
      b="$(head -n 1 /proc/stat)"
      pct="$(printf '%s\n%s\n' "$a" "$b" | health_parse_proc_stat)"
    elif command -v top >/dev/null 2>&1; then
      pct="$(top -l 2 -n 0 -s 1 2>/dev/null | health_parse_macos_top || true)"
    fi
    if ! admin_is_uint "${pct:-}"; then
      pct="$(LC_NUMERIC=C ps -A -o %cpu= 2>/dev/null | LC_NUMERIC=C awk -v cores="$(health_cores)" '
        { sum += $1 }
        END { p = sum / cores; if (p > 100) p = 100; printf "%d\n", p }' || printf '0')"
    fi
    admin_clamp_pct "${pct:-0}"
    printf '\n'
  }

  health_parse_meminfo() {
    LC_NUMERIC=C awk '
      $1 == "MemTotal:"     { total = $2 }
      $1 == "MemAvailable:" { avail = $2 }
      $1 == "MemFree:"      { free = $2 }
      $1 == "Buffers:"      { buf = $2 }
      $1 == "Cached:"       { cached = $2 }
      $1 == "SwapTotal:"    { st = $2 }
      $1 == "SwapFree:"     { sf = $2 }
      END {
        if (avail == "") avail = free + buf + cached
        used = total - avail
        if (used < 0) used = 0
        sused = st - sf
        if (sused < 0) sused = 0
        printf "%d %d %d %d\n", total, used, st, sused
      }'
  }

  health_parse_vm_stat() {
    LC_NUMERIC=C awk '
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
    LC_NUMERIC=C awk '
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
        "$(vm_stat 2>/dev/null | health_parse_vm_stat || echo 0)" \
        "$(sysctl -n vm.swapusage 2>/dev/null | health_parse_swapusage || echo '0 0')"
    fi
  }

  # ---- formatting helpers ----

  health_format_uptime() {
    local s="${1:-0}" d h m out=""
    admin_is_uint "$s" || s=0
    d=$(( s / 86400 ))
    h=$(( s % 86400 / 3600 ))
    m=$(( s % 3600 / 60 ))
    (( d == 1 )) && out="1 day, "
    (( d > 1 )) && out="$d days, "
    printf '%s%d h %d min\n' "$out" "$h" "$m"
  }

  health_pct() {
    if (( ${2:-0} > 0 )); then printf '%d\n' $(( $1 * 100 / $2 )); else printf '0\n'; fi
  }

  # ---- collection and report ----

  HEALTH_CORES=1
  HEALTH_ROWS=()
  HEALTH_UPTIME_SEC=0
  HEALTH_LOAD_1=0 HEALTH_LOAD_5=0 HEALTH_LOAD_15=0 HEALTH_LOAD_PCT=0
  HEALTH_CPU_PCT=0
  HEALTH_MEM_TOTAL_KB=0 HEALTH_MEM_USED_KB=0 HEALTH_MEM_PCT=0
  HEALTH_SWAP_TOTAL_KB=0 HEALTH_SWAP_USED_KB=0 HEALTH_SWAP_PCT=0
  HEALTH_DISK_MOUNT="/" HEALTH_DISK_SIZE_KB=0 HEALTH_DISK_USED_KB=0 HEALTH_DISK_PCT=0

  health_collect() {
    local load l1 l5 l15 load_pct cpu mem total used st su disk mount dsize dused dpct
    HEALTH_CORES="$(health_cores)"
    HEALTH_UPTIME_SEC="$(health_uptime_seconds)"
    load="$(health_load)"
    read -r l1 l5 l15 <<< "${load:-0 0 0}"
    load_pct="$(LC_NUMERIC=C awk -v l="${l1:-0}" -v c="$HEALTH_CORES" 'BEGIN { printf "%d", l * 100 / c + 0.5 }')"
    admin_is_uint "$load_pct" || load_pct=0
    cpu="$(health_cpu_pct)"
    admin_is_uint "$cpu" || cpu=0
    mem="$(health_memory)"
    read -r total used st su <<< "${mem:-0 0 0 0}"

    disk="$(disk_list | LC_NUMERIC=C sort -t $'\t' -k6,6n | tail -n 1 || true)"
    IFS=$'\t' read -r mount _ dsize dused _ dpct <<< "${disk:-/	-	0	0	0	0}"

    HEALTH_LOAD_1="${l1:-0}" HEALTH_LOAD_5="${l5:-0}" HEALTH_LOAD_15="${l15:-0}"
    HEALTH_LOAD_PCT="$load_pct"
    HEALTH_CPU_PCT="$cpu"
    HEALTH_MEM_TOTAL_KB="${total:-0}"
    HEALTH_MEM_USED_KB="${used:-0}"
    HEALTH_MEM_PCT="$(health_pct "$HEALTH_MEM_USED_KB" "$HEALTH_MEM_TOTAL_KB")"
    HEALTH_SWAP_TOTAL_KB="${st:-0}"
    HEALTH_SWAP_USED_KB="${su:-0}"
    HEALTH_SWAP_PCT="$(health_pct "$HEALTH_SWAP_USED_KB" "$HEALTH_SWAP_TOTAL_KB")"
    HEALTH_DISK_MOUNT="${mount:-/}"
    HEALTH_DISK_SIZE_KB="${dsize:-0}"
    HEALTH_DISK_USED_KB="${dused:-0}"
    HEALTH_DISK_PCT="${dpct:-0}"

    HEALTH_ROWS=()
    HEALTH_ROWS+=("CPU usage|$HEALTH_CPU_PCT|measured over 0.5 s")
    HEALTH_ROWS+=("Load (1 min)|$HEALTH_LOAD_PCT|$HEALTH_LOAD_1 / $HEALTH_LOAD_5 / $HEALTH_LOAD_15 on $HEALTH_CORES cores")
    HEALTH_ROWS+=("Memory|$HEALTH_MEM_PCT|$(admin_human_kb "$HEALTH_MEM_USED_KB") of $(admin_human_kb "$HEALTH_MEM_TOTAL_KB")")
    if (( HEALTH_SWAP_TOTAL_KB > 0 )); then
      HEALTH_ROWS+=("Swap|$HEALTH_SWAP_PCT|$(admin_human_kb "$HEALTH_SWAP_USED_KB") of $(admin_human_kb "$HEALTH_SWAP_TOTAL_KB")")
    fi
    HEALTH_ROWS+=("Disk $HEALTH_DISK_MOUNT|$HEALTH_DISK_PCT|$(admin_human_kb "$HEALTH_DISK_USED_KB") of $(admin_human_kb "$HEALTH_DISK_SIZE_KB")")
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
        text="$name is $(LC_NUMERIC=C awk -v p="$pct" 'BEGIN { printf "%.1f", p / 100 }')x what the cores can run ($detail)"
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

  health_status_only() {
    local row name pct detail level status="$ADMIN_OK"
    for row in ${HEALTH_ROWS[@]+"${HEALTH_ROWS[@]}"}; do
      IFS='|' read -r name pct detail <<< "$row"
      level="$(viz_level "$pct")"
      case "$level" in
        crit) status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
    done
    return "$status"
  }

  health_to_json() {
    local status="$1" overall="ok" row name pct detail level
    local -a res_json=()
    (( status == ADMIN_WARN )) && overall="warn"
    (( status == ADMIN_CRIT )) && overall="crit"

    for row in ${HEALTH_ROWS[@]+"${HEALTH_ROWS[@]}"}; do
      IFS='|' read -r name pct detail <<< "$row"
      level="$(viz_level "$pct")"
      res_json+=("$(admin_json_object \
        "$(admin_json_kv name "$name")" \
        "$(admin_json_kv pct "$pct" num)" \
        "$(admin_json_kv detail "$detail")" \
        "$(admin_json_kv level "$level")")")
    done

    local load_json mem_json swap_json disk_json
    load_json="$(admin_json_object \
      "$(admin_json_kv m1 "$HEALTH_LOAD_1" num)" \
      "$(admin_json_kv m5 "$HEALTH_LOAD_5" num)" \
      "$(admin_json_kv m15 "$HEALTH_LOAD_15" num)" \
      "$(admin_json_kv pct "$HEALTH_LOAD_PCT" num)")"
    mem_json="$(admin_json_object \
      "$(admin_json_kv total_kb "$HEALTH_MEM_TOTAL_KB" num)" \
      "$(admin_json_kv used_kb "$HEALTH_MEM_USED_KB" num)" \
      "$(admin_json_kv pct "$HEALTH_MEM_PCT" num)")"
    swap_json="$(admin_json_object \
      "$(admin_json_kv total_kb "$HEALTH_SWAP_TOTAL_KB" num)" \
      "$(admin_json_kv used_kb "$HEALTH_SWAP_USED_KB" num)" \
      "$(admin_json_kv pct "$HEALTH_SWAP_PCT" num)")"
    disk_json="$(admin_json_object \
      "$(admin_json_kv mount "$HEALTH_DISK_MOUNT")" \
      "$(admin_json_kv size_kb "$HEALTH_DISK_SIZE_KB" num)" \
      "$(admin_json_kv used_kb "$HEALTH_DISK_USED_KB" num)" \
      "$(admin_json_kv pct "$HEALTH_DISK_PCT" num)")"

    admin_json_object \
      "$(admin_json_kv status "$overall")" \
      "$(admin_json_kv host "$(uname -n)")" \
      "$(admin_json_kv os "$(health_os)")" \
      "$(admin_json_kv kernel "$(uname -sr)")" \
      "$(admin_json_kv arch "$(uname -m)")" \
      "$(admin_json_kv uptime_seconds "$HEALTH_UPTIME_SEC" num)" \
      "$(admin_json_kv cores "$HEALTH_CORES" num)" \
      "$(admin_json_kv cpu_pct "$HEALTH_CPU_PCT" num)" \
      "$(admin_json_kv load "$load_json" raw)" \
      "$(admin_json_kv memory "$mem_json" raw)" \
      "$(admin_json_kv swap "$swap_json" raw)" \
      "$(admin_json_kv disk "$disk_json" raw)" \
      "$(admin_json_kv resources "$(admin_json_array ${res_json[@]+"${res_json[@]}"})" raw)"
    printf '\n'
  }

  health_render_once() {
    local short="$1" status=0 summary="" row name pct detail badge="ok"
    health_collect

    if (( ${ADMIN_JSON:-0} == 1 )); then
      health_status_only || status=$?
      health_to_json "$status"
      return "$status"
    fi

    if (( short == 1 )); then
      health_status_only || status=$?
      for row in ${HEALTH_ROWS[@]+"${HEALTH_ROWS[@]}"}; do
        IFS='|' read -r name pct detail <<< "$row"
        summary+="${summary:+ | }${name}: ${pct}%"
      done
      case "$status" in
        "$ADMIN_OK")   badge="ok" ;;
        "$ADMIN_WARN") badge="warn" ;;
        *)             badge="crit" ;;
      esac
      viz_badge "$badge" "$summary"
      return "$status"
    fi

    viz_title "System health"
    viz_section "System"
    viz_kv "Host" "$(uname -n)"
    viz_kv "OS" "$(health_os)"
    viz_kv "Kernel" "$(uname -sr) ($(uname -m))"
    viz_kv "Uptime" "$(health_format_uptime "$HEALTH_UPTIME_SEC")"
    viz_kv "CPU cores" "$HEALTH_CORES"

    viz_section "Resources"
    health_table

    viz_section "Verdict"
    health_issues || status=$?
    case "$status" in
      "$ADMIN_OK")   viz_badge ok   "System is healthy" ;;
      "$ADMIN_WARN") viz_badge warn "System needs attention soon" ;;
      *)             viz_badge crit "System needs attention now" ;;
    esac
    return "$status"
  }

  admin_cmd_health() {
    local short=0 watch=0 interval=2 count=0 i=0 iter=0 status=0 arg next
    local -a args=("$@")
    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          health_usage
          return 0
          ;;
        -s|--short)
          short=1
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
          health_usage >&2
          return "$ADMIN_USAGE"
          ;;
      esac
      i=$(( i + 1 ))
    done

    if (( watch == 0 )); then
      health_render_once "$short"
      return $?
    fi

    trap 'return 0' INT TERM
    while true; do
      (( iter > 0 )) && [[ -t 1 ]] && printf '\033[H\033[J'
      status=0
      health_render_once "$short" || status=$?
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
  admin_cmd_health ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
