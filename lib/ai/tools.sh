# =====================================================================
# lib/ai/tools.sh
#
# Purpose:
#   The tools: the actions the AI model can take (its actuators) and
#   the results it gets back (its sensors). The tools are declared for
#   the model in share/tools.json.
#
#     run_command     run a shell command
#     read_file       read part of a file
#     write_file      create or replace a file
#     edit_file       replace one exact piece of text in a file
#     ask_user        ask the human a question
#     system_report   run one read-only admin report (status, disk, ...)
#
# How one tool call runs:
#   1. tools_dispatch   picks the tool_* function by the tool's name
#   2. tools_gate       asks the safety policy and, if needed, the human;
#                       on "no" it writes an error result
#   3. tool_*           does the work
#
#   Every tool reads its arguments from a JSON file and writes its
#   result as a JSON object to another file.
# =====================================================================

OSBUDDY_OUTPUT_CAP=16000      # at most this many bytes of output go back to the model

# Programs the user allowed with "always" ([a]) in this chat.
# Example: TOOLS_ALWAYS[mkdir]=1
declare -gA TOOLS_ALWAYS=()


# =====================================================================
# Helpers
# =====================================================================

# ---------------------------------------------------------------------
# tools_arg ARGS_FILE KEY
#   Prints one field of the tool's JSON arguments, or "" when missing.
# ---------------------------------------------------------------------
tools_arg() {
  jq -r --arg key "$2" '.[$key] // ""' "$1"
}


# ---------------------------------------------------------------------
# tools_error MESSAGE RESULT_FILE
#   Writes an error result:  {"error": "MESSAGE"}
# ---------------------------------------------------------------------
tools_error() {
  jq -n --arg message "$1" '{error: $message}' > "$2"
}


# ---------------------------------------------------------------------
# tools_truncate_file FILE
#   Keeps big output small, so it does not cost too much to send:
#   the first half + a "[truncated]" marker + the last half.
#   FILE is changed in place.
# ---------------------------------------------------------------------
tools_truncate_file() {
  local file="$1"
  local size half

  size=$(wc -c < "$file")
  if (( size <= OSBUDDY_OUTPUT_CAP )); then
    return 0
  fi

  half=$(( OSBUDDY_OUTPUT_CAP / 2 ))
  {
    head -c "$half" "$file"
    printf '\n...[truncated %d bytes]...\n' $(( size - OSBUDDY_OUTPUT_CAP ))
    tail -c "$half" "$file"
  } > "$file.cut"
  mv "$file.cut" "$file"
}


# =====================================================================
# Approval
# =====================================================================

# ---------------------------------------------------------------------
# tools_describe TOOL_NAME ARGS_FILE
#   Describes a tool call for the approval step. Sets five variables:
#     TOOL_DECISION  allow, ask or block (from the safety policy)
#     TOOL_LABEL     what the human sees, e.g. the command
#     TOOL_KEY       what "always allow" would cover (empty: not offered)
#     TOOL_REASON    the model's own reason for the call
#     TOOL_RISK      why the policy asks
#   This is the ONE place where these rules are written down.
# ---------------------------------------------------------------------
tools_describe() {
  local name="$1"
  local args_file="$2"
  local command_line path

  TOOL_DECISION=allow
  TOOL_LABEL="$name"
  TOOL_KEY=""
  TOOL_RISK=""
  TOOL_REASON="$(tools_arg "$args_file" reason)"

  case "$name" in
    run_command)
      command_line="$(tools_arg "$args_file" command)"
      TOOL_DECISION="$(policy_check_command "$command_line")"
      TOOL_LABEL="$command_line"
      TOOL_RISK="$(policy_explain "$command_line")"
      if policy_can_always "$command_line"; then
        TOOL_KEY="$(policy_program "$command_line")"
      fi
      ;;

    read_file)
      path="$(tools_arg "$args_file" path)"
      TOOL_DECISION="$(policy_check_read "$path")"
      TOOL_LABEL="read $path"
      TOOL_RISK="it is a private file (keys, passwords or .env); its content would be sent to Gemini"
      ;;

    write_file)
      path="$(tools_arg "$args_file" path)"
      TOOL_DECISION=ask                       # changing a file always asks
      TOOL_LABEL="write $path"
      TOOL_KEY="changes to $path"
      TOOL_RISK="writing replaces the whole file"
      ;;

    edit_file)
      path="$(tools_arg "$args_file" path)"
      TOOL_DECISION=ask                       # changing a file always asks
      TOOL_LABEL="edit $path"
      TOOL_KEY="changes to $path"
      TOOL_RISK="editing changes the file"
      ;;

    # ask_user and system_report change nothing: always allowed.
  esac
}


