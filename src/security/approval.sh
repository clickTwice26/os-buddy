# =====================================================================
# src/security/approval.sh
#
# Purpose:
#   User-approval prompt mechanism and execution gate that sits between
#   the AI planner and the OS, enforcing verdicts from policy.sh:
#
#     ALLOW   Proceeds without prompting (exit 0)
#     ASK     Prompts the user via [y/N] on stderr (exit 0=yes, 1=no)
#     BLOCK   Hard-denied immediately, never promptable/bypassable (exit 2)
#
#   All prompts and diagnostics go to stderr so stdout remains clean
#   for command output or agent responses.
#
# Usage:
#   source "src/security/policy.sh"
#   source "src/security/approval.sh"
#   authorize_action "chmod 600 secret.txt" "Lock down permissions"
# =====================================================================

[[ -n "${_OSBUDDY_SECURITY_APPROVAL_LOADED:-}" ]] && return 0
_OSBUDDY_SECURITY_APPROVAL_LOADED=1

# Ensure policy.sh and audit.sh are available if approval.sh is sourced standalone.
_SECURITY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F check_safety > /dev/null 2>&1; then
  # shellcheck source=policy.sh
  source "$_SECURITY_DIR/policy.sh"
fi
if ! declare -F audit_log_event > /dev/null 2>&1; then
  # shellcheck source=audit.sh
  source "$_SECURITY_DIR/audit.sh"
fi
unset _SECURITY_DIR

# Session-scoped allowlist for actions the user marked "always allow".
declare -gA SECURITY_ALWAYS_ALLOW=()

# ---------------------------------------------------------------------
# approval_reset_session
#   Clears all session-level "always allow" approvals.
# ---------------------------------------------------------------------
approval_reset_session() {
  SECURITY_ALWAYS_ALLOW=()
}

# ---------------------------------------------------------------------
# approval_list_always
#   Prints sorted program/action keys currently approved for this session.
# ---------------------------------------------------------------------
approval_list_always() {
  (( ${#SECURITY_ALWAYS_ALLOW[@]} > 0 )) || return 0
  printf '%s\n' "${!SECURITY_ALWAYS_ALLOW[@]}" | sort
}

# ---------------------------------------------------------------------
# approval_revoke_always KEY
#   Removes a single key from the session "always allow" cache.
# ---------------------------------------------------------------------
approval_revoke_always() {
  local key="${1:-}"
  [[ -n "$key" ]] || return 1
  unset 'SECURITY_ALWAYS_ALLOW[$key]'
}

# ---------------------------------------------------------------------
# approval_is_interactive
#   Returns 0 when an interactive terminal prompt can be answered by a
#   human (stdin and stderr attached to a TTY).
#   Set SECURITY_NON_INTERACTIVE=1 (or OSBUDDY_NON_INTERACTIVE=1) to
#   force non-interactive denial, or SECURITY_ALLOW_PIPED_PROMPT=1 in
#   controlled unit tests reading answers from piped stdin.
# ---------------------------------------------------------------------
approval_is_interactive() {
  if [[ "${SECURITY_NON_INTERACTIVE:-0}" == 1 || "${OSBUDDY_NON_INTERACTIVE:-0}" == 1 ]]; then
    return 1
  fi
  if [[ "${SECURITY_ALLOW_PIPED_PROMPT:-0}" == 1 ]]; then
    return 0
  fi
  [[ -t 0 && -t 2 ]]
}

# ---------------------------------------------------------------------
# approval_show_preview TITLE CONTENT [MAX_LINES]
#   Displays an indented, line-capped preview of pending file changes
#   to stderr when interactive approval will be requested.
#   Redacts detected secrets if redact_secrets is loaded.
# ---------------------------------------------------------------------
approval_show_preview() {
  local title="${1:-Preview}"
  local content="${2:-}"
  local max_lines="${3:-20}"
  local shown=0 total=0 line

  [[ "${OSBUDDY_SHOW_PREVIEW:-1}" == 1 ]] || return 0
  approval_is_interactive || return 0
  [[ "$max_lines" =~ ^[1-9][0-9]*$ ]] || max_lines=20

  if declare -F redact_secrets >/dev/null 2>&1; then
    content="$(redact_secrets "$content")"
  fi

  printf '\n[%s]\n' "$title" >&2
  if [[ -z "$content" ]]; then
    printf '    (empty)\n' >&2
    return 0
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    total=$(( total + 1 ))
    if (( shown < max_lines )); then
      printf '    %s\n' "$line" >&2
      shown=$(( shown + 1 ))
    fi
  done <<< "$content"

  if (( total > max_lines )); then
    printf '    ... (+%d more lines)\n' $(( total - max_lines )) >&2
  fi
}

# ---------------------------------------------------------------------
# approval_confirm QUESTION
#   Displays a [y/N] confirmation prompt on stderr.
#   Default on Enter, EOF (Ctrl-D), invalid input, or non-TTY is "no".
#   Returns: 0 = yes, 1 = no.
# ---------------------------------------------------------------------
approval_confirm() {
  local question="${1:-Proceed?}"
  local answer=""

  if ! approval_is_interactive; then
    return 1
  fi

  printf '%s [y/N] ' "$question" >&2
  if ! read -r answer; then
    printf '\n' >&2
    return 1
  fi

  case "$answer" in
    y|Y|yes|Yes|YES) return 0 ;;
    *)               return 1 ;;
  esac
}

# ---------------------------------------------------------------------
# approval_prompt ACTION [REASON] [RISK] [ALWAYS_KEY]
#   Presents a structured security approval prompt on stderr.
#     ACTION      Command or action description shown to the user
#     REASON      Optional AI planner rationale
#     RISK        Optional policy explanation (from policy_explain)
#     ALWAYS_KEY  Optional program/target key for session "always"
#   Returns: 0 = approved, 1 = denied, 3 = approved + remember always.
# ---------------------------------------------------------------------
approval_prompt() {
  local action="$1"
  local reason="${2:-}"
  local risk="${3:-}"
  local always_key="${4:-}"
  local answer=""

  if ! approval_is_interactive; then
    return 1
  fi

  printf '\n[Security Approval Required]\n' >&2
  printf '  Action: %s\n' "$action" >&2
  if [[ -n "$reason" ]]; then
    printf '  Reason: %s\n' "$reason" >&2
  fi
  if [[ -n "$risk" ]]; then
    printf '  Policy: %s\n' "$risk" >&2
  fi

  if [[ -z "$always_key" ]]; then
    if approval_confirm "  Allow this action?"; then
      return 0
    fi
    return 1
  fi

  while true; do
    printf "  Approve? [y/N] (or [a] always allow '%s' this session): " "$always_key" >&2
    if ! read -r answer; then
      printf '\n' >&2
      return 1
    fi
    case "$answer" in
      y|Y|yes|Yes|YES) return 0 ;;
      ""|n|N|no|No|NO) return 1 ;;
      a|A)             return 3 ;;
      *)               printf '  Please enter y, n, or a.\n' >&2 ;;
    esac
  done
}

