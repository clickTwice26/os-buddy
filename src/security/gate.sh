# =====================================================================
# src/security/gate.sh
#
# Purpose:
#   Unified security middleware between an AI tool dispatcher (such as
#   src/tools/dispatcher.sh) and the operating system.
#
#   Sourcing this single file loads the full src/security/ stack:
#     - policy.sh    (check_safety: ALLOW / ASK / BLOCK)
#     - approval.sh  (authorize_action: interactive [y/N] & session rules)
#     - audit.sh     (audit_log_event: 0600 UTC audit trail)
#     - redact.sh    (redact_secrets: scrubs keys/tokens from outputs)
#
# Usage:
#   source "src/security/gate.sh"
#   source "src/tools/dispatcher.sh"
#   security_run_tool tools_dispatch "$tool_name" "$args_json" "$out_json"
# =====================================================================

[[ -n "${_OSBUDDY_SECURITY_GATE_LOADED:-}" ]] && return 0
_OSBUDDY_SECURITY_GATE_LOADED=1

_SECURITY_GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=policy.sh
source "$_SECURITY_GATE_DIR/policy.sh"
# shellcheck source=redact.sh
source "$_SECURITY_GATE_DIR/redact.sh"
# shellcheck source=audit.sh
source "$_SECURITY_GATE_DIR/audit.sh"
# shellcheck source=approval.sh
source "$_SECURITY_GATE_DIR/approval.sh"
unset _SECURITY_GATE_DIR

: "${OSBUDDY_REDACT_OUTPUT:=1}"

# ---------------------------------------------------------------------
# _gate_json_escape TEXT
#   Escapes a plain string as a JSON string literal without jq.
# ---------------------------------------------------------------------
_gate_json_escape() {
  local s="${1:-}"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '"%s"' "$s"
}

# ---------------------------------------------------------------------
# _gate_json_error MESSAGE OUT_FILE
#   Writes {"error": "MESSAGE"} to OUT_FILE.
# ---------------------------------------------------------------------
_gate_json_error() {
  local msg="$1" out="$2"
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg e "$msg" '{error: $e}' > "$out"
  else
    printf '{"error":%s}\n' "$(_gate_json_escape "$msg")" > "$out"
  fi
}

# ---------------------------------------------------------------------
# _gate_json_field ARGS_JSON KEY
#   Extracts string field KEY from ARGS_JSON, or empty string if absent.
# ---------------------------------------------------------------------
_gate_json_field() {
  jq -r --arg k "$2" '.[$k] // ""' "$1" 2>/dev/null
}