# ---------------------------------------------------------------------
# tools_approve DECISION LABEL KEY REASON RISK
#   Decides whether an action may go ahead.
#     DECISION  allow, ask or block (from the safety policy)
#     LABEL     what to show the human
#     KEY       what "always allow" would cover (empty: not offered)
#     REASON    the model's reason       RISK  why the policy asks
#   Returns: 0 = go ahead, 1 = denied, 2 = blocked.
# ---------------------------------------------------------------------
tools_approve() {
  local decision="$1"
  local label="$2"
  local key="${3:-}"
  local reason="${4:-}"
  local risk="${5:-it may change something}"
  local answer

  if [[ "$decision" == allow ]]; then
    return 0
  fi
  if [[ "$decision" == block ]]; then
    ui_error "BLOCKED by policy: $label"
    return 2
  fi

  # From here on the decision is "ask".
  if [[ -n "$key" && -n "${TOOLS_ALWAYS[$key]:-}" ]]; then
    ui_step auto "$label"            # the user said "always" earlier
    return 0
  fi
  if [[ "$OSBUDDY_YES" == 1 ]]; then
    ui_info "auto-approved (--yes): $label"
    return 0
  fi

  ui_approve "$label" "$reason" "$risk" "$key"
  answer=$?
  if (( answer == 3 )); then         # "always": remember it for this chat
    TOOLS_ALWAYS[$key]=1
    return 0
  fi
  return "$answer"
}


# ---------------------------------------------------------------------
# tools_gate TOOL_NAME ARGS_FILE RESULT_FILE
#   The approval step at the start of each tool that may change
#   something. On "no" it writes the error result for the model and
#   returns 1, so a tool simply does:  tools_gate ... || return
# ---------------------------------------------------------------------
tools_gate() {
  local name="$1"
  local args_file="$2"
  local result_file="$3"

  tools_describe "$name" "$args_file"
  tools_approve "$TOOL_DECISION" "$TOOL_LABEL" "$TOOL_KEY" "$TOOL_REASON" "$TOOL_RISK"
  case $? in
    0) return 0 ;;
    2) tools_error "blocked by safety policy; do not try to work around it" "$result_file" ;;
    *) tools_error "denied by the user" "$result_file" ;;
  esac
  return 1
}


# ---------------------------------------------------------------------
# tools_dispatch TOOL_NAME ARGS_FILE RESULT_FILE
#   Runs one tool call by calling the function tool_TOOL_NAME.
# ---------------------------------------------------------------------
tools_dispatch() {
  local name="$1"
  local args_file="$2"
  local result_file="$3"

  case "$name" in
    run_command|read_file|write_file|edit_file|ask_user|system_report)
      "tool_$name" "$args_file" "$result_file"
      ;;
    *)
      tools_error "unknown tool: $name" "$result_file"
      ;;
  esac
}


# =====================================================================
# The tools
# =====================================================================

