#!/usr/bin/env bash
# src/admin/disk.sh: standalone disk monitoring script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   disk.sh [PATH] [--limit N] [--type FSTYPE] [--json] [-h|--help]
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
Usage: disk.sh [PATH] [--limit N] [--type FSTYPE] [--json]
       disk.sh top PATH [N]

Shows how full each disk is (space and inodes), with a bar and alert level.
With PATH, also lists the N biggest files and folders inside PATH (default 10).

  -l, --limit N      number of top items to show for PATH (default 10)
  -t, --type FSTYPE  filter filesystems by type (e.g. ext4, xfs, apfs)
  -j, --json         emit machine-readable JSON output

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

  # Tab-separated lookup: mount, device, fstype
  disk_fstype_list() {
    if [[ "$(admin_os_type)" == Darwin ]]; then
      mount 2>/dev/null | awk -v OFS='\t' '
        {
          dev = $1
          idx = index($0, " on ")
          rest = substr($0, idx + 4)
          p = index(rest, " (")
          if (p > 0) {
            mnt = substr(rest, 1, p - 1)
            meta = substr(rest, p + 2)
            sub(/[,)].*/, "", meta)
            print mnt, dev, meta
          }
        }' || true
    else
      df -PT -k 2>/dev/null | awk -v OFS='\t' '
        NR == 1 { next }
        {
          mount = $7
          for (i = 8; i <= NF; i++) mount = mount " " $i
          print mount, $1, $2
        }' || true
    fi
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

  # Collect top-N items as JSON objects into stdout.
  disk_top_json() {
    local dir="$1" limit="${2:-10}" total kb item rows prefix pct
    local -a items=()
    while [[ "$dir" != "/" && "$dir" == */ ]]; do
      dir="${dir%/}"
    done
    prefix="$dir/"
    [[ "$dir" == "/" ]] && prefix="/"

    rows="$(du -sk "$dir"/* "$dir"/.[!.]* "$dir"/..?* 2>/dev/null | sort -rn | head -n "$limit" || true)"
    total="$(du -sk "$dir" 2>/dev/null | awk '{ print $1 }' || true)"
    (( ${total:-0} > 0 )) || total=1

    while IFS=$'\t' read -r kb item; do
      [[ -n "$kb" ]] || continue
      pct="$(admin_clamp_pct $(( kb * 100 / total )))"
      items+=("$(admin_json_object \
        "$(admin_json_kv item "${item#"$prefix"}")" \
        "$(admin_json_kv size_kb "$kb" num)" \
        "$(admin_json_kv share_pct "$pct" num)")")
    done <<< "$rows"
    admin_json_array ${items[@]+"${items[@]}"}
  }

  admin_cmd_disk() {
    local path="" limit=10 fs_filter="" mount dev size used free pct ipct fstype level status="$ADMIN_OK"
    local -a alerts=() pos=() fs_rows=() json_fs=() json_alerts=()
    local i=0 arg val fs_filter_lc fstype_lc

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
        -t|--type)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--type requires a filesystem type"; return "$ADMIN_USAGE"; }
          fs_filter="${args[i]}"
          ;;
        --type=*)
          fs_filter="${arg#--type=}"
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

    local inode_rows fstype_rows
    inode_rows="$(disk_inode_list)"
    fstype_rows="$(disk_fstype_list)"
    fs_filter_lc="$(printf '%s' "$fs_filter" | tr '[:upper:]' '[:lower:]')"

    while IFS=$'\t' read -r mount dev size used free pct; do
      [[ -n "$mount" ]] || continue
      fstype="$(printf '%s\n' "$fstype_rows" | awk -F'\t' -v m="$mount" -v d="$dev" '$1 == m && $2 == d { print $3; exit }' || true)"
      [[ -n "$fstype" ]] || fstype="-"
      if [[ -n "$fs_filter_lc" ]]; then
        fstype_lc="$(printf '%s' "$fstype" | tr '[:upper:]' '[:lower:]')"
        [[ "$fstype_lc" == "$fs_filter_lc" ]] || continue
      fi
      ipct="$(printf '%s\n' "$inode_rows" | awk -F'\t' -v m="$mount" -v d="$dev" '$1 == m && $2 == d { print $3; exit }' || true)"
      fs_rows+=("${mount}"$'\t'"${dev}"$'\t'"${fstype}"$'\t'"${size}"$'\t'"${used}"$'\t'"${free}"$'\t'"${pct}"$'\t'"${ipct}")

      level="$(viz_level "$pct")"
      case "$level" in
        crit) alerts+=("crit|$mount is $pct% full, only $(admin_human_kb "$free") left")
              status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
        warn) alerts+=("warn|$mount is $pct% full")
              status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
      esac
      if [[ -n "$ipct" ]]; then
        level="$(viz_level "$ipct")"
        case "$level" in
          crit) alerts+=("crit|inode usage on $mount is $ipct%")
                status="$(admin_worse "$status" "$ADMIN_CRIT")" ;;
          warn) alerts+=("warn|inode usage on $mount is $ipct%")
                status="$(admin_worse "$status" "$ADMIN_WARN")" ;;
        esac
      fi
    done < <(disk_list)

    if (( ${ADMIN_JSON:-0} == 1 )); then
      local row overall="ok" top_json="[]"
      (( status == ADMIN_WARN )) && overall="warn"
      (( status == ADMIN_CRIT )) && overall="crit"

      for row in ${fs_rows[@]+"${fs_rows[@]}"}; do
        IFS=$'\t' read -r mount dev fstype size used free pct ipct <<< "$row"
        level="$(viz_level "$pct")"
        json_fs+=("$(admin_json_object \
          "$(admin_json_kv mount "$mount")" \
          "$(admin_json_kv device "$dev")" \
          "$(admin_json_kv type "$fstype")" \
          "$(admin_json_kv size_kb "$size" num)" \
          "$(admin_json_kv used_kb "$used" num)" \
          "$(admin_json_kv free_kb "$free" num)" \
          "$(admin_json_kv use_pct "$pct" num)" \
          "$(admin_json_kv inode_pct "${ipct:-null}" "$( [[ -n "$ipct" ]] && echo num || echo raw )")" \
          "$(admin_json_kv level "$level")")")
      done
      local a
      for a in ${alerts[@]+"${alerts[@]}"}; do
        json_alerts+=("$(admin_json_object \
          "$(admin_json_kv level "${a%%|*}")" \
          "$(admin_json_kv message "${a#*|}")")")
      done
      [[ -n "$path" ]] && top_json="$(disk_top_json "$path" "$limit")"

      admin_json_object \
        "$(admin_json_kv status "$overall")" \
        "$(admin_json_kv warn_pct "$OSBUDDY_WARN_PCT" num)" \
        "$(admin_json_kv crit_pct "$OSBUDDY_CRIT_PCT" num)" \
        "$(admin_json_kv filesystems "$(admin_json_array ${json_fs[@]+"${json_fs[@]}"})" raw)" \
        "$(admin_json_kv alerts "$(admin_json_array ${json_alerts[@]+"${json_alerts[@]}"})" raw)" \
        "$(admin_json_kv top_items "$top_json" raw)"
      printf '\n'
      return "$status"
    fi

    viz_title "Disk usage"
    viz_section "Filesystems"
    if (( ${#fs_rows[@]} == 0 )); then
      viz_badge info "no filesystems matched${fs_filter:+ type '$fs_filter'}"
    else
      {
        printf 'Mount\tDevice\tType\tSize\tUsed\tFree\tInodes\tUse\tStatus\n'
        local row ipct_disp
        for row in "${fs_rows[@]}"; do
          IFS=$'\t' read -r mount dev fstype size used free pct ipct <<< "$row"
          [[ -n "$ipct" ]] && ipct_disp="${ipct}%" || ipct_disp="-"
          level="$(viz_level "$pct")"
          printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mount" "$dev" "$fstype" \
            "$(admin_human_kb "$size")" "$(admin_human_kb "$used")" \
            "$(admin_human_kb "$free")" "$ipct_disp" "$(viz_bar "$pct" 20)" \
            "$(viz_level_color "$pct")$(admin_upper "$level")$VIZ_RESET"
        done
      } | viz_table
    fi

    viz_section "Alerts"
    if (( ${#alerts[@]} == 0 )); then
      viz_badge ok "All matched disks and inodes are below ${OSBUDDY_WARN_PCT}%"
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