# ---------------------------------------------------------------------
# authorize_action COMMAND_OR_ACTION [REASON] [ALWAYS_KEY]
#   Enforces the safety policy for a planned action before execution.
#
#   If ALWAYS_KEY is omitted, policy_can_always is consulted to determine
#   whether a session-wide "always" key is safe to offer.
#
#   Returns:
#     0  Approved (ALLOW verdict, session always-allow, --yes, or user y)
#     1  Denied by user or non-interactive environment
#     2  Blocked by safety policy (non-bypassable)
# ---------------------------------------------------------------------
authorize_action() {
  local action="${1:-}"
  local reason="${2:-}"
  local always_key="${3:-}"
  local verdict risk status

  verdict="$(check_safety "$action")"
  risk="$(policy_explain "$action")"

  case "$verdict" in
    ALLOW)
      audit_log_event "ALLOW" "APPROVED" "$action" "${reason:-$risk}"
      return 0
      ;;
    BLOCK)
      audit_log_event "BLOCK" "BLOCKED" "$action" "$risk"
      printf 'BLOCKED by security policy: %s (%s)\n' "$action" "$risk" >&2
      return 2
      ;;
    ASK)
      # Compute a safe always-allow key only if caller didn't disable it
      if [[ -z "$always_key" ]] && policy_can_always "$action"; then
        always_key="$(policy_program "$action")"
      elif [[ -n "$always_key" ]] && ! policy_can_always "$action"; then
        always_key=""
      fi

      # Honor prior session-level "always allow" for eligible keys
      if [[ -n "$always_key" && -n "${SECURITY_ALWAYS_ALLOW[$always_key]:-}" ]]; then
        audit_log_event "ASK" "APPROVED_SESSION" "$action" "${reason:-$risk}"
        printf '  > auto-approved (session): %s\n' "$action" >&2
        return 0
      fi

      # Honor explicit --yes flag for ASK (never applies to BLOCK)
      if [[ "${OSBUDDY_YES:-0}" == 1 ]]; then
        audit_log_event "ASK" "APPROVED_YES" "$action" "${reason:-$risk}"
        printf '  > auto-approved (--yes): %s\n' "$action" >&2
        return 0
      fi

      if ! approval_is_interactive; then
        audit_log_event "ASK" "DENIED_NON_INTERACTIVE" "$action" "$risk"
        printf 'DENIED by security policy (non-interactive terminal): %s\n' "$action" >&2
        return 1
      fi

      status=0
      approval_prompt "$action" "$reason" "$risk" "$always_key" || status=$?
      if (( status == 3 )) && [[ -n "$always_key" ]]; then
        SECURITY_ALWAYS_ALLOW["$always_key"]=1
        audit_log_event "ASK" "APPROVED_ALWAYS" "$action" "${reason:-$risk}"
        return 0
      elif (( status == 0 )); then
        audit_log_event "ASK" "APPROVED_USER" "$action" "${reason:-$risk}"
        return 0
      fi
      audit_log_event "ASK" "DENIED_USER" "$action" "${reason:-$risk}"
      return "$status"
      ;;
    *)
      # Fail closed on any unexpected verdict
      audit_log_event "UNKNOWN" "DENIED_INVALID" "$action" "$risk"
      printf 'DENIED by security policy (invalid verdict): %s\n' "$action" >&2
      return 1
      ;;
  esac
}

# ---------------------------------------------------------------------
# security_register_tools_hook
#   Wires authorize_action into src/tools/common.sh via
#   TOOLS_APPROVAL_HOOK so all state-changing tool calls pass through
#   the security policy and approval gate.
# ---------------------------------------------------------------------
security_register_tools_hook() {
  TOOLS_APPROVAL_HOOK="authorize_action"
}