# ---------------------------------------------------------------------
# tool_run_command   arguments: command, timeout_seconds
#   Runs a shell command and returns its exit code, stdout and stderr.
# ---------------------------------------------------------------------
tool_run_command() {
  local args_file="$1"
  local result_file="$2"
  local command_line timeout work_dir command_pid watcher_pid exit_code
  local timed_out=false

  command_line="$(tools_arg "$args_file" command)"
  timeout="$(tools_arg "$args_file" timeout_seconds)"
  if [[ ! "$timeout" =~ ^[0-9]+$ ]]; then
    timeout=120
  fi
  if [[ -z "$command_line" ]]; then
    tools_error "command is empty" "$result_file"
    return
  fi

  tools_gate run_command "$args_file" "$result_file" || return
  ui_step run "$command_line"

  work_dir="$(mktemp -d)"

  # Start the command in the background. "env -u" removes the API key,
  # so it never reaches the commands the AI runs.
  env -u GEMINI_API_KEY bash -c "$command_line" \
    < /dev/null > "$work_dir/stdout" 2> "$work_dir/stderr" &
  command_pid=$!

  # A timeout without the GNU "timeout" program (macOS lacks it):
  # a second background job sleeps, then stops the command. Its own
  # output goes to /dev/null so it never holds our stdout open.
  (
    sleep "$timeout"
    touch "$work_dir/timed_out"
    pkill -TERM -P "$command_pid"     # the command's children
    kill -TERM "$command_pid"         # the command itself
  ) > /dev/null 2>&1 &
  watcher_pid=$!

  wait "$command_pid"
  exit_code=$?

  # The command has finished: stop the watcher and its sleep.
  pkill -P "$watcher_pid" 2> /dev/null
  kill "$watcher_pid" 2> /dev/null
  wait "$watcher_pid" 2> /dev/null

  if [[ -e "$work_dir/timed_out" ]]; then
    timed_out=true
  fi

  tools_truncate_file "$work_dir/stdout"
  tools_truncate_file "$work_dir/stderr"
  jq -n \
    --rawfile stdout "$work_dir/stdout" \
    --rawfile stderr "$work_dir/stderr" \
    --argjson exit_code "$exit_code" \
    --argjson timed_out "$timed_out" \
    '{exit_code: $exit_code, timed_out: $timed_out, stdout: $stdout, stderr: $stderr}' > "$result_file"
  rm -rf "$work_dir"
}


# ---------------------------------------------------------------------
# tool_read_file   arguments: path, offset (first line), limit (lines)
#   Returns the lines with line numbers, and the total number of lines.
# ---------------------------------------------------------------------
tool_read_file() {
  local args_file="$1"
  local result_file="$2"
  local path offset limit last_line content_file

  path="$(tools_arg "$args_file" path)"
  offset="$(tools_arg "$args_file" offset)"
  limit="$(tools_arg "$args_file" limit)"
  offset="${offset:-1}"
  limit="${limit:-400}"

  if [[ ! "$offset" =~ ^[0-9]+$ || ! "$limit" =~ ^[0-9]+$ ]]; then
    tools_error "offset and limit must be numbers" "$result_file"
    return
  fi
  if [[ ! -f "$path" ]]; then
    tools_error "not a file: $path" "$result_file"
    return
  fi
  if [[ ! -r "$path" ]]; then
    tools_error "permission denied: $path" "$result_file"
    return
  fi

  tools_gate read_file "$args_file" "$result_file" || return
  ui_step read "$path"

  # Number each line, so the model can refer to lines.
  content_file="$(mktemp)"
  last_line=$(( offset + limit - 1 ))
  awk -v first="$offset" -v last="$last_line" \
    'NR >= first && NR <= last { printf "%6d  %s\n", NR, $0 }' "$path" > "$content_file"
  tools_truncate_file "$content_file"

  jq -n \
    --rawfile content "$content_file" \
    --argjson total "$(wc -l < "$path")" \
    '{content: $content, total_lines: $total}' > "$result_file"
  rm -f "$content_file"
}


# ---------------------------------------------------------------------
# tool_write_file   arguments: path, content
#   Creates or replaces a file. Shows a preview and always asks first.
# ---------------------------------------------------------------------
tool_write_file() {
  local args_file="$1"
  local result_file="$2"
  local path characters

  path="$(tools_arg "$args_file" path)"
  if [[ -z "$path" ]]; then
    tools_error "path is empty" "$result_file"
    return
  fi

  characters="$(jq -r '.content // "" | length' "$args_file")"
  ui_info "write $path ($characters chars). Preview:"
  tools_arg "$args_file" content | head -n 20 | ui_block

  tools_gate write_file "$args_file" "$result_file" || return

  # "jq -j" prints the text exactly, without adding a newline.
  if jq -j '.content // ""' "$args_file" > "$path" 2> /dev/null; then
    jq -n --arg path "$path" '{ok: true, path: $path}' > "$result_file"
  else
    tools_error "cannot write $path (permission or missing folder)" "$result_file"
  fi
}


