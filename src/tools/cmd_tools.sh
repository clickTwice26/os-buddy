#!/usr/bin/env bash
# src/tools/cmd_tools.sh: low-level command execution, system report, and
# user prompt tools for OS-Buddy.
#
# Portable across Linux and macOS (no GNU timeout required).

if [[ -z "${_OSBUDDY_SRC_TOOLS_CMD_LOADED:-}" ]]; then
  _OSBUDDY_SRC_TOOLS_CMD_LOADED=1

  _TOOLS_CMD_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  _TOOLS_ADMIN_DIR="$(cd -P "$_TOOLS_CMD_DIR/../admin" && pwd)"
  # shellcheck source=src/tools/common.sh
  source "$_TOOLS_CMD_DIR/common.sh"

  # Direct low-level command runner (no JSON required).
  #   $1 command string
  #   $2 timeout_seconds (default 120)
  #   $3 stdout_out_file
  #   $4 stderr_out_file
  #   $5 timed_out_flag_file (created if command timed out)
  # Prints exit code to stdout? No: returns the command's exit code directly.
  tool_exec_command() {
    local cmd="$1" timeout="${2:-120}" stdout_file="$3" stderr_file="$4" timeout_marker="$5"
    local pid watcher code
    [[ "$timeout" =~ ^[0-9]+$ ]] && (( timeout > 0 )) || timeout=120

    # Strip sensitive API env vars so child commands never observe them.
    env -u GEMINI_API_KEY bash -c "$cmd" < /dev/null > "$stdout_file" 2> "$stderr_file" &
    pid=$!

    (
      sleep "$timeout"
      : > "$timeout_marker"
      pkill -TERM -P "$pid" 2>/dev/null || true
      kill -TERM "$pid" 2>/dev/null || true
    ) > /dev/null 2>&1 &
    watcher=$!

    wait "$pid"
    code=$?

    pkill -P "$watcher" 2>/dev/null || true
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true

    tools_truncate_file "$stdout_file"
    tools_truncate_file "$stderr_file"
    return "$code"
  }

  # JSON tool: run_command(command, timeout_seconds)
  #   $1 args JSON file   $2 out JSON file   $3 optional approved flag (0|1)
  tool_run_command() {
    local args="$1" out="$2" approved="${3:-0}" cmd timeout dir code=0 timed_out=false rc
    tools_has_jq || { tools_error "jq is required for JSON tool dispatch" "$out"; return 1; }

    cmd="$(jq -r '.command // ""' "$args")"
    timeout="$(jq -r '.timeout_seconds // 120' "$args")"
    [[ "$timeout" =~ ^[0-9]+$ ]] && (( timeout > 0 )) || timeout=120
    [[ -n "$cmd" ]] || { tools_error "command is empty" "$out"; return 1; }

    tools_check_approval "run_command: $cmd" "$approved"
    rc=$?
    if (( rc == 2 )); then
      tools_error "blocked by policy" "$out"
      return 2
    elif (( rc != 0 )); then
      tools_error "denied by the user" "$out"
      return 1
    fi

    dir="$(mktemp -d)"
    tool_exec_command "$cmd" "$timeout" "$dir/stdout" "$dir/stderr" "$dir/timed_out" || code=$?
    [[ -e "$dir/timed_out" ]] && timed_out=true

    jq -n \
      --rawfile o "$dir/stdout" \
      --rawfile e "$dir/stderr" \
      --argjson c "$code" \
      --argjson t "$timed_out" \
      '{exit_code: $c, timed_out: $t, stdout: $o, stderr: $e}' > "$out"
    rm -rf "$dir"
    return 0
  }

  # Direct low-level read-only admin report runner.
  #   $1 report name (status|health|disk|proc|users|backup)
  # Prints plain-text report to stdout; returns admin script exit code.
  tool_exec_system_report() {
    local name="${1:-}" script
    case "$name" in
      status|health|disk|proc|users|backup) ;;
      *) return 2 ;;
    esac
    script="$_TOOLS_ADMIN_DIR/$name.sh"
    [[ -f "$script" ]] || return 1
    NO_COLOR=1 ADMIN_YES=0 ADMIN_DRY_RUN=0 bash "$script" < /dev/null 2>&1
  }

  # JSON tool: system_report(report)
  tool_system_report() {
    local args="$1" out="$2" name text code=0
    tools_has_jq || { tools_error "jq is required for JSON tool dispatch" "$out"; return 1; }

    name="$(jq -r '.report // ""' "$args")"
    case "$name" in
      status|health|disk|proc|users|backup) ;;
      *) tools_error "unknown report '$name'; use status, health, disk, proc, users or backup" "$out"
         return 1 ;;
    esac

    text="$(tool_exec_system_report "$name")" || code=$?
    jq -n --arg t "$text" --argjson c "$code" \
      '{report: $t, exit_code: $c, meaning: "0 fine, 4 warning, 5 critical"}' > "$out"
    return 0
  }

  # Direct low-level interactive prompt helper.
  tool_exec_ask_user() {
    local question="$1" answer
    tools_is_interactive || return 1
    printf '? %s\n> ' "$question" >&2
    read -r answer || return 1
    printf '%s' "$answer"
  }

  # JSON tool: ask_user(question)
  tool_ask_user() {
    local args="$1" out="$2" question answer
    tools_has_jq || { tools_error "jq is required for JSON tool dispatch" "$out"; return 1; }

    if ! tools_is_interactive; then
      tools_error "no human available (non-interactive run); decide on your own or stop" "$out"
      return 1
    fi
    question="$(jq -r '.question // ""' "$args")"
    answer="$(tool_exec_ask_user "$question")" || answer=""
    jq -n --arg a "$answer" '{answer: $a}' > "$out"
    return 0
  }
fi
