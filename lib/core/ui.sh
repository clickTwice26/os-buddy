# =====================================================================
# lib/core/ui.sh
#
# Purpose:
#   Messages and questions for the human user.
#
# Rule:
#   Every message is written to stderr. stdout is kept for the final
#   answer only, so a script can capture it:  result="$(os-buddy "goal")"
# =====================================================================


# ---------------------------------------------------------------------
# Simple messages. Each one prints a short label and the text.
#   ui_info    normal progress
#   ui_success something finished well
#   ui_warn    a problem that does not stop the program
#   ui_error   a problem that stops the current task
# ---------------------------------------------------------------------
ui_info()    { printf '==> %s\n'      "$*" >&2; }
ui_success() { printf 'ok: %s\n'      "$*" >&2; }
ui_warn()    { printf 'warning: %s\n' "$*" >&2; }
ui_error()   { printf 'error: %s\n'   "$*" >&2; }


# ---------------------------------------------------------------------
# ui_debug TEXT
#   Prints extra detail, but only when --verbose is used.
# ---------------------------------------------------------------------
ui_debug() {
  if [[ "${OSBUDDY_VERBOSE:-0}" == 1 ]]; then
    printf 'debug: %s\n' "$*" >&2
  fi
}


# ---------------------------------------------------------------------
# ui_step KIND TEXT
#   Shows one action of the AI agent on one line, for example:
#       > run: df -h
#   Only the first line of a multi-line command is shown.
# ---------------------------------------------------------------------
ui_step() {
  local kind="$1"
  local text="$2"
  local first_line="${text%%$'\n'*}"
  printf '  > %s: %s\n' "$kind" "$first_line" >&2
}


# ---------------------------------------------------------------------
# ui_block
#   Reads text from stdin and prints it indented by four spaces.
#   Used to show a file preview or a diff before a change.
# ---------------------------------------------------------------------
ui_block() {
  sed 's/^/    /' >&2
}


# ---------------------------------------------------------------------
# ui_is_interactive
#   Returns 0 (true) when a human is at the keyboard, that is, when
#   both stdin and stderr are connected to a terminal.
# ---------------------------------------------------------------------
ui_is_interactive() {
  [[ -t 0 && -t 2 ]]
}


# ---------------------------------------------------------------------
# ui_confirm QUESTION
#   Asks a yes/no question. Pressing Enter alone means "no".
#   Returns: 0 = yes, 1 = no.
#   When no human is present, the answer is always "no".
# ---------------------------------------------------------------------
ui_confirm() {
  local question="$1"
  local answer

  if ! ui_is_interactive; then
    return 1
  fi

  printf '%s [y/N] ' "$question" >&2
  if ! read -r answer; then          # Ctrl-D counts as "no"
    echo >&2
    return 1
  fi

  case "$answer" in
    y|Y|yes|Yes|YES) return 0 ;;
    *)               return 1 ;;
  esac
}


# ---------------------------------------------------------------------
# ui_approve ACTION REASON RISK ALWAYS_KEY
#   Asks the user to approve one action of the AI agent.
#     ACTION      what will be done (for example the command)
#     REASON      the AI's own explanation (may be empty)
#     RISK        why the safety policy asks (may be empty)
#     ALWAYS_KEY  what an "always" answer would allow for the rest of
#                 the chat; when empty, "always" is not offered
#   Returns: 0 = yes, 1 = no, 3 = always.
#   When no human is present, the answer is always "no".
# ---------------------------------------------------------------------
ui_approve() {
  local action="$1"
  local reason="$2"
  local risk="$3"
  local always_key="$4"
  local options="[y] yes  [n] no"
  local answer

  if ! ui_is_interactive; then
    return 1
  fi
  if [[ -n "$always_key" ]]; then
    options="$options  [a] always allow '$always_key' in this chat"
  fi

  printf '\nApproval needed:\n' >&2
  printf '    action: %s\n' "$action" >&2
  if [[ -n "$reason" ]]; then printf '    reason: %s\n' "$reason" >&2; fi
  if [[ -n "$risk" ]];   then printf '    risk:   %s\n' "$risk"   >&2; fi

  # Ask again until the answer is one we understand.
  while true; do
    printf '  %s > ' "$options" >&2
    if ! read -r answer; then        # Ctrl-D counts as "no"
      echo >&2
      return 1
    fi
    case "$answer" in
      y|Y|yes|Yes|YES)  return 0 ;;
      ""|n|N|no|No|NO)  return 1 ;;
      a|A)              if [[ -n "$always_key" ]]; then return 3; fi ;;
    esac
  done
}


# ---------------------------------------------------------------------
# ui_ask QUESTION
#   Asks a free-text question and prints the answer to stdout.
#   Returns 1 when nothing could be read.
# ---------------------------------------------------------------------
ui_ask() {
  local question="$1"
  local answer

  printf '? %s\n> ' "$question" >&2
  read -r answer || return 1
  printf '%s' "$answer"
}