# ---------------------------------------------------------------------
# tool_edit_file   arguments: path, old_text, new_text
#   Replaces old_text with new_text. old_text must appear exactly once.
#   Shows the difference (diff) and always asks first.
# ---------------------------------------------------------------------
tool_edit_file() {
  local args_file="$1"
  local result_file="$2"
  local path count new_file

  path="$(tools_arg "$args_file" path)"
  if [[ ! -f "$path" ]]; then
    tools_error "not a file: $path" "$result_file"
    return
  fi

  # Count how often old_text appears. jq's split() matches exact text
  # (not a regular expression): N matches give N + 1 pieces.
  count="$(jq -R -s --slurpfile args "$args_file" '
      ($args[0].old_text // "") as $old
      | if $old == "" then 0 else (split($old) | length - 1) end' "$path" 2> /dev/null)"

  if [[ -z "$count" ]]; then
    tools_error "cannot read $path as text" "$result_file"
    return
  fi
  if [[ "$count" == 0 ]]; then
    tools_error "old_text not found in $path" "$result_file"
    return
  fi
  if [[ "$count" != 1 ]]; then
    tools_error "old_text matches $count times; add more context to make it unique" "$result_file"
    return
  fi

  # There is exactly one match, so "split, then join with new_text"
  # replaces just that one.
  new_file="$(mktemp)"
  jq -R -s -j --slurpfile args "$args_file" \
    'split($args[0].old_text) | join($args[0].new_text // "")' "$path" > "$new_file"

  ui_info "edit $path:"
  diff -u "$path" "$new_file" | tail -n +3 | ui_block

  if tools_gate edit_file "$args_file" "$result_file"; then
    if cat "$new_file" > "$path"; then
      jq -n --arg path "$path" '{ok: true, path: $path}' > "$result_file"
    else
      tools_error "cannot write $path" "$result_file"
    fi
  fi
  rm -f "$new_file"
}


# ---------------------------------------------------------------------
# tool_ask_user   arguments: question
#   Asks the human a question and returns the answer.
# ---------------------------------------------------------------------
tool_ask_user() {
  local args_file="$1"
  local result_file="$2"
  local answer

  if ! ui_is_interactive; then
    tools_error "no human available (non-interactive run); decide on your own or stop" "$result_file"
    return
  fi

  answer="$(ui_ask "$(tools_arg "$args_file" question)")" || answer=""
  jq -n --arg answer "$answer" '{answer: $answer}' > "$result_file"
}


# ---------------------------------------------------------------------
# tool_system_report   arguments: report
#   Runs one admin report (status, health, disk, proc, users, backup)
#   and returns its text. Only these fixed names are accepted, and none
#   of them changes anything, so no approval is needed.
# ---------------------------------------------------------------------
tool_system_report() {
  local args_file="$1"
  local result_file="$2"
  local name text exit_code

  name="$(tools_arg "$args_file" report)"
  case "$name" in
    status|health|disk|proc|users|backup)
      ;;
    *)
      tools_error "unknown report '$name'; use status, health, disk, proc, users or backup" "$result_file"
      return
      ;;
  esac

  ui_step report "$name"

  # Run it in a subshell "( )", so its settings do not leak out.
  # No --yes and no --dry-run: a report must never change anything.
  text="$(
    ADMIN_YES=0
    ADMIN_DRY_RUN=0
    admin_run "$name" < /dev/null 2>&1
  )"
  exit_code=$?

  jq -n --arg report "$text" --argjson exit_code "$exit_code" \
    '{report: $report, exit_code: $exit_code, meaning: "0 fine, 4 warning, 5 critical"}' > "$result_file"
}
