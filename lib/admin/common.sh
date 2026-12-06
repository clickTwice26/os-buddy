# =====================================================================
# lib/admin/common.sh
#
# Purpose:
#   Shared code for the admin commands (os-buddy disk, health, ...).
#
#   Admin commands do not use the AI. They run fixed, safe checks and
#   print a plain-text report (see lib/core/report.sh), so they work
#   without an API key.
#
# How to add a command "foo":
#   Write a function admin_cmd_foo in a new file lib/admin/foo.sh and
#   add that file to lib/load.sh. admin_run finds it by its name.
#
# Flags that work for every admin command (anywhere on the line):
#   -y, --yes       approve every change without asking
#   -n, --dry-run   show the commands that would change something, run none
#
# Exit codes:
#   0 fine, 4 warning, 5 critical, 1 error, 2 usage error
# =====================================================================

ADMIN_YES=0
ADMIN_DRY_RUN=0


# ---------------------------------------------------------------------
# admin_is_command WORD
#   Returns 0 (true) when WORD is the name of an admin command, that is,
#   when a function called admin_cmd_WORD exists.
# ---------------------------------------------------------------------
admin_is_command() {
  local word="$1"
  [[ "$word" =~ ^[a-z]+$ ]] && declare -F "admin_cmd_$word" > /dev/null
}


# ---------------------------------------------------------------------
# admin_run NAME [ARGUMENTS...]
#   Runs one admin command, for example:  admin_run disk /home
#   The shared flags (--yes, --dry-run) are taken out here, so the
#   command itself never sees them.
# ---------------------------------------------------------------------
admin_run() {
  local name="$1"
  local argument
  local -a arguments=()
  shift

  for argument in "$@"; do
    case "$argument" in
      -y|--yes)     ADMIN_YES=1 ;;
      -n|--dry-run) ADMIN_DRY_RUN=1 ;;
      *)            arguments+=("$argument") ;;
    esac
  done

  REPORT_STATUS=$STATUS_OK
  "admin_cmd_$name" "${arguments[@]}"
}


# ---------------------------------------------------------------------
# admin_usage_error MESSAGE USAGE_FUNCTION
#   Prints an error and the command's help text. Returns 2.
# ---------------------------------------------------------------------
admin_usage_error() {
  local message="$1"
  local usage_function="$2"

  ui_error "$message"
  "$usage_function" >&2
  return 2
}


# ---------------------------------------------------------------------
# admin_confirm QUESTION
#   Asks before a change.
#   Returns 0 (yes) with --yes, 1 (no) when nobody is at the keyboard.
# ---------------------------------------------------------------------
admin_confirm() {
  if [[ "$ADMIN_YES" == 1 ]]; then
    return 0
  fi
  if ! ui_is_interactive; then
    ui_error "no terminal to ask in; add --yes to approve"
    return 1
  fi
  ui_confirm "$1"
}


# ---------------------------------------------------------------------
# admin_dry_run
#   Returns 0 (true) when --dry-run was given, and says so.
# ---------------------------------------------------------------------
admin_dry_run() {
  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    report_message info "dry run: nothing was changed"
    return 0
  fi
  return 1
}


# ---------------------------------------------------------------------
# admin_should_run DESCRIPTION COMMAND [ARGUMENTS...]
#   Shows what a change will do and the exact command, then decides
#   whether it may run.
#   Returns: 0 = run it now
#            1 = the user said no (or nobody was there to ask)
#            2 = dry run, do not run it
# ---------------------------------------------------------------------
admin_should_run() {
  local description="$1"
  shift

  printf '  %s\n' "$description"
  printf '    $ %s\n' "$(printf '%q ' "$@")"   # %q quotes each word safely

  if admin_dry_run; then
    return 2
  fi
  if ! admin_confirm "Run it?"; then
    report_message info "cancelled, nothing was changed"
    return 1
  fi
  return 0
}


# ---------------------------------------------------------------------
# admin_exec DESCRIPTION COMMAND [ARGUMENTS...]
#   Runs a command that changes the system, after showing it and asking
#   (see admin_should_run).
#   Returns: the command's exit code, 1 when not approved, 0 for a dry run.
# ---------------------------------------------------------------------
admin_exec() {
  local description="$1"
  shift

  admin_should_run "$description" "$@"
  case $? in
    0) "$@" ;;              # approved: run it and return its exit code
    2) return 0 ;;          # dry run: nothing to do
    *) return 1 ;;          # not approved
  esac
}
