#!/usr/bin/env bash
# src/admin/backup.sh: standalone backup automation script for OS-Buddy.
# Works offline on Linux and macOS (POSIX/Bash compatible).
#
# Usage:
#   backup.sh ACTION [ARGS...] [--tag NAME] [--keep N] [--exclude PATTERN] [--json] [--yes] [--dry-run] [-h|--help]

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
  admin_is_uint "$OSBUDDY_BACKUP_KEEP" || OSBUDDY_BACKUP_KEEP=7

  backup_usage() {
    cat <<EOF
Usage: backup.sh ACTION ... [--tag NAME] [--keep N] [--exclude PATTERN] [--json] [--yes] [--dry-run]

  create PATH [--tag NAME] [--exclude PAT]   archive PATH into the backup folder
  list [--json]                              backups, sizes, ages and schedules
  contents FILE                              list entries inside a backup archive
  verify [FILE] [--json]                     check checksums and archives (all by default)
  prune [--keep N]                           remove old backups beyond N newest per name
  restore FILE [DEST]                        unpack into DEST (a new or empty folder)
  schedule PATH hourly|daily|weekly [HH:MM]  back up PATH with cron
  unschedule PATH                            remove that schedule

Backup folder: $OSBUDDY_BACKUP_DIR   (OSBUDDY_BACKUP_DIR)
Keep per name: $OSBUDDY_BACKUP_KEEP newest   (OSBUDDY_BACKUP_KEEP)
Exit code: 0 fine, 4 no backups yet or missing checksum, 5 damaged/unsafe backup, 1 error, 2 usage error.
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

  backup_resolve_file() {
    local target="${1:-}"
    [[ -n "$target" ]] || return 1
    [[ -f "$target" ]] && { printf '%s\n' "$target"; return 0; }
    [[ -f "$OSBUDDY_BACKUP_DIR/$target" ]] && { printf '%s\n' "$OSBUDDY_BACKUP_DIR/$target"; return 0; }
    return 1
  }

  # Verify archive contains no path-traversal ("..") or absolute path entries.
  backup_check_safe_paths() {
    local file="$1" unsafe
    unsafe="$(tar -tzf "$file" 2>/dev/null | awk '
      /^\// || /(^|\/)\.\.($|\/)/ { print; exit }
    ' || true)"
    if [[ -n "$unsafe" ]]; then
      admin_error "unsafe archive entry detected in $(basename "$file"): $unsafe"
      return 1
    fi
    return 0
  }

  # ---- create ----
  # Args: $1=src, remaining args=optional exclude patterns
  backup_create() {
    local src="${1:-}" abs parent base name stamp file tmp rel start took kb count removed=0 old pat
    local src_kb avail_kb
    local -a exclude=()
    [[ -n "$src" ]] || { admin_error "backup create needs a PATH"; return "$ADMIN_USAGE"; }
    shift
    for pat in "$@"; do
      [[ -n "$pat" ]] && exclude+=(--exclude="$pat")
    done

    [[ -e "$src" ]] || { admin_error "not found: $src"; return "$ADMIN_ERR"; }
    [[ -r "$src" ]] || { admin_error "cannot read: $src"; return "$ADMIN_ERR"; }

    abs="$(admin_abspath "$src")"
    parent="$(dirname "$abs")"
    base="$(basename "$abs")"
    if [[ "$parent" == / && "$base" == / ]]; then
      admin_error "backing up / as a whole is not supported; choose a folder"
      return "$ADMIN_ERR"
    fi

    if [[ -n "${_BACKUP_CREATE_TAG:-}" ]]; then
      name="$(backup_name "$_BACKUP_CREATE_TAG")"
    else
      name="$(backup_name "$abs")"
    fi
    stamp="$(date '+%Y%m%d-%H%M%S')"
    file="$OSBUDDY_BACKUP_DIR/$name-$stamp.tar.gz"

    viz_title "Backup: $abs"
    if [[ "${ADMIN_DRY_RUN:-0}" == 1 ]]; then
      viz_kv "Would write" "$file"
      (( ${#exclude[@]} > 0 )) && viz_kv "Excludes" "${exclude[*]}"
      viz_badge info "dry run: nothing was changed"
      return 0
    fi

    mkdir -p "$OSBUDDY_BACKUP_DIR" || { admin_error "cannot create $OSBUDDY_BACKUP_DIR"; return "$ADMIN_ERR"; }
    if [[ -e "$file" ]]; then
      admin_error "a backup of $name was already made this second; try again in a moment"
      return "$ADMIN_ERR"
    fi

    # Pre-flight disk-space check on the destination filesystem.
    src_kb="$(du -sk "$abs" 2>/dev/null | awk '{ print $1 }' || true)"
    avail_kb="$(df -P -k "$OSBUDDY_BACKUP_DIR" 2>/dev/null | awk 'NR == 2 { print $4 }' || true)"
    if admin_is_uint "${src_kb:-}" && admin_is_uint "${avail_kb:-}"; then
      if (( avail_kb < 1024 )); then
        admin_error "insufficient free space in $OSBUDDY_BACKUP_DIR ($(admin_human_kb "$avail_kb") available)"
        return "$ADMIN_ERR"
      elif (( src_kb > avail_kb )); then
        admin_warn "source is $(admin_human_kb "$src_kb") while destination has $(admin_human_kb "$avail_kb") free (compression may still fit)"
      fi
    fi

    case "$(admin_abspath "$OSBUDDY_BACKUP_DIR")/" in
      "$abs"/*)
        rel="$(admin_abspath "$OSBUDDY_BACKUP_DIR")"
        exclude+=(--exclude="$base/${rel#"$abs"/}")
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

    # Exact prefix matching in awk avoids regex metacharacters (like ".") in $name.
    while IFS= read -r old; do
      [[ -n "$old" ]] || continue
      rm -f "$old" "$old.sha256" && removed=$(( removed + 1 ))
    done < <(backup_files | awk -v prefix="${name}-" -v k="$OSBUDDY_BACKUP_KEEP" '
      {
        n = split($0, parts, "/")
        base = parts[n]
        if (index(base, prefix) == 1) {
          rest = substr(base, length(prefix) + 1)
          if (rest ~ /^[0-9]{8}-[0-9]{6}\.tar\.gz$/) {
            a[++c] = $0
          }
        }
      }
      END {
        for (i = 1; i <= c - k; i++) print a[i]
      }' || true)

    viz_section "Result"
    {
      printf 'Archive\tSize\tEntries\tTook\n'
      printf '%s\t%s\t%s\t%ss\n' "$(basename "$file")" "$(admin_human_kb "$kb")" "$count" "$took"
    } | viz_table
    viz_badge ok "backup written and checksum saved"
    (( removed > 0 )) && viz_badge info "removed $removed old backup(s) of $name (keeping $OSBUDDY_BACKUP_KEEP)"
    return 0
  }

  # ---- list & contents ----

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
    local f now newest=0 m total=0 kb n=0 check rows="" age_sec
    local -a json_archives=() json_sched=()
    now="$(date +%s)"
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      m="$(admin_mtime "$f")"
      kb="$(backup_kb "$f")"
      age_sec=$(( now - m ))
      if [[ -f "$f.sha256" ]]; then check="saved"; else check="missing"; fi
      rows+="$(basename "$f")"$'\t'"$(admin_format_epoch "$m")"$'\t'"$(admin_human_age "$age_sec")"
      rows+=$'\t'"$(admin_human_kb "$kb")"$'\t'"$check"$'\n'
      json_archives+=("$(admin_json_object \
        "$(admin_json_kv archive "$(basename "$f")")" \
        "$(admin_json_kv created "$(admin_format_epoch "$m")")" \
        "$(admin_json_kv age_seconds "$age_sec" num)" \
        "$(admin_json_kv size_kb "$kb" num)" \
        "$(admin_json_kv checksum "$check")")")
      (( m > newest )) && newest=$m
      total=$(( total + kb ))
      n=$(( n + 1 ))
    done < <(backup_files)

    if (( ${ADMIN_JSON:-0} == 1 )); then
      local sched_lines sl when folder newest_age=0
      (( n > 0 )) && newest_age=$(( now - newest ))
      sched_lines="$(backup_crontab_read | grep -F "$BACKUP_CRON_MARK" || true)"
      while IFS=$'\t' read -r when folder; do
        [[ -n "$when" ]] || continue
        json_sched+=("$(admin_json_object \
          "$(admin_json_kv when "$when")" \
          "$(admin_json_kv folder "$folder")")")
      done < <(printf '%s\n' "$sched_lines" | awk -v mark="$BACKUP_CRON_MARK" '
        /./ {
          if ($2 == "*")      when = sprintf("hourly at :%02d", $1)
          else if ($5 == "0") when = sprintf("weekly (Sun) at %02d:%02d", $2, $1)
          else                when = sprintf("daily at %02d:%02d", $2, $1)
          i = index($0, mark); folder = substr($0, i + length(mark) + 1)
          gsub(/\\/, "", folder)
          print when "\t" folder
        }' || true)
      admin_json_object \
        "$(admin_json_kv folder "$OSBUDDY_BACKUP_DIR")" \
        "$(admin_json_kv keep "$OSBUDDY_BACKUP_KEEP" num)" \
        "$(admin_json_kv count "$n" num)" \
        "$(admin_json_kv total_kb "$total" num)" \
        "$(admin_json_kv newest_age_seconds "$newest_age" num)" \
        "$(admin_json_kv archives "$(admin_json_array ${json_archives[@]+"${json_archives[@]}"})" raw)" \
        "$(admin_json_kv schedules "$(admin_json_array ${json_sched[@]+"${json_sched[@]}"})" raw)"
      printf '\n'
      (( n == 0 )) && return "$ADMIN_WARN"
      return 0
    fi

    viz_title "Backups"
    viz_kv "Folder" "$OSBUDDY_BACKUP_DIR"
    viz_kv "Keep" "$OSBUDDY_BACKUP_KEEP newest per name"

    viz_section "Archives"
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

  backup_contents() {
    local target="${1:-}" file entries count
    [[ -n "$target" ]] || { admin_error "backup contents needs a FILE"; return "$ADMIN_USAGE"; }
    file="$(backup_resolve_file "$target")" || { admin_error "no such backup: $target"; return "$ADMIN_ERR"; }

    viz_title "Contents of $(basename "$file")"
    if ! entries="$(tar -tzf "$file" 2>/dev/null)"; then
      admin_error "cannot read archive: $(basename "$file")"
      return "$ADMIN_CRIT"
    fi
    count="$(printf '%s\n' "$entries" | grep -c . || true)"
    viz_kv "Archive" "$file"
    viz_kv "Size" "$(admin_human_kb "$(backup_kb "$file")")"
    viz_kv "Entries" "$count"
    viz_section "Files"
    printf '%s\n' "$entries" | sed 's/^/  /'
    return 0
  }

  # ---- verify ----

  backup_verify() {
    local target="${1:-}" f saved real sum arch status="$ADMIN_OK" st_word overall="ok"
    local -a files=() json_items=()
    if [[ -n "$target" ]]; then
      f="$(backup_resolve_file "$target")" || { admin_error "no such backup: $target"; return "$ADMIN_ERR"; }
      files=("$f")
    else
      while IFS= read -r f; do
        [[ -n "$f" ]] && files+=("$f")
      done < <(backup_files)
    fi

    if (( ${#files[@]} == 0 )); then
      if (( ${ADMIN_JSON:-0} == 1 )); then
        admin_json_object \
          "$(admin_json_kv status "warn")" \
          "$(admin_json_kv archives "[]" raw)"
        printf '\n'
        return "$ADMIN_WARN"
      fi
      viz_title "Verify backups"
      viz_badge warn "no backups to verify"
      return "$ADMIN_WARN"
    fi

    if (( ${ADMIN_JSON:-0} == 1 )); then
      for f in "${files[@]}"; do
        saved="$(awk '{ print $1 }' "$f.sha256" 2>/dev/null || true)"
        real="$(admin_sha256 "$f")"
        if [[ -z "$saved" ]]; then sum="missing"
        elif [[ "$saved" == "$real" ]]; then sum="match"
        else sum="different"; fi
        if tar -tzf "$f" >/dev/null 2>&1; then arch="true"; else arch="false"; fi
        if [[ "$sum" == different || "$arch" == false ]]; then
          st_word="damaged"
          status="$ADMIN_CRIT"
        elif [[ "$sum" == missing ]]; then
          st_word="unsure"
          status="$(admin_worse "$status" "$ADMIN_WARN")"
        else
          st_word="ok"
        fi
        json_items+=("$(admin_json_object \
          "$(admin_json_kv archive "$(basename "$f")")" \
          "$(admin_json_kv checksum "$sum")" \
          "$(admin_json_kv readable "$arch" bool)" \
          "$(admin_json_kv status "$st_word")")")
      done
      (( status == ADMIN_WARN )) && overall="warn"
      (( status == ADMIN_CRIT )) && overall="crit"
      admin_json_object \
        "$(admin_json_kv status "$overall")" \
        "$(admin_json_kv archives "$(admin_json_array ${json_items[@]+"${json_items[@]}"})" raw)"
      printf '\n'
      return "$status"
    fi

    viz_title "Verify backups"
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

  # ---- prune ----
  # Args: $1=keep (default OSBUDDY_BACKUP_KEEP), $2=approved (0|1, optional)
  backup_prune() {
    local keep="${1:-$OSBUDDY_BACKUP_KEEP}" approved="${2:-${ADMIN_YES:-0}}" old removed=0
    local -a candidates=()
    admin_is_uint "$keep" && (( keep > 0 )) || {
      admin_error "--keep must be a positive integer: $keep"
      return "$ADMIN_USAGE"
    }

    while IFS= read -r old; do
      [[ -n "$old" ]] && candidates+=("$old")
    done < <(backup_files | awk -v k="$keep" '
      {
        n = split($0, parts, "/")
        base = parts[n]
        if (match(base, /-[0-9]{8}-[0-9]{6}\.tar\.gz$/)) {
          prefix = substr(base, 1, RSTART - 1)
          cnt[prefix]++
          files[prefix, cnt[prefix]] = $0
          if (!(prefix in seen)) { seen[prefix] = 1; order[++p] = prefix }
        }
      }
      END {
        for (i = 1; i <= p; i++) {
          pref = order[i]
          for (j = 1; j <= cnt[pref] - k; j++) {
            print files[pref, j]
          }
        }
      }' || true)

    viz_title "Prune backups (keep $keep per name)"
    if (( ${#candidates[@]} == 0 )); then
      viz_badge ok "nothing to prune"
      return 0
    fi

    for old in "${candidates[@]}"; do
      printf '  %s\n' "$(basename "$old")"
    done
    if [[ "${ADMIN_DRY_RUN:-0}" == 1 ]]; then
      viz_badge info "dry run: ${#candidates[@]} backup(s) would be removed"
      return 0
    fi
    admin_confirm "Remove ${#candidates[@]} old backup(s)?" "$approved" || {
      viz_badge info "cancelled, nothing was changed"
      return "$ADMIN_ERR"
    }

    for old in "${candidates[@]}"; do
      rm -f "$old" "$old.sha256" && removed=$(( removed + 1 ))
    done
    viz_badge ok "removed $removed old backup(s)"
    return 0
  }

  # ---- restore ----
  # Args: $1=file, $2=dest (optional), $3=approved (0|1, optional)
  backup_restore() {
    local target="${1:-}" dest="${2:-}" approved="${3:-${ADMIN_YES:-0}}" file
    [[ -n "$target" ]] || { admin_error "backup restore needs a FILE (see: backup.sh list)"; return "$ADMIN_USAGE"; }
    file="$(backup_resolve_file "$target")" || { admin_error "no such backup: $target"; return "$ADMIN_ERR"; }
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
    backup_check_safe_paths "$file" || { admin_error "unsafe paths in archive; restore stopped"; return "$ADMIN_CRIT"; }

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
    local approved="${ADMIN_YES:-0}" i=0 arg keep_val="$OSBUDDY_BACKUP_KEEP"
    local -a pos=() excludes=() args=("$@")
    _BACKUP_CREATE_TAG=""

    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          backup_usage
          return 0
          ;;
        --exclude)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--exclude requires a pattern"; return "$ADMIN_USAGE"; }
          excludes+=("${args[i]}")
          ;;
        --exclude=*)
          excludes+=("${arg#--exclude=}")
          ;;
        --tag)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--tag requires a name"; return "$ADMIN_USAGE"; }
          _BACKUP_CREATE_TAG="${args[i]}"
          ;;
        --tag=*)
          _BACKUP_CREATE_TAG="${arg#--tag=}"
          ;;
        --keep)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--keep requires a number"; return "$ADMIN_USAGE"; }
          keep_val="${args[i]}"
          ;;
        --keep=*)
          keep_val="${arg#--keep=}"
          ;;
        *)
          pos+=("$arg")
          ;;
      esac
      i=$(( i + 1 ))
    done

    case "${pos[0]:-}" in
      create)       backup_create "${pos[1]:-}" ${excludes[@]+"${excludes[@]}"} ;;
      list|"")      backup_list ;;
      contents)     backup_contents "${pos[1]:-}" ;;
      verify)       backup_verify "${pos[1]:-}" ;;
      prune)        backup_prune "$keep_val" "$approved" ;;
      restore)      backup_restore "${pos[1]:-}" "${pos[2]:-}" "$approved" ;;
      schedule)     backup_schedule "${pos[1]:-}" "${pos[2]:-}" "${pos[3]:-}" "$approved" ;;
      unschedule)   backup_unschedule "${pos[1]:-}" "$approved" ;;
      *)            admin_error "unknown backup action: ${pos[0]}"; backup_usage >&2; return "$ADMIN_USAGE" ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_backup ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