# ---------------------------------------------------------------------
# security_gate_tool TOOL_NAME ARGS_JSON OUT_JSON
#   Enforces policy + user approval for one JSON tool invocation.
#   Writes an {"error": ...} payload to OUT_JSON when denied or blocked.
#
#   Returns:
#     0  Approved to execute
#     1  Denied (invalid args, unknown tool, user declined, or non-TTY)
#     2  Blocked by safety policy (non-bypassable)
# ---------------------------------------------------------------------
security_gate_tool() {
  local name="${1:-}" args="${2:-}" out="${3:-}"
  local reason="" action="" target="" cwd="" rc=0

  [[ -n "$out" ]] || return 1

  if ! command -v jq >/dev/null 2>&1; then
    _gate_json_error "jq is required for security gate inspection" "$out"
    return 1
  fi
  if [[ -z "$args" || ! -r "$args" ]]; then
    _gate_json_error "missing or unreadable tool arguments" "$out"
    return 1
  fi

  reason="$(_gate_json_field "$args" reason)"

  case "$name" in
    run_command)
      target="$(_gate_json_field "$args" command)"
      if [[ -z "$target" ]]; then
        _gate_json_error "command is empty" "$out"
        return 1
      fi
      cwd="$(_gate_json_field "$args" cwd)"
      if [[ -n "$cwd" ]] && policy_is_sensitive "$cwd" && [[ "$(check_safety "run_command: $target")" != BLOCK ]]; then
        action="run_command (cwd=$cwd): $target"
      else
        action="run_command: $target"
      fi
      ;;
    read_file)
      target="$(_gate_json_field "$args" path)"
      if [[ -z "$target" ]]; then
        _gate_json_error "path is empty" "$out"
        return 1
      fi
      action="read_file: $target"
      ;;
    list_dir|search_text)
      target="$(_gate_json_field "$args" path)"
      [[ -n "$target" ]] || target="."
      action="${name}: $target"
      ;;
    write_file|edit_file)
      target="$(_gate_json_field "$args" path)"
      if [[ -z "$target" ]]; then
        _gate_json_error "path is empty" "$out"
        return 1
      fi
      action="${name}: $target"
      if [[ "${OSBUDDY_YES:-0}" != 1 ]] && approval_is_interactive && [[ "$(check_safety "$action")" == ASK ]]; then
        if [[ "$name" == write_file ]]; then
          local preview_body
          preview_body="$(_gate_json_field "$args" content)"
          approval_show_preview "Preview write ($target)" "$preview_body"
        else
          local old_txt new_txt diff_preview=""
          old_txt="$(_gate_json_field "$args" old_text)"
          new_txt="$(_gate_json_field "$args" new_text)"
          if [[ -n "$old_txt" ]]; then
            while IFS= read -r line; do
              diff_preview+="- $line"$'\n'
            done <<< "$old_txt"
          fi
          if [[ -n "$new_txt" ]]; then
            while IFS= read -r line; do
              diff_preview+="+ $line"$'\n'
            done <<< "$new_txt"
          fi
          approval_show_preview "Preview edit ($target)" "${diff_preview%$'\n'}"
        fi
      fi
      ;;
    ask_user)
      audit_log_event "ALLOW" "APPROVED" "$name" "$reason"
      return 0
      ;;
    system_report)
      local rep_name rep_arg
      rep_name="$(_gate_json_field "$args" report)"
      rep_arg="$(_gate_json_field "$args" arg)"
      if [[ -n "$rep_arg" ]] && policy_is_sensitive "$rep_arg"; then
        action="system_report ($rep_name): $rep_arg"
      else
        audit_log_event "ALLOW" "APPROVED" "$name${rep_name:+:$rep_name}" "$reason"
        return 0
      fi
      ;;
    *)
      audit_log_event "UNKNOWN" "DENIED_UNKNOWN_TOOL" "$name" "$reason"
      _gate_json_error "unknown or unpermitted tool: $name" "$out"
      return 1
      ;;
  esac

  authorize_action "$action" "$reason" || rc=$?
  case "$rc" in
    0) return 0 ;;
    2)
      _gate_json_error "blocked by security policy; do not try to work around it" "$out"
      return 2
      ;;
    *)
      _gate_json_error "denied by the user" "$out"
      return 1
      ;;
  esac
}

