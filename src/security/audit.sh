# =====================================================================
# src/security/audit.sh
#
# Purpose:
#   Security audit logger for OS-Buddy. Records policy verdicts and
#   user-approval outcomes (ALLOW, ASK, BLOCK) to an owner-only log
#   file, while preventing log injection and scrubbing secret tokens.
#
# Configuration:
#   OSBUDDY_AUDIT_ENABLED   1 (default) to log, 0 to disable
#   OSBUDDY_AUDIT_LOG       Path to audit log file (default:
#                           $XDG_STATE_HOME/os-buddy/security-audit.log
#                           or ~/.local/state/os-buddy/security-audit.log)
#
# Usage:
#   source "src/security/audit.sh"
#   audit_log_event "BLOCK" "BLOCKED" "rm -rf /" "destructive pattern"
# =====================================================================

[[ -n "${_OSBUDDY_SECURITY_AUDIT_LOADED:-}" ]] && return 0
_OSBUDDY_SECURITY_AUDIT_LOADED=1

: "${OSBUDDY_AUDIT_ENABLED:=1}"

# ---------------------------------------------------------------------
# _audit_log_path
#   Resolves the active audit log file path.
# ---------------------------------------------------------------------
_audit_log_path() {
  if [[ -n "${OSBUDDY_AUDIT_LOG:-}" ]]; then
    printf '%s' "$OSBUDDY_AUDIT_LOG"
  else
    printf '%s/os-buddy/security-audit.log' "${XDG_STATE_HOME:-$HOME/.local/state}"
  fi
}

# ---------------------------------------------------------------------
# audit_sanitize TEXT
#   Neutralizes newlines/tabs (preventing log injection) and scrubs
#   common API keys, tokens, and secret assignments.
# ---------------------------------------------------------------------
audit_sanitize() {
  local text="${1:-}"

  # Flatten line breaks and tabs to single spaces so each event is one line.
  text="${text//$'\r'/ }"
  text="${text//$'\n'/ }"
  text="${text//$'\t'/ }"

  # Scrub common secret tokens and credential assignments.
  printf '%s' "$text" | sed -E \
    -e 's/AIza[0-9A-Za-z_-]{16,}/[REDACTED_GOOGLE_KEY]/g' \
    -e 's/gh[pousr]_[0-9A-Za-z_]{16,}/[REDACTED_GITHUB_TOKEN]/g' \
    -e 's/sk-[0-9A-Za-z_-]{16,}/[REDACTED_API_KEY]/g' \
    -e 's/(Bearer[[:space:]]+)[A-Za-z0-9._~+\/=-]{8,}/\1[REDACTED]/g' \
    -e 's/([A-Za-z0-9_]*(API_KEY|SECRET|PASSWORD|PASSWD|TOKEN)[A-Za-z0-9_]*=)[^[:space:]]+/\1[REDACTED]/g'
}

# ---------------------------------------------------------------------
# _audit_prepare_file PATH
#   Creates parent directory (0700), rejects symlinks, and ensures
#   owner-only permissions (0600) on the log file.
# ---------------------------------------------------------------------
_audit_prepare_file() {
  local file="$1"
  local dir
  dir="$(dirname "$file")"

  # Refuse to follow symlinks to protect against arbitrary file overwrite.
  if [[ -L "$file" || -L "$dir" ]]; then
    return 1
  fi

  if [[ ! -d "$dir" ]]; then
    mkdir -p "$dir" 2>/dev/null || return 1
    chmod 700 "$dir" 2>/dev/null || true
  fi

  if [[ ! -e "$file" ]]; then
    (umask 077 && : > "$file") 2>/dev/null || return 1
  fi
  chmod 600 "$file" 2>/dev/null || true
  [[ -f "$file" && ! -L "$file" && -w "$file" ]]
}

# ---------------------------------------------------------------------
# audit_log_event VERDICT DECISION ACTION [REASON]
#   Appends one sanitized tab-delimited audit record to the audit log.
#   Fails silently (exit 0) if logging is disabled or unwritable so the
#   policy engine remains resilient.
# ---------------------------------------------------------------------
audit_log_event() {
  local verdict="${1:-UNKNOWN}"
  local decision="${2:-UNKNOWN}"
  local action
  local reason
  local log_file timestamp user_name

  [[ "${OSBUDDY_AUDIT_ENABLED:-1}" == 1 ]] || return 0

  log_file="$(_audit_log_path)"
  _audit_prepare_file "$log_file" || return 0

  timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || printf 'unknown-time')"
  user_name="${USER:-$(id -un 2>/dev/null || printf 'unknown')}"
  action="$(audit_sanitize "${3:-}")"
  reason="$(audit_sanitize "${4:-}")"

  printf '%s\tuser=%s\tverdict=%s\tdecision=%s\taction=%s\treason=%s\n' \
    "$timestamp" "$user_name" "$verdict" "$decision" "$action" "$reason" \
    >> "$log_file" 2>/dev/null || true
  return 0
}

# ---------------------------------------------------------------------
# audit_read_recent [COUNT]
#   Prints the most recent COUNT (default 20) entries from the audit log.
# ---------------------------------------------------------------------
audit_read_recent() {
  local count="${1:-20}"
  local log_file
  log_file="$(_audit_log_path)"

  [[ "$count" =~ ^[1-9][0-9]*$ ]] || count=20
  [[ -f "$log_file" && ! -L "$log_file" ]] || return 1
  tail -n "$count" "$log_file"
}
