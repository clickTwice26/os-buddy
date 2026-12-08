#!/usr/bin/env bash
# src/admin/disk.sh: standalone disk monitoring script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   disk.sh [PATH] [--limit N] [-h|--help]
#   disk.sh top PATH [N]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_DISK_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_DISK_LOADED=1

  _DISK_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_DISK_DIR/common.sh"

  disk_usage() {
    cat <<'EOF'
Usage: disk.sh [PATH] [--limit N]
       disk.sh top PATH [N]

Shows how full each disk is (space and inodes), with a bar and alert level.
With PATH, also lists the N biggest files and folders inside PATH (default 10).

Exit code: 0 all fine, 4 a disk/inode is above warning level,
5 a disk/inode is above critical level, 1 error, 2 usage error.
Levels: OSBUDDY_WARN_PCT (default 70) and OSBUDDY_CRIT_PCT (default 90).
EOF
  }

  # One line per real disk, tab-separated: mount, device, size_kb, used_kb, free_kb, use_pct.
  # "df -P -k" uses the portable POSIX layout on both Linux and macOS.
  # Falls back to "/" when running in containers with virtual rootfs (e.g. overlay).
  disk_list() {
    local out
    out="$(df -P -k 2>/dev/null | awk -v OFS='\t' '
      NR == 1 { next }
      $1 !~ /^\/dev\// { next }
      $1 ~ /^\/dev\/loop/ { next }
      $5 !~ /^[0-9]+%$/ { next }
      {
        mount = $6
        for (i = 7; i <= NF; i++) mount = mount " " $i
        pct = $5
        sub(/%/, "", pct)
        print mount, $1, $2, $3, $4, pct
      }' || true)"

    if [[ -z "$out" ]]; then
      out="$(df -P -k / 2>/dev/null | awk -v OFS='\t' '
        NR == 2 && $5 ~ /^[0-9]+%$/ {
          mount = $6
          for (i = 7; i <= NF; i++) mount = mount " " $i
          pct = $5
          sub(/%/, "", pct)
          print mount, $1, $2, $3, $4, pct
        }' || true)"
    fi
    [[ -n "$out" ]] && printf '%s\n' "$out"
    return 0
  }

  # One line per disk with fixed inodes, tab-separated: mount, device, inode_pct.
  disk_inode_list() {
    if [[ "$(admin_os_type)" == Darwin ]]; then
      df -i 2>/dev/null | awk -v OFS='\t' '
        NR == 1 { next }
        $1 !~ /^\/dev\// { next }
        $8 !~ /^[0-9]+%$/ { next }
        {
          mount = $9
          for (i = 10; i <= NF; i++) mount = mount " " $i
          pct = $8
          sub(/%/, "", pct)
          print mount, $1, pct
        }' || true
    else
      df -P -i 2>/dev/null | awk -v OFS='\t' '
        NR == 1 { next }
        $1 !~ /^\/dev\// { next }
        $1 ~ /^\/dev\/loop/ { next }
        $5 !~ /^[0-9]+%$/ { next }
        {
          mount = $6
          for (i = 7; i <= NF; i++) mount = mount " " $i
          pct = $5
          sub(/%/, "", pct)
          print mount, $1, pct
        }' || true
    fi
  }

  # List the N biggest files and folders directly inside a folder.
  # Args: $1=dir, $2=limit (default 10)
  disk_top() {
    local dir="$1" limit="${2:-10}" total kb item rows prefix pct
    while [[ "$dir" != "/" && "$dir" == */ ]]; do
      dir="${dir%/}"
    done
    prefix="$dir/"
    [[ "$dir" == "/" ]] && prefix="/"

    viz_section "Biggest items in $dir (top $limit)"

    rows="$(du -sk "$dir"/* "$dir"/.[!.]* "$dir"/..?* 2>/dev/null | sort -rn | head -n "$limit" || true)"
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
        pct="$(admin_clamp_pct $(( kb * 100 / total )))"
        printf '%s\t%s\t%s\n' "$(admin_human_kb "$kb")" \
          "$(viz_bar "$pct" 20)" "${item#"$prefix"}"
      done <<< "$rows"
    } | viz_table
  }

  admin_cmd_disk() {
    local path="" limit=10 mount dev size used free pct ipct level status="$ADMIN_OK"
    local -a alerts=() pos=()
    local i=0 arg val

    # Parse disk-specific options cleanly.
    local -a args=("$@")
    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          disk_usage
          return 0
          ;;
        -l|--limit)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--limit requires a number"; return "$ADMIN_USAGE"; }
          val="${args[i]}"
          admin_is_uint "$val" && (( val > 0 )) || { admin_error "--limit must be a positive integer: $val"; return "$ADMIN_USAGE"; }
          limit="$val"
          ;;
        --limit=*)
          val="${arg#--limit=}"
          admin_is_uint "$val" && (( val > 0 )) || { admin_error "--limit must be a positive integer: $val"; return "$ADMIN_USAGE"; }
          limit="$val"
          ;;
        -*)
          admin_error "unknown option: $arg"
          disk_usage >&2
          return "$ADMIN_USAGE"
          ;;
        *)
          pos+=("$arg")
          ;;
      esac
      i=$(( i + 1 ))
    done

    if (( ${#pos[@]} > 0 )); then
      if [[ "${pos[0]}" == top ]]; then
        [[ -n "${pos[1]:-}" ]] || { admin_error "disk top needs a PATH"; return "$ADMIN_USAGE"; }
        path="${pos[1]}"
        if [[ -n "${pos[2]:-}" ]]; then
          admin_is_uint "${pos[2]}" && (( pos[2] > 0 )) || { admin_error "count must be a positive integer: ${pos[2]}"; return "$ADMIN_USAGE"; }
          limit="${pos[2]}"
        fi
        (( ${#pos[@]} <= 3 )) || { admin_error "unexpected argument: ${pos[3]}"; return "$ADMIN_USAGE"; }
      else
        path="${pos[0]}"
        (( ${#pos[@]} <= 1 )) || { admin_error "unexpected argument: ${pos[1]}"; return "$ADMIN_USAGE"; }
      fi
      [[ -d "$path" ]] || { admin_error "not a folder: $path"; return "$ADMIN_ERR"; }
    fi

    # Build inode lookup rows once so we can show Inodes column & check alerts.
    local inode_rows
    inode_rows="$(disk_inode_list)"

    viz_title "Disk usage"
    viz_section "Filesystems"

    {
      printf 'Mount\tDevice\tSize\tUsed\tFree\tInodes\tUse\tStatus\n'
      while IFS=$'\t' read -r mount dev size used free pct; do
        [[ -n "$mount" ]] || continue
        ipct="$(printf '%s\n' "$inode_rows" | awk -F'\t' -v m="$mount" -v d="$dev" '$1 == m && $2 == d { print $3; exit }' || true)"
        [[ -n "$ipct" ]] && ipct="${ipct}%" || ipct="-"
        level="$(viz_level "$pct")"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mount" "$dev" \
          "$(admin_human_kb "$size")" "$(admin_human_kb "$used")" \
          "$(admin_human_kb "$free")" "$ipct" "$(viz_bar "$pct" 20)" \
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

    while IFS=$'\t' read -r mount dev ipct; do
      [[ -n "$mount" && -n "$ipct" ]] || continue
      level="$(viz_level "$ipct")"
      case "$level" in
        crit) alerts+=("crit|inode usage on $mount is $ipct%")
              status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) alerts+=("warn|inode usage on $mount is $ipct%")
              status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
    done <<< "$inode_rows"

    viz_section "Alerts"
    if (( ${#alerts[@]} == 0 )); then
      viz_badge ok "All disks and inodes are below ${OSBUDDY_WARN_PCT}%"
    else
      local a
      for a in "${alerts[@]}"; do
        viz_badge "${a%%|*}" "${a#*|}"
      done
    fi

    [[ -n "$path" ]] && disk_top "$path" "$limit"
    return "$status"
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_disk ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