# ---------------------------------------------------------------------
# security_sanitize_tool_result OUT_JSON
#   Scrubs detected secrets from text fields (stdout, stderr, content,
#   report) inside OUT_JSON before the result is returned to the model.
# ---------------------------------------------------------------------
security_sanitize_tool_result() {
  local out="${1:-}"
  local field val redacted tmp dir

  [[ "${OSBUDDY_REDACT_OUTPUT:-1}" == 1 ]] || return 0
  [[ -n "$out" && -f "$out" && ! -L "$out" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0

  dir="$(dirname "$out")"
  for field in stdout stderr content report matches entries; do
    if jq -e --arg f "$field" 'has($f) and (.[$f] | type == "string") and (.[$f] | length > 0)' "$out" >/dev/null 2>&1; then
      val="$(jq -r --arg f "$field" '.[$f]' "$out")"
      if redact_has_secrets "$val"; then
        redacted="$(redact_secrets "$val")"
        tmp="$(mktemp "$dir/.sec-out.XXXXXX")" || return 1
        if jq --arg f "$field" --arg v "$redacted" '.[$f] = $v' "$out" > "$tmp"; then
          mv "$tmp" "$out"
        else
          rm -f "$tmp"
          return 1
        fi
      fi
    fi
  done
  return 0
}

# ---------------------------------------------------------------------
# security_run_tool DISPATCH_FN TOOL_NAME ARGS_JSON OUT_JSON
#   Executes a JSON tool call behind the full security gate:
#     1. Policy check + interactive [y/N] approval + audit log
#     2. Invokes DISPATCH_FN with approved=1
#     3. Redacts any secrets from OUT_JSON before returning
# ---------------------------------------------------------------------
security_run_tool() {
  local dispatch_fn="${1:-}" name="${2:-}" args="${3:-}" out="${4:-}"
  local rc=0

  if [[ -z "$dispatch_fn" ]] || ! declare -F "$dispatch_fn" >/dev/null 2>&1; then
    [[ -n "$out" ]] && _gate_json_error "invalid tool dispatcher" "$out"
    return 1
  fi

  security_gate_tool "$name" "$args" "$out" || rc=$?
  (( rc == 0 )) || return "$rc"

  "$dispatch_fn" "$name" "$args" "$out" 1 || rc=$?
  security_sanitize_tool_result "$out" || true
  return "$rc"
}

# ---------------------------------------------------------------------
# security_self_check [--json]
#   Verifies loaded security modules, core dependencies, policy
#   verdict sanity (ALLOW/ASK/BLOCK), and audit log hygiene.
#   Returns 0 if all checks pass, 1 otherwise.
# ---------------------------------------------------------------------
security_self_check() {
  local mode="${1:-text}"
  local ok=true jq_ok=false audit_ok=true
  local fn cmd log_file
  local -a failures=()

  for fn in check_safety authorize_action audit_log_event redact_secrets security_run_tool; do
    if ! declare -F "$fn" >/dev/null 2>&1; then
      failures+=("missing function: $fn")
      ok=false
    fi
  done

  for cmd in awk sed date; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      failures+=("missing dependency: $cmd")
      ok=false
    fi
  done

  if command -v jq >/dev/null 2>&1; then
    jq_ok=true
  fi

  if [[ "$(check_safety "ls -la")" != "ALLOW" ]]; then
    failures+=("policy sanity failed: ls -la")
    ok=false
  fi
  if [[ "$(check_safety "rm file.txt")" != "ASK" ]]; then
    failures+=("policy sanity failed: rm file.txt")
    ok=false
  fi
  if [[ "$(check_safety "rm -rf /")" != "BLOCK" ]]; then
    failures+=("policy sanity failed: rm -rf /")
    ok=false
  fi

  log_file="$(_audit_log_path)"
  if [[ -L "$log_file" ]]; then
    failures+=("audit log path is a symlink: $log_file")
    audit_ok=false
    ok=false
  fi

  if [[ "$mode" == "--json" ]]; then
    if [[ "$jq_ok" == true ]]; then
      local errors_json="[]"
      if (( ${#failures[@]} > 0 )); then
        errors_json="$(printf '%s\n' "${failures[@]}" | jq -R . | jq -s .)"
      fi
      jq -n \
        --argjson ok "$ok" \
        --argjson jq_available "$jq_ok" \
        --argjson audit_ok "$audit_ok" \
        --argjson audit_enabled "$( [[ "${OSBUDDY_AUDIT_ENABLED:-1}" == 1 ]] && echo true || echo false )" \
        --argjson errors "$errors_json" \
        '{
          ok: $ok,
          jq_available: $jq_available,
          audit_ok: $audit_ok,
          audit_enabled: $audit_enabled,
          errors: $errors
        }'
    else
      printf '{"ok":%s,"jq_available":false,"audit_ok":%s}\n' "$ok" "$audit_ok"
    fi
  else
    if [[ "$ok" == true ]]; then
      printf 'security_self_check: OK (jq=%s, audit_ok=%s)\n' "$jq_ok" "$audit_ok"
    else
      printf 'security_self_check: FAILED (%s)\n' "${failures[*]}" >&2
    fi
  fi

  [[ "$ok" == true ]]
}
