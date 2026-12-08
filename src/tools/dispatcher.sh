#!/usr/bin/env bash
# src/tools/dispatcher.sh: entry module for OS-Buddy low-level execution tools.
#
# Usage (when sourced by the AI helper / agent):
#   source src/tools/dispatcher.sh
#   tools_dispatch TOOL_NAME ARGS_JSON_FILE OUT_JSON_FILE [APPROVED]

if [[ -z "${_OSBUDDY_SRC_TOOLS_DISPATCHER_LOADED:-}" ]]; then
  _OSBUDDY_SRC_TOOLS_DISPATCHER_LOADED=1

  _TOOLS_DISP_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/tools/common.sh
  source "$_TOOLS_DISP_DIR/common.sh"
  # shellcheck source=src/tools/cmd_tools.sh
  source "$_TOOLS_DISP_DIR/cmd_tools.sh"
  # shellcheck source=src/tools/file_tools.sh
  source "$_TOOLS_DISP_DIR/file_tools.sh"

  tools_list() {
    printf '%s\n' run_command read_file write_file edit_file ask_user system_report
  }

  tools_is_known() {
    case "${1:-}" in
      run_command|read_file|write_file|edit_file|ask_user|system_report) return 0 ;;
      *) return 1 ;;
    esac
  }

  # Dispatch a JSON tool call to the underlying low-level handler.
  #   $1 tool name (run_command|read_file|write_file|edit_file|ask_user|system_report)
  #   $2 path to JSON arguments file
  #   $3 path to JSON result output file
  #   $4 optional approved flag (0|1) for state-changing tools
  tools_dispatch() {
    local name="${1:-}" args="${2:-}" out="${3:-}" approved="${4:-0}"
    [[ -n "$out" ]] || return 1
    case "$name" in
      run_command)   tool_run_command "$args" "$out" "$approved" ;;
      read_file)     tool_read_file "$args" "$out" ;;
      write_file)    tool_write_file "$args" "$out" "$approved" ;;
      edit_file)     tool_edit_file "$args" "$out" "$approved" ;;
      ask_user)      tool_ask_user "$args" "$out" ;;
      system_report) tool_system_report "$args" "$out" ;;
      *)             tools_error "unknown tool: $name" "$out"; return 1 ;;
    esac
  }
fi
