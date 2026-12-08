#!/usr/bin/env bash
# src/tools/common.sh: shared helpers for OS-Buddy low-level execution tools.
#
# Provides output capping, JSON validation/error formatting, and a pluggable
# approval hook (without embedding safety policy rules). Compatible with
# Linux and macOS.

if [[ -n "${_OSBUDDY_SRC_TOOLS_COMMON_LOADED:-}" ]]; then
  return 0
fi
_OSBUDDY_SRC_TOOLS_COMMON_LOADED=1

: "${TOOLS_OUTPUT_CAP:=16000}"
: "${TOOLS_AUTO_APPROVE:=0}"
: "${TOOLS_APPROVAL_HOOK:=}"
: "${TOOLS_NON_INTERACTIVE:=0}"

if ! [[ "$TOOLS_OUTPUT_CAP" =~ ^[0-9]+$ ]] || (( TOOLS_OUTPUT_CAP < 256 )); then
  TOOLS_OUTPUT_CAP=16000
fi

tools_has_jq() {
  command -v jq >/dev/null 2>&1
}

tools_is_interactive() {
  [[ "${TOOLS_NON_INTERACTIVE:-0}" == 1 || "${OSBUDDY_NON_INTERACTIVE:-0}" == 1 ]] && return 1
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

# Validate jq availability and that $1 is a readable JSON object file.
# Writes structured error to $2 on failure.
tools_require_json() {
  local args="${1:-}" out="${2:-}"
  tools_has_jq || { tools_error "jq is required for JSON tool dispatch" "$out"; return 1; }
  [[ -n "$args" && -f "$args" && -r "$args" ]] || {
    tools_error "missing or unreadable arguments file" "$out"
    return 1
  }
  if ! jq -e 'type == "object"' "$args" >/dev/null 2>&1; then
    tools_error "invalid JSON arguments (expected JSON object)" "$out"
    return 1
  fi
  return 0
}

tools_json_str() {
  local args="$1" key="$2" def="${3:-}"
  jq -r --arg k "$key" --arg d "$def" 'if (.[$k] // null) == null then $d else (.[$k] | tostring) end' "$args"
}

tools_json_int() {
  local args="$1" key="$2" def="${3:-0}" val
  val="$(jq -r --arg k "$key" --arg d "$def" 'if (.[$k] // null) == null then $d else (.[$k] | tostring) end' "$args" 2>/dev/null || printf '%s' "$def")"
  [[ "$val" =~ ^-?[0-9]+$ ]] && printf '%s' "$val" || printf '%s' "$def"
}

tools_json_bool() {
  local args="$1" key="$2" def="${3:-false}" val
  val="$(jq -r --arg k "$key" --arg d "$def" 'if (.[$k] // null) == null then $d else (.[$k] | tostring) end' "$args" 2>/dev/null || printf '%s' "$def")"
  [[ "$val" == true || "$val" == 1 ]] && printf 'true' || printf 'false'
}

tools_result_ok() {
  local path="$1" out="$2"
  if tools_has_jq; then
    jq -n --arg p "$path" '{ok: true, path: $p}' > "$out"
  else
    printf '{"ok":true,"path":%s}\n' "$(tools_json_escape "$path")" > "$out"
  fi
}

# Temp-file/directory cleanup registry.
_TOOLS_TMP_PATHS=()
tools_register_tmp() {
  local p
  for p in "$@"; do
    [[ -n "$p" ]] && _TOOLS_TMP_PATHS+=("$p")
  done
}

tools_cleanup_all() {
  local p
  for p in ${_TOOLS_TMP_PATHS[@]+"${_TOOLS_TMP_PATHS[@]}"}; do
    [[ -n "$p" && "$p" != "/" ]] && rm -rf "$p" 2>/dev/null || true
  done
  _TOOLS_TMP_PATHS=()
}

# Cap a regular non-symlink file in-place to TOOLS_OUTPUT_CAP (or $2) bytes,
# preserving head and tail.
tools_truncate_file() {
  local file="$1" cap="${2:-$TOOLS_OUTPUT_CAP}" size half dir tmp
  [[ "$cap" =~ ^[0-9]+$ ]] && (( cap >= 256 )) || cap="$TOOLS_OUTPUT_CAP"
  [[ -f "$file" && ! -L "$file" ]] || return 0
  size="$(wc -c < "$file" | tr -d ' ')"
  [[ "$size" =~ ^[0-9]+$ ]] || return 0
  (( size > cap )) || return 0

  half=$(( cap / 2 ))
  dir="$(dirname "$file")"
  tmp="$(mktemp "$dir/.tools-cut.XXXXXX")" || return 1
  if {
    head -c "$half" "$file"
    printf '\n...[truncated %d bytes]...\n' $(( size - cap ))
    tail -c "$half" "$file"
  } > "$tmp" && mv "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# Check approval before a state-changing tool operation.
#   $1 label / description
#   $2 optional explicit approval flag (1 = approved, 0 = check hook/prompt)
# Returns 0 if approved, 1 if denied, 2 if blocked by hook.
tools_check_approval() {
  local label="$1" approved="${2:-0}" answer rc=0
  [[ "$approved" == 1 || "${TOOLS_AUTO_APPROVE:-0}" == 1 ]] && return 0

  if [[ -n "${TOOLS_APPROVAL_HOOK:-}" ]]; then
    declare -F "$TOOLS_APPROVAL_HOOK" >/dev/null 2>&1 || return 1
    "$TOOLS_APPROVAL_HOOK" "$label" || rc=$?
    case "$rc" in
      0) return 0 ;;
      2) return 2 ;;
      *) return 1 ;;
    esac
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
