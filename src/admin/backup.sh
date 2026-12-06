#!/usr/bin/env bash
# src/admin/backup.sh: standalone backup automation script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   backup.sh ACTION [ARGS...] [--yes] [--dry-run] [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_BACKUP_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_BACKUP_LOADED=1

  _BACKUP_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  _BACKUP_SELF="$_BACKUP_DIR/$(basename "${BASH_SOURCE[0]}")"
  # shellcheck source=src/admin/common.sh
  source "$_BACKUP_DIR/common.sh"

  : "${OSBUDDY_BACKUP_DIR:=$HOME/os-buddy-backups}"
  : "${OSBUDDY_BACKUP_KEEP:=7}"
  : "${OSBUDDY_CRONTAB:=crontab}"
  BACKUP_CRON_MARK="# os-buddy-backup"

  backup_usage() {
    cat <<EOF
Usage: backup.sh ACTION ... [--yes] [--dry-run]

  create PATH                                archive PATH into the backup folder
  list                                       backups, sizes, ages and schedules
  verify [FILE]                              check checksums and archives (all by default)
  restore FILE [DEST]                        unpack into DEST (a new or empty folder)
  schedule PATH hourly|daily|weekly [HH:MM]  back up PATH with cron
  unschedule PATH                            remove that schedule

Backup folder: $OSBUDDY_BACKUP_DIR   (OSBUDDY_BACKUP_DIR)
Keep per name: $OSBUDDY_BACKUP_KEEP newest   (OSBUDDY_BACKUP_KEEP)
Exit code: 0 fine, 4 no backups yet or missing checksum, 5 damaged backup, 1 error, 2 usage error.
EOF
  }

  backup_name() {
    local base
    base="$(basename "$1")"
    [[ "$base" == / || -z "$base" ]] && base="root"
    base="${base//[^A-Za-z0-9._-]/_}"
    printf '%s' "$base"
  }

  backup_kb() {
    du -k "$1" | awk '{ print $1 }'
  }

  backup_files() {
    [[ -d "$OSBUDDY_BACKUP_DIR" ]] || return 0
    find "$OSBUDDY_BACKUP_DIR" -maxdepth 1 -type f -name '*-[0-9]*-[0-9]*.tar.gz' | sort
  }

  backup_crontab_read() {
    "$OSBUDDY_CRONTAB" -l 2>/dev/null || true
  }

  # ---- create ----

  backup_create() {
    local src="${1:-}" abs parent base name stamp file tmp rel start took kb count removed=0 old
    local -a exclude=()
    [[ -n "$src" ]] || { admin_error "backup create needs a PATH"; return "$ADMIN_USAGE"; }
    [[ -e "$src" ]] || { admin_error "not found: $src"; return "$ADMIN_ERR"; }
    [[ -r "$src" ]] || { admin_error "cannot read: $src"; return "$ADMIN_ERR"; }

    abs="$(admin_abspath "$src")"
    parent="$(dirname "$abs")"
    base="$(basename "$abs")"
    if [[ "$parent" == / && "$base" == / ]]; then
      admin_error "backing up / as a whole is not supported; choose a folder"
      return "$ADMIN_ERR"
    fi

    name="$(backup_name "$abs")"
    stamp="$(date '+%Y%m%d-%H%M%S')"
    file="$OSBUDDY_BACKUP_DIR/$name-$stamp.tar.gz"

    viz_title "Backup: $abs"
    if [[ "${ADMIN_DRY_RUN:-0}" == 1 ]]; then
      viz_kv "Would write" "$file"
      viz_badge info "dry run: nothing was changed"
      return 0
    fi

    mkdir -p "$OSBUDDY_BACKUP_DIR" || { admin_error "cannot create $OSBUDDY_BACKUP_DIR"; return "$ADMIN_ERR"; }
    if [[ -e "$file" ]]; then
      admin_error "a backup of $name was already made this second; try again in a moment"
      return "$ADMIN_ERR"
    fi

    case "$(admin_abspath "$OSBUDDY_BACKUP_DIR")/" in
      "$abs"/*)
        rel="$(admin_abspath "$OSBUDDY_BACKUP_DIR")"
        exclude=(--exclude="$base/${rel#"$abs"/}")
        ;;
    esac

    tmp="$file.partial"
    start=$SECONDS
    if ! tar -czf "$tmp" ${exclude[@]+"${exclude[@]}"} -C "$parent" "$base" 2>"$tmp.err"; then
      admin_error "tar failed: $(head -n 3 "$tmp.err")"
      rm -f "$tmp" "$tmp.err"
      return "$ADMIN_ERR"
    fi
    rm -f "$tmp.err"
    mv "$tmp" "$file"
    printf '%s  %s\n' "$(admin_sha256 "$file")" "$(basename "$file")" > "$file.sha256"
    took=$(( SECONDS - start ))
    kb="$(backup_kb "$file")"
    count="$(tar -tzf "$file" | grep -c . || true)"

    while IFS= read -r old; do
      [[ -n "$old" ]] || continue
      rm -f "$old" "$old.sha256" && removed=$(( removed + 1 ))
    done < <(backup_files | grep "/$name-[0-9]\{8\}-[0-9]\{6\}\.tar\.gz$" |
             awk -v k="$OSBUDDY_BACKUP_KEEP" '{ a[NR] = $0 } END { for (i = 1; i <= NR - k; i++) print a[i] }' || true)

    viz_section "Result"
    {
      printf 'Archive\tSize\tEntries\tTook\n'
      printf '%s\t%s\t%s\t%ss\n' "$(basename "$file")" "$(admin_human_kb "$kb")" "$count" "$took"
    } | viz_table
    viz_badge ok "backup written and checksum saved"
    (( removed > 0 )) && viz_badge info "removed $removed old backup(s) of $name (keeping $OSBUDDY_BACKUP_KEEP)"
    return 0
  }

  # ---- list ----

  backup_schedules_table() {
    local lines
    lines="$(backup_crontab_read | grep -F "$BACKUP_CRON_MARK" || true)"
    if [[ -z "$lines" ]]; then
      viz_badge info "no schedules. Try: backup.sh schedule ~/Documents daily"
      return 0
    fi
    {
      printf 'When\tFolder\n'
      printf '%s\n' "$lines" | awk -v mark="$BACKUP_CRON_MARK" '{
        if ($2 == "*")      when = sprintf("hourly at :%02d", $1)
        else if ($5 == "0") when = sprintf("weekly (Sun) at %02d:%02d", $2, $1)
        else                when = sprintf("daily at %02d:%02d", $2, $1)
        i = index($0, mark); folder = substr($0, i + length(mark) + 1)
        gsub(/\\/, "", folder)
        print when "\t" folder
      }'
    } | viz_table
  }

  backup_list() {
    local f now newest=0 m total=0 kb n=0 check rows=""
    viz_title "Backups"
    viz_kv "Folder" "$OSBUDDY_BACKUP_DIR"
    viz_kv "Keep" "$OSBUDDY_BACKUP_KEEP newest per name"

    viz_section "Archives"
    now="$(date +%s)"
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      m="$(admin_mtime "$f")"
      kb="$(backup_kb "$f")"
      if [[ -f "$f.sha256" ]]; then check="saved"; else check="missing"; fi
      rows+="$(basename "$f")"$'\t'"$(admin_format_epoch "$m")"$'\t'"$(admin_human_age $(( now - m )))"
      rows+=$'\t'"$(admin_human_kb "$kb")"$'\t'"$check"$'\n'
      (( m > newest )) && newest=$m
      total=$(( total + kb ))
      n=$(( n + 1 ))
    done < <(backup_files)

    if (( n > 0 )); then
      printf 'Archive\tCreated\tAge\tSize\tChecksum\n%s' "$rows" | viz_table
    else
      viz_badge info "the folder has no backups"
    fi

    viz_section "Schedules"
    backup_schedules_table

    viz_section "Status"
    if (( n == 0 )); then
      viz_badge warn "no backups yet. Try: backup.sh create ~/Documents"
      return "$ADMIN_WARN"
    fi
    viz_badge ok "$n backup(s), $(admin_human_kb "$total") in total, newest $(admin_human_age $(( now - newest ))) ago"
    return 0
  }

  # ---- verify ----

  backup_verify() {
    local target="${1:-}" f saved real sum arch status="$ADMIN_OK"
    local -a files=()
    if [[ -n "$target" ]]; then
      [[ -f "$target" ]] || target="$OSBUDDY_BACKUP_DIR/$target"
      [[ -f "$target" ]] || { admin_error "no such backup: $1"; return "$ADMIN_ERR"; }
      files=("$target")
    else
      while IFS= read -r f; do
        [[ -n "$f" ]] && files+=("$f")
      done < <(backup_files)
    fi

    viz_title "Verify backups"
    if (( ${#files[@]} == 0 )); then
      viz_badge warn "no backups to verify"
      return "$ADMIN_WARN"
    fi

    {
      printf 'Archive\tChecksum\tArchive readable\tStatus\n'
      for f in "${files[@]}"; do
        saved="$(awk '{ print $1 }' "$f.sha256" 2>/dev/null || true)"
        real="$(admin_sha256 "$f")"
        if [[ -z "$saved" ]]; then sum="missing"
        elif [[ "$saved" == "$real" ]]; then sum="match"
        else sum="DIFFERENT"; fi
        if tar -tzf "$f" >/dev/null 2>&1; then arch="yes"; else arch="NO"; fi
        if [[ "$sum" == DIFFERENT || "$arch" == NO ]]; then
          printf '%s\t%s\t%s\t%s\n' "$(basename "$f")" "$sum" "$arch" "${VIZ_RED}DAMAGED${VIZ_RESET}"
        elif [[ "$sum" == missing ]]; then
          printf '%s\t%s\t%s\t%s\n' "$(basename "$f")" "$sum" "$arch" "${VIZ_YELLOW}UNSURE${VIZ_RESET}"
        else
          printf '%s\t%s\t%s\t%s\n' "$(basename "$f")" "$sum" "$arch" "${VIZ_GREEN}OK${VIZ_RESET}"
        fi
      done
    } | viz_table

    for f in "${files[@]}"; do
      saved="$(awk '{ print $1 }' "$f.sha256" 2>/dev/null || true)"
      if { [[ -n "$saved" && "$saved" != "$(admin_sha256 "$f")" ]]; } || ! tar -tzf "$f" >/dev/null 2>&1; then
        viz_badge crit "$(basename "$f") is damaged: do not rely on it"
        status="$ADMIN_CRIT"
      elif [[ -z "$saved" ]]; then
        viz_badge warn "$(basename "$f") has no checksum file, so damage cannot be ruled out"
        status="$(admin_worse "$status" "$ADMIN_WARN")"
      fi
    done
    (( status == ADMIN_OK )) && viz_badge ok "all ${#files[@]} backup(s) are intact"
    return "$status"
  }

  # ---- restore ----
  # Args: $1=file, $2=dest (optional), $3=approved (0|1, optional)
  backup_restore() {
    local file="${1:-}" dest="${2:-}" approved="${3:-${ADMIN_YES:-0}}"
    [[ -n "$file" ]] || { admin_error "backup restore needs a FILE (see: backup.sh list)"; return "$ADMIN_USAGE"; }
    [[ -f "$file" ]] || file="$OSBUDDY_BACKUP_DIR/$file"
    [[ -f "$file" ]] || { admin_error "no such backup: $1"; return "$ADMIN_ERR"; }
    [[ -n "$dest" ]] || dest="./restore-$(date '+%Y%m%d-%H%M%S')"

    if [[ -e "$dest" && ! -d "$dest" ]]; then
      admin_error "$dest exists and is not a folder"
      return "$ADMIN_ERR"
    fi
    if [[ -d "$dest" && -n "$(ls -A "$dest")" ]]; then
      admin_error "$dest is not empty; choose a new folder so nothing is overwritten"
      return "$ADMIN_ERR"
    fi

    viz_title "Restore $(basename "$file")"
    backup_verify "$file" >/dev/null || { admin_error "the backup is damaged; restore stopped"; return "$ADMIN_CRIT"; }
    viz_kv "Into" "$dest"
    if [[ "${ADMIN_DRY_RUN:-0}" != 1 ]]; then
      mkdir -p "$dest" || { admin_error "cannot create $dest"; return "$ADMIN_ERR"; }
    fi
    if ! admin_exec "Unpack $(basename "$file")" --approved "$approved" tar -xzf "$file" -C "$dest"; then
      rmdir "$dest" 2>/dev/null || true
      return "$ADMIN_ERR"
    fi
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && return 0
    viz_badge ok "restored into $dest"
    return 0
  }

  # ---- schedule (cron) ----

  backup_cron_line() {
    local src="$1" when="$2" at="${3:-02:00}" hh mm expr runner
    [[ "$at" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]] || { admin_error "time must be HH:MM, e.g. 02:30"; return "$ADMIN_USAGE"; }
    hh="$((10#${BASH_REMATCH[1]}))"
    mm="$((10#${BASH_REMATCH[2]}))"
    case "$when" in
      hourly) expr="$mm * * * *" ;;
      daily)  expr="$mm $hh * * *" ;;
      weekly) expr="$mm $hh * * 0" ;;
      *)      admin_error "when must be hourly, daily or weekly"; return "$ADMIN_USAGE" ;;
    esac
    runner="${OSBUDDY_BACKUP_RUNNER:-$_BACKUP_SELF}"
    printf '%s %q %q create %q >> %q 2>&1 %s %q\n' "$expr" "$BASH" "$runner" "$src" \
      "$OSBUDDY_BACKUP_DIR/backup.log" "$BACKUP_CRON_MARK" "$src" | sed 's/%/\\%/g'
  }

  # Args: $1=src, $2=when, $3=at (optional), $4=approved (0|1, optional)
  backup_schedule() {
    local src="${1:-}" when="${2:-}" at="${3:-}" approved="${4:-${ADMIN_YES:-0}}" abs line current
    [[ -n "$src" && -n "$when" ]] || { admin_error "usage: backup.sh schedule PATH hourly|daily|weekly [HH:MM]"; return "$ADMIN_USAGE"; }
    [[ -e "$src" ]] || { admin_error "not found: $src"; return "$ADMIN_ERR"; }
    command -v "$OSBUDDY_CRONTAB" >/dev/null 2>&1 || { admin_error "cron is not installed (no crontab command)"; return "$ADMIN_ERR"; }

    abs="$(admin_abspath "$src")"
    line="$(backup_cron_line "$abs" "$when" "${at:-02:00}")" || return $?
    current="$(backup_crontab_read)"
    if grep -qF "$BACKUP_CRON_MARK $(printf '%q' "$abs")" <<< "$current"; then
      admin_error "$abs is already scheduled; run: backup.sh unschedule $(printf '%q' "$abs")"
      return "$ADMIN_ERR"
    fi

    viz_title "Schedule backup"
    viz_kv "Folder" "$abs"
    viz_kv "When" "$when${at:+ at $at}"
    viz_kv "Log" "$OSBUDDY_BACKUP_DIR/backup.log"
    printf '  %sThis line will be added to your crontab:%s\n    %s\n' "$VIZ_DIM" "$VIZ_RESET" "$line"
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && { viz_badge info "dry run: nothing was changed"; return 0; }
    admin_confirm "Add it?" "$approved" || { viz_badge info "cancelled, nothing was changed"; return "$ADMIN_ERR"; }

    mkdir -p "$OSBUDDY_BACKUP_DIR" || { admin_error "cannot create $OSBUDDY_BACKUP_DIR"; return "$ADMIN_ERR"; }
    { [[ -n "$current" ]] && printf '%s\n' "$current"; printf '%s\n' "$line"; } | "$OSBUDDY_CRONTAB" - ||
      { admin_error "crontab refused the change"; return "$ADMIN_ERR"; }
    viz_badge ok "scheduled. Check later with: backup.sh list"
    return 0
  }

  # Args: $1=src, $2=approved (0|1, optional)
  backup_unschedule() {
    local src="${1:-}" approved="${2:-${ADMIN_YES:-0}}" abs current keep
    [[ -n "$src" ]] || { admin_error "usage: backup.sh unschedule PATH"; return "$ADMIN_USAGE"; }
    abs="$( [[ -e "$src" ]] && admin_abspath "$src" || printf '%s' "$src" )"
    current="$(backup_crontab_read)"
    if ! grep -qF "$BACKUP_CRON_MARK $(printf '%q' "$abs")" <<< "$current"; then
      admin_error "no schedule found for $abs"
      return "$ADMIN_ERR"
    fi
    keep="$(grep -vF "$BACKUP_CRON_MARK $(printf '%q' "$abs")" <<< "$current" || true)"

    viz_title "Remove backup schedule"
    viz_kv "Folder" "$abs"
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && { viz_badge info "dry run: nothing was changed"; return 0; }
    admin_confirm "Remove it?" "$approved" || { viz_badge info "cancelled, nothing was changed"; return "$ADMIN_ERR"; }

    { printf '%s\n' "$keep" | grep -v '^$' || true; } | "$OSBUDDY_CRONTAB" - ||
      { admin_error "crontab refused the change"; return "$ADMIN_ERR"; }
    viz_badge ok "schedule removed (existing backups are kept)"
    return 0
  }

  admin_cmd_backup() {
    local approved="${ADMIN_YES:-0}"
    case "${1:-}" in
      create)       backup_create "${2:-}" ;;
      list|"")      backup_list ;;
      verify)       backup_verify "${2:-}" ;;
      restore)      backup_restore "${2:-}" "${3:-}" "$approved" ;;
      schedule)     backup_schedule "${2:-}" "${3:-}" "${4:-}" "$approved" ;;
      unschedule)   backup_unschedule "${2:-}" "$approved" ;;
      -h|--help)    backup_usage ;;
      *)            admin_error "unknown backup action: $1"; backup_usage >&2; return "$ADMIN_USAGE" ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_backup ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
