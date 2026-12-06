#!/usr/bin/env bash
# src/tools/common.sh: shared helpers for OS-Buddy low-level execution tools.
#
# Provides output capping, JSON error formatting, and a pluggable approval hook
# (without embedding safety policy rules). Compatible with Linux and macOS.

if [[ -n "${_OSBUDDY_SRC_TOOLS_COMMON_LOADED:-}" ]]; then
  return 0
fi
_OSBUDDY_SRC_TOOLS_COMMON_LOADED=1

: "${TOOLS_OUTPUT_CAP:=16000}"
: "${TOOLS_AUTO_APPROVE:=0}"
: "${TOOLS_APPROVAL_HOOK:=}"

tools_has_jq() {
  command -v jq >/dev/null 2>&1
}

tools_is_interactive() {
  [[ -t 0 && -t 2 ]]
}

# Escape a plain string for JSON when jq is unavailable.
tools_json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '"%s"' "$s"
}

# Write {"error": "..."} to $2.
tools_error() {
  local msg="$1" out="$2"
  if tools_has_jq; then
    jq -n --arg e "$msg" '{error: $e}' > "$out"
  else
    printf '{"error":%s}\n' "$(tools_json_escape "$msg")" > "$out"
  fi
}

# Cap a file in-place to TOOLS_OUTPUT_CAP bytes, preserving head and tail.
tools_truncate_file() {
  local file="$1" size half
  [[ -f "$file" ]] || return 0
  size="$(wc -c < "$file" | tr -d ' ')"
  (( size > TOOLS_OUTPUT_CAP )) || return 0
  half=$(( TOOLS_OUTPUT_CAP / 2 ))
  {
    head -c "$half" "$file"
    printf '\n...[truncated %d bytes]...\n' $(( size - TOOLS_OUTPUT_CAP ))
    tail -c "$half" "$file"
  } > "$file.cut" && mv "$file.cut" "$file"
}

# Check approval before a state-changing tool operation.
#   $1 label / description
#   $2 optional explicit approval flag (1 = approved, 0 = check hook/prompt)
# Returns 0 if approved, 1 if denied, 2 if blocked by hook.
tools_check_approval() {
  local label="$1" approved="${2:-0}" answer
  [[ "$approved" == 1 || "${TOOLS_AUTO_APPROVE:-0}" == 1 ]] && return 0

  if [[ -n "${TOOLS_APPROVAL_HOOK:-}" ]] && declare -F "$TOOLS_APPROVAL_HOOK" >/dev/null 2>&1; then
    "$TOOLS_APPROVAL_HOOK" "$label"
    return $?
  fi

  if ! tools_is_interactive; then
    return 1
  fi

  printf 'Allow: %s? [y/N] ' "$label" >&2
  read -r answer || { echo >&2; return 1; }
  case "$answer" in
    y|Y|yes|Yes|YES) return 0 ;;
    *)               return 1 ;;
  esac
}
