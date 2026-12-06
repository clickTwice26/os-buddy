# =====================================================================
# lib/admin/backup.sh
#
# Purpose:
#   "os-buddy backup": backup automation.
#
# How a backup is stored:
#   One compressed archive  NAME-YYYYmmdd-HHMMSS.tar.gz  plus a checksum
#   file  NAME-YYYYmmdd-HHMMSS.tar.gz.sha256  in the backup folder.
#   The checksum shows later whether the archive was damaged.
#   Old backups are removed automatically: only the newest
#   OSBUDDY_BACKUP_KEEP archives of each name are kept.
# =====================================================================

OSBUDDY_BACKUP_DIR="${OSBUDDY_BACKUP_DIR:-$HOME/os-buddy-backups}"
OSBUDDY_BACKUP_KEEP="${OSBUDDY_BACKUP_KEEP:-7}"
OSBUDDY_CRONTAB="${OSBUDDY_CRONTAB:-crontab}"    # the tests use a fake crontab

# Every cron line we add ends with this comment, so we can find our own
# lines again and never touch anybody else's.
BACKUP_CRON_MARK="# os-buddy-backup"


# ---------------------------------------------------------------------
# backup_usage
#   Prints the help text.
# ---------------------------------------------------------------------
backup_usage() {
  cat <<EOF
Usage: os-buddy backup ACTION ... [--yes] [--dry-run]

  create PATH               archive PATH into the backup folder
  list                      backups, sizes, ages and schedules
  verify [FILE]             check checksums and archives (all by default)
  restore FILE [DEST]       unpack into DEST (a new or empty folder)
  schedule PATH hourly|daily|weekly [HH:MM]   back up PATH with cron
  unschedule PATH           remove that schedule

Backup folder: $OSBUDDY_BACKUP_DIR   (OSBUDDY_BACKUP_DIR)
Keep per name: $OSBUDDY_BACKUP_KEEP newest   (OSBUDDY_BACKUP_KEEP)
Exit code: 0 fine, 4 no backups yet, 5 a damaged backup, 1 error, 2 usage error.
EOF
}


# =====================================================================
# Small helpers
# =====================================================================

# ---------------------------------------------------------------------
# backup_sha256 FILE
#   Prints the SHA-256 checksum of FILE.
#   Linux has sha256sum, macOS has shasum.
# ---------------------------------------------------------------------
backup_sha256() {
  if command -v sha256sum > /dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  else
    shasum -a 256 "$1" | awk '{ print $1 }'
  fi
}


# ---------------------------------------------------------------------
# backup_abs PATH
#   Prints the absolute path of an existing file or folder.
#   (We do not use "realpath", because old macOS does not have it.)
# ---------------------------------------------------------------------
backup_abs() {
  local path="$1"

  if [[ -d "$path" ]]; then
    (cd "$path" && pwd)
  else
    printf '%s/%s\n' "$(cd "$(dirname "$path")" && pwd)" "$(basename "$path")"
  fi
}


# ---------------------------------------------------------------------
# backup_name PATH
#   Prints a safe archive name for a folder: every character that is
#   not a letter, digit, ".", "_" or "-" becomes "_".
#   Examples: "/home/me/My Docs" -> "My_Docs",   "/" -> "root"
# ---------------------------------------------------------------------
backup_name() {
  local name
  name="$(basename "$1")"

  if [[ "$name" == / || -z "$name" ]]; then
    name=root
  fi
  echo "${name//[^A-Za-z0-9._-]/_}"
}


# ---------------------------------------------------------------------
# backup_kb FILE
#   Prints the size of FILE in KB (du works the same on Linux and macOS).
# ---------------------------------------------------------------------
backup_kb() {
  du -k "$1" | awk '{ print $1 }'
}


# ---------------------------------------------------------------------
# backup_mtime FILE
#   Prints the last change time of FILE in seconds since 1970.
#   GNU stat (Linux) and BSD stat (macOS) take different options.
# ---------------------------------------------------------------------
backup_mtime() {
  stat -c %Y "$1" 2> /dev/null || stat -f %m "$1"
}


# ---------------------------------------------------------------------
# backup_date SECONDS
#   Prints a time (seconds since 1970) as "2026-11-13 11:30".
#   BSD date uses -r, GNU date uses -d @.
# ---------------------------------------------------------------------
backup_date() {
  date -r "$1" '+%Y-%m-%d %H:%M' 2> /dev/null || date -d "@$1" '+%Y-%m-%d %H:%M'
}


# ---------------------------------------------------------------------
# backup_files
#   Prints every archive in the backup folder, oldest first.
#   (The date is part of the name, so sorting by name sorts by date.)
# ---------------------------------------------------------------------
backup_files() {
  if [[ -d "$OSBUDDY_BACKUP_DIR" ]]; then
    find "$OSBUDDY_BACKUP_DIR" -maxdepth 1 -type f -name '*-[0-9]*-[0-9]*.tar.gz' | sort
  fi
}


# =====================================================================
# backup create PATH
# =====================================================================

# ---------------------------------------------------------------------
# backup_remove_old NAME
#   Keeps only the newest OSBUDDY_BACKUP_KEEP archives called NAME and
#   deletes the older ones. Prints how many were deleted.
# ---------------------------------------------------------------------
backup_remove_old() {
  local name="$1"
  local -a archives=()
  local extra i

  # All archives with this name, oldest first.
  mapfile -t archives < <(backup_files | grep "/$name-[0-9]\{8\}-[0-9]\{6\}\.tar\.gz$")

  extra=$(( ${#archives[@]} - OSBUDDY_BACKUP_KEEP ))
  if (( extra < 0 )); then
    extra=0
  fi

  # The oldest ones come first in the list, so delete the first "extra".
  for (( i = 0; i < extra; i++ )); do
    rm -f "${archives[i]}" "${archives[i]}.sha256"
  done
  echo "$extra"
}


# ---------------------------------------------------------------------
# backup_create PATH
#   Archives PATH into the backup folder and saves its checksum.
# ---------------------------------------------------------------------
backup_create() {
  local target="$1"
  local target_abs parent base name stamp archive partial
  local backup_dir_abs start seconds_taken size_kb entries removed
  local -a exclude=()

  # 1. Check the input.
  if [[ -z "$target" ]]; then
    ui_error "backup create needs a PATH"
    return 2
  fi
  if [[ ! -e "$target" ]]; then
    ui_error "not found: $target"
    return 1
  fi
  if [[ ! -r "$target" ]]; then
    ui_error "cannot read: $target"
    return 1
  fi

  target_abs="$(backup_abs "$target")"
  if [[ "$target_abs" == / ]]; then
    ui_error "backing up / as a whole is not supported; choose a folder"
    return 1
  fi

  # 2. Work out the names.
  parent="$(dirname "$target_abs")"
  base="$(basename "$target_abs")"
  name="$(backup_name "$target_abs")"
  stamp="$(date '+%Y%m%d-%H%M%S')"
  archive="$OSBUDDY_BACKUP_DIR/$name-$stamp.tar.gz"

  report_title "Backup: $target_abs"
  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    report_item "Would write" "$archive"
    admin_dry_run
    return 0
  fi

  if ! mkdir -p "$OSBUDDY_BACKUP_DIR"; then
    ui_error "cannot create $OSBUDDY_BACKUP_DIR"
    return 1
  fi

  # The name has the time to the second. Never replace an existing backup.
  if [[ -e "$archive" ]]; then
    ui_error "a backup of $name was already made this second; try again in a moment"
    return 1
  fi

  # Never put the backup folder inside its own backup.
  backup_dir_abs="$(backup_abs "$OSBUDDY_BACKUP_DIR")"
  if [[ "$backup_dir_abs/" == "$target_abs"/* ]]; then
    exclude=(--exclude="$base/${backup_dir_abs#"$target_abs"/}")
  fi

  # 3. Write the archive under a temporary name, then rename it. So a
  #    crash never leaves a half-written file that looks like a backup.
  partial="$archive.partial"
  start=$SECONDS
  if ! tar -czf "$partial" "${exclude[@]}" -C "$parent" "$base" 2> "$partial.err"; then
    ui_error "tar failed: $(head -n 3 "$partial.err")"
    rm -f "$partial" "$partial.err"
    return 1
  fi
  rm -f "$partial.err"
  mv "$partial" "$archive"

  # 4. Save the checksum, in the same format as "sha256sum".
  printf '%s  %s\n' "$(backup_sha256 "$archive")" "$(basename "$archive")" > "$archive.sha256"

  seconds_taken=$(( SECONDS - start ))
  size_kb="$(backup_kb "$archive")"
  entries="$(tar -tzf "$archive" | grep -c .)"

  # 5. Rotation: delete the oldest archives of this name.
  removed="$(backup_remove_old "$name")"

  # 6. Show the result.
  report_section "Result"
  {
    printf 'Archive\tSize\tEntries\tTook\n'
    printf '%s\t%s\t%s\t%ss\n' "$(basename "$archive")" "$(human_kb "$size_kb")" "$entries" "$seconds_taken"
  } | report_table
  report_message ok "backup written and checksum saved"
  if (( removed > 0 )); then
    report_message info "removed $removed old backup(s) of $name (keeping $OSBUDDY_BACKUP_KEEP)"
  fi
  return 0
}


# =====================================================================
# backup list
# =====================================================================

# ---------------------------------------------------------------------
# backup_list
#   Prints every backup with its date, age, size and checksum state,
#   then the schedules.
# ---------------------------------------------------------------------
backup_list() {
  local now archive modified size_kb checksum
  local count=0 total_kb=0 newest=0
  local rows=""

  now="$(date +%s)"
  while IFS= read -r archive; do
    if [[ -z "$archive" ]]; then
      continue
    fi
    modified="$(backup_mtime "$archive")"
    size_kb="$(backup_kb "$archive")"
    if [[ -f "$archive.sha256" ]]; then
      checksum="saved"
    else
      checksum="missing"
    fi

    rows+="$(basename "$archive")"$'\t'"$(backup_date "$modified")"$'\t'
    rows+="$(human_age $(( now - modified )))"$'\t'"$(human_kb "$size_kb")"$'\t'"$checksum"$'\n'

    count=$(( count + 1 ))
    total_kb=$(( total_kb + size_kb ))
    if (( modified > newest )); then
      newest=$modified
    fi
  done < <(backup_files)

  report_title "Backups"
  report_item "Folder" "$OSBUDDY_BACKUP_DIR"
  report_item "Keep" "$OSBUDDY_BACKUP_KEEP newest per name"

  report_section "Archives"
  if (( count > 0 )); then
    printf 'Archive\tCreated\tAge\tSize\tChecksum\n%s' "$rows" | report_table
  else
    report_message info "the folder has no backups"
  fi

  report_section "Schedules"
  backup_schedules_table

  report_section "Status"
  if (( count == 0 )); then
    report_alert warn "no backups yet. Try: os-buddy backup create ~/Documents"
  else
    report_message ok "$count backup(s), $(human_kb "$total_kb") in total, newest $(human_age $(( now - newest ))) ago"
  fi
  return "$REPORT_STATUS"
}


# =====================================================================
# backup verify [FILE]
# =====================================================================

# ---------------------------------------------------------------------
# backup_check ARCHIVE
#   Checks one archive and prints the result:
#     ok       the archive can be read and its checksum matches
#     damaged  the archive cannot be read, or the checksum differs
#     unsure   the archive can be read, but there is no checksum file
#   Without a checksum, damage can be missed (some tar versions ignore
#   junk at the end of a file), so that is "unsure", not "ok".
# ---------------------------------------------------------------------
backup_check() {
  local archive="$1"
  local saved_sum

  saved_sum="$(awk '{ print $1 }' "$archive.sha256" 2> /dev/null)"

  if ! tar -tzf "$archive" > /dev/null 2>&1; then
    echo damaged
  elif [[ -z "$saved_sum" ]]; then
    echo unsure
  elif [[ "$saved_sum" != "$(backup_sha256 "$archive")" ]]; then
    echo damaged
  else
    echo ok
  fi
}


# ---------------------------------------------------------------------
# backup_verify [FILE]
#   Checks one backup, or all of them, and prints a table.
# ---------------------------------------------------------------------
backup_verify() {
  local target="${1:-}"
  local archive result name rows=""
  local -a archives=() damaged=() unsure=()

  # 1. Which archives to check.
  if [[ -n "$target" ]]; then
    if [[ ! -f "$target" ]]; then
      target="$OSBUDDY_BACKUP_DIR/$target"     # a bare name in the backup folder
    fi
    if [[ ! -f "$target" ]]; then
      ui_error "no such backup: $1"
      return 1
    fi
    archives=("$target")
  else
    mapfile -t archives < <(backup_files)
  fi

  report_title "Verify backups"
  if (( ${#archives[@]} == 0 )); then
    report_alert warn "no backups to verify"
    return "$REPORT_STATUS"
  fi

  # 2. Check each one.
  for archive in "${archives[@]}"; do
    name="$(basename "$archive")"
    result="$(backup_check "$archive")"
    case "$result" in
      ok)
        rows+="$name"$'\t'"OK"$'\n'
        ;;
      unsure)
        rows+="$name"$'\t'"UNSURE (no checksum file)"$'\n'
        unsure+=("$name")
        ;;
      damaged)
        rows+="$name"$'\t'"DAMAGED"$'\n'
        damaged+=("$name")
        ;;
    esac
  done
  printf 'Archive\tStatus\n%s' "$rows" | report_table

  # 3. Alerts and the summary.
  for name in "${damaged[@]}"; do
    report_alert crit "$name is damaged: do not rely on it"
  done
  for name in "${unsure[@]}"; do
    report_alert warn "$name has no checksum file, so damage cannot be ruled out"
  done
  if (( REPORT_STATUS == STATUS_OK )); then
    report_message ok "all ${#archives[@]} backup(s) are intact"
  fi
  return "$REPORT_STATUS"
}


# =====================================================================
# backup restore FILE [DEST]
# =====================================================================

# ---------------------------------------------------------------------
# backup_restore FILE [DEST]
#   Unpacks a backup into DEST. DEST must be a new or empty folder, so
#   nothing is ever overwritten. A damaged backup is never restored.
# ---------------------------------------------------------------------
backup_restore() {
  local archive="${1:-}"
  local destination="${2:-}"

  # 1. Check the input.
  if [[ -z "$archive" ]]; then
    ui_error "backup restore needs a FILE (see: os-buddy backup list)"
    return 2
  fi
  if [[ ! -f "$archive" ]]; then
    archive="$OSBUDDY_BACKUP_DIR/$archive"     # a bare name in the backup folder
  fi
  if [[ ! -f "$archive" ]]; then
    ui_error "no such backup: $1"
    return 1
  fi
  if [[ -z "$destination" ]]; then
    destination="./restore-$(date '+%Y%m%d-%H%M%S')"
  fi

  # 2. Never unpack over existing files.
  if [[ -e "$destination" && ! -d "$destination" ]]; then
    ui_error "$destination exists and is not a folder"
    return 1
  fi
  if [[ -d "$destination" && -n "$(ls -A "$destination")" ]]; then
    ui_error "$destination is not empty; choose a new folder so nothing is overwritten"
    return 1
  fi

  report_title "Restore $(basename "$archive")"

  # 3. Never restore a damaged backup.
  if ! backup_verify "$archive" > /dev/null; then
    ui_error "the backup is damaged; restore stopped"
    return "$STATUS_CRIT"
  fi

  # 4. Unpack (after asking).
  report_item "Into" "$destination"
  if [[ "$ADMIN_DRY_RUN" != 1 ]]; then
    if ! mkdir -p "$destination"; then
      ui_error "cannot create $destination"
      return 1
    fi
  fi
  if ! admin_exec "Unpack $(basename "$archive")" tar -xzf "$archive" -C "$destination"; then
    rmdir "$destination" 2> /dev/null      # remove the folder again if it is still empty
    return 1
  fi
  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    return 0
  fi
  report_message ok "restored into $destination"
}


# =====================================================================
# backup schedule / unschedule (cron)
# =====================================================================

# ---------------------------------------------------------------------
# backup_cron_tag PATH
#   Prints the comment that ends our cron line for PATH. It marks the
#   line as ours, so we can find it again later.
# ---------------------------------------------------------------------
backup_cron_tag() {
  printf '%s %q' "$BACKUP_CRON_MARK" "$1"
}


# ---------------------------------------------------------------------
# backup_cron_line PATH WHEN [HH:MM]
#   Prints the crontab line that backs up PATH. WHEN is hourly, daily
#   or weekly. Returns 2 when WHEN or the time is not valid.
#
#   A crontab line has five time fields:  minute hour day month weekday
#     hourly at :15        ->  15 * * * *
#     daily at 03:15       ->  15 3 * * *
#     weekly (Sun) 03:15   ->  15 3 * * 0
# ---------------------------------------------------------------------
backup_cron_line() {
  local target="$1"
  local when="$2"
  local at="${3:-02:00}"
  local hour minute schedule program

  if [[ ! "$at" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]]; then
    ui_error "time must be HH:MM, e.g. 02:30"
    return 2
  fi
  # "10#" reads "08" as decimal 8 (a leading 0 would otherwise mean octal).
  hour=$(( 10#${BASH_REMATCH[1]} ))
  minute=$(( 10#${BASH_REMATCH[2]} ))

  case "$when" in
    hourly) schedule="$minute * * * *" ;;
    daily)  schedule="$minute $hour * * *" ;;
    weekly) schedule="$minute $hour * * 0" ;;
    *)      ui_error "when must be hourly, daily or weekly"; return 2 ;;
  esac

  # Use the full path of this Bash: cron has a short PATH, and on macOS
  # it would find the old Bash 3.2.
  program="${OSBUDDY_BIN:-$OSBUDDY_ROOT/bin/os-buddy}"

  # In a crontab a "%" starts a new line, so every % is escaped as \%.
  printf '%s %q %q backup create %q >> %q 2>&1 %s\n' \
    "$schedule" "$BASH" "$program" "$target" \
    "$OSBUDDY_BACKUP_DIR/backup.log" "$(backup_cron_tag "$target")" | sed 's/%/\\%/g'
}


# ---------------------------------------------------------------------
# backup_crontab_read
#   Prints the user's current crontab, or nothing when there is none.
# ---------------------------------------------------------------------
backup_crontab_read() {
  "$OSBUDDY_CRONTAB" -l 2> /dev/null || true
}


# ---------------------------------------------------------------------
# backup_schedule PATH WHEN [HH:MM]
#   Adds a cron line that backs up PATH regularly.
# ---------------------------------------------------------------------
backup_schedule() {
  local target="$1"
  local when="$2"
  local at="${3:-}"
  local target_abs line current new_crontab

  # 1. Check the input.
  if [[ -z "$target" || -z "$when" ]]; then
    ui_error "usage: backup schedule PATH hourly|daily|weekly [HH:MM]"
    return 2
  fi
  if [[ ! -e "$target" ]]; then
    ui_error "not found: $target"
    return 1
  fi
  if ! command -v "$OSBUDDY_CRONTAB" > /dev/null 2>&1; then
    ui_error "cron is not installed (no crontab command)"
    return 1
  fi

  # 2. Build the line, and refuse a second schedule for the same folder.
  target_abs="$(backup_abs "$target")"
  line="$(backup_cron_line "$target_abs" "$when" "${at:-02:00}")" || return $?
  current="$(backup_crontab_read)"
  if grep -qF "$(backup_cron_tag "$target_abs")" <<< "$current"; then
    ui_error "$target_abs is already scheduled; run: os-buddy backup unschedule $(printf '%q' "$target_abs")"
    return 1
  fi

  # 3. Show it and ask.
  report_title "Schedule backup"
  report_item "Folder" "$target_abs"
  report_item "When" "$when${at:+ at $at}"
  report_item "Log" "$OSBUDDY_BACKUP_DIR/backup.log"
  echo "  This line will be added to your crontab:"
  echo "    $line"
  if admin_dry_run; then
    return 0
  fi
  if ! admin_confirm "Add it?"; then
    report_message info "cancelled, nothing was changed"
    return 1
  fi

  # 4. Write the old crontab plus the new line.
  mkdir -p "$OSBUDDY_BACKUP_DIR"
  new_crontab="$line"
  if [[ -n "$current" ]]; then
    new_crontab="$current"$'\n'"$line"
  fi
  if ! echo "$new_crontab" | "$OSBUDDY_CRONTAB" -; then
    ui_error "crontab refused the change"
    return 1
  fi
  report_message ok "scheduled. Check later with: os-buddy backup list"
}


# ---------------------------------------------------------------------
# backup_unschedule PATH
#   Removes our cron line for PATH. Other cron lines are kept.
# ---------------------------------------------------------------------
backup_unschedule() {
  local target="$1"
  local target_abs tag current remaining

  if [[ -z "$target" ]]; then
    ui_error "usage: backup unschedule PATH"
    return 2
  fi

  # The folder may be gone already; then use the path as it was given.
  if [[ -e "$target" ]]; then
    target_abs="$(backup_abs "$target")"
  else
    target_abs="$target"
  fi

  tag="$(backup_cron_tag "$target_abs")"
  current="$(backup_crontab_read)"
  if ! grep -qF "$tag" <<< "$current"; then
    ui_error "no schedule found for $target_abs"
    return 1
  fi
  remaining="$(grep -vF "$tag" <<< "$current")"

  report_title "Remove backup schedule"
  report_item "Folder" "$target_abs"
  if admin_dry_run; then
    return 0
  fi
  if ! admin_confirm "Remove it?"; then
    report_message info "cancelled, nothing was changed"
    return 1
  fi

  if ! echo "$remaining" | grep -v '^$' | "$OSBUDDY_CRONTAB" -; then
    ui_error "crontab refused the change"
    return 1
  fi
  report_message ok "schedule removed (existing backups are kept)"
}


# ---------------------------------------------------------------------
# backup_schedules_table
#   Prints our cron lines as a table, with the time in words.
# ---------------------------------------------------------------------
backup_schedules_table() {
  local lines
  lines="$(backup_crontab_read | grep -F "$BACKUP_CRON_MARK")"

  if [[ -z "$lines" ]]; then
    report_message info "no schedules. Try: os-buddy backup schedule ~/Documents daily"
    return 0
  fi

  {
    printf 'When\tFolder\n'
    echo "$lines" | awk -v mark="$BACKUP_CRON_MARK" '{
      # Turn the cron time back into words (see backup_cron_line):
      #   $1 = minute, $2 = hour, $5 = weekday
      if ($2 == "*")      when = sprintf("hourly at :%02d", $1)
      else if ($5 == "0") when = sprintf("weekly (Sun) at %02d:%02d", $2, $1)
      else                when = sprintf("daily at %02d:%02d", $2, $1)

      # The folder is everything after our mark, without escape slashes.
      start = index($0, mark) + length(mark) + 1
      folder = substr($0, start)
      gsub(/\\/, "", folder)

      print when "\t" folder
    }'
  } | report_table
}


# ---------------------------------------------------------------------
# admin_cmd_backup ACTION ...
#   The "os-buddy backup" command.
# ---------------------------------------------------------------------
admin_cmd_backup() {
  local action="${1:-}"

  case "$action" in
    create)     backup_create "${2:-}" ;;
    list|"")    backup_list ;;
    verify)     backup_verify "${2:-}" ;;
    restore)    backup_restore "${2:-}" "${3:-}" ;;
    schedule)   backup_schedule "${2:-}" "${3:-}" "${4:-}" ;;
    unschedule) backup_unschedule "${2:-}" ;;
    -h|--help)  backup_usage ;;
    *)          admin_usage_error "unknown backup action: $action" backup_usage ;;
  esac
}
