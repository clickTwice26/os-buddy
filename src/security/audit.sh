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
: "${OSBUDDY_AUDIT_MAX_BYTES:=1048576}"
: "${OSBUDDY_AUDIT_KEEP:=3}"

# Reuse secret-scrubbing rules from redact.sh if not already loaded.
if ! declare -F redact_secrets > /dev/null 2>&1; then
  _AUDIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=redact.sh
  source "$_AUDIT_DIR/redact.sh"
  unset _AUDIT_DIR
fi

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

  redact_secrets "$text"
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
# audit_rotate [MAX_BYTES] [KEEP_FILES]
#   Rotates the audit log when its size reaches MAX_BYTES (default
#   OSBUDDY_AUDIT_MAX_BYTES, 1 MiB), keeping up to KEEP_FILES backups
#   (.1 .. .N) with 0600 permissions. Refuses symlinks.
# ---------------------------------------------------------------------
audit_rotate() {
  local max_bytes="${1:-$OSBUDDY_AUDIT_MAX_BYTES}"
  local keep="${2:-$OSBUDDY_AUDIT_KEEP}"
  local log_file size i src dst

  [[ "$max_bytes" =~ ^[0-9]+$ ]] || max_bytes=1048576
  [[ "$keep" =~ ^[1-9][0-9]*$ ]] || keep=3
  (( max_bytes > 0 )) || return 0

  log_file="$(_audit_log_path)"
  [[ -f "$log_file" && ! -L "$log_file" ]] || return 0

  size="$(wc -c < "$log_file" | tr -d ' ')"
  [[ "$size" =~ ^[0-9]+$ ]] || return 0
  (( size >= max_bytes )) || return 0

  for (( i = keep; i >= 2; i-- )); do
    src="$log_file.$(( i - 1 ))"
    dst="$log_file.$i"
    [[ -L "$dst" ]] && return 1
    if [[ -f "$src" && ! -L "$src" ]]; then
      mv -f "$src" "$dst" 2>/dev/null || return 1
      chmod 600 "$dst" 2>/dev/null || true
    fi
  done

  [[ -L "$log_file.1" ]] && return 1
  mv -f "$log_file" "$log_file.1" 2>/dev/null || return 1
  chmod 600 "$log_file.1" 2>/dev/null || true
  (umask 077 && : > "$log_file") 2>/dev/null || return 1
  chmod 600 "$log_file" 2>/dev/null || true
  return 0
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
  audit_rotate >/dev/null 2>&1 || true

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

# ---------------------------------------------------------------------
# audit_filter [--verdict V] [--decision PREFIX] [--limit N]
#   Filters audit log entries by verdict (ALLOW/ASK/BLOCK) and/or
#   decision prefix (APPROVED, DENIED, BLOCKED), returning up to N
#   matching lines (default 50).
# ---------------------------------------------------------------------
audit_filter() {
  local verdict="" decision="" limit=50 log_file

  while (( $# > 0 )); do
    case "$1" in
      --verdict)
        verdict="${2:-}"
        shift 2 || return 2
        ;;
      --decision)
        decision="${2:-}"
        shift 2 || return 2
        ;;
      --limit)
        limit="${2:-50}"
        shift 2 || return 2
        ;;
      *)
        return 2
        ;;
    esac
  done

  [[ "$limit" =~ ^[1-9][0-9]*$ ]] || limit=50
  log_file="$(_audit_log_path)"
  [[ -f "$log_file" && ! -L "$log_file" ]] || return 1

  awk -F'\t' -v v="$verdict" -v d="$decision" '
    {
      ok_v = (v == "") ? 1 : 0
      ok_d = (d == "") ? 1 : 0
      for (i = 1; i <= NF; i++) {
        if (v != "" && $i == ("verdict=" v)) ok_v = 1
        if (d != "" && index($i, "decision=" d) == 1) ok_d = 1
      }
      if (ok_v && ok_d) print
    }
  ' "$log_file" | tail -n "$limit"
}

# ---------------------------------------------------------------------
# audit_summary [--json]
#   Summarizes event counts by verdict and decision from the audit log.
# ---------------------------------------------------------------------
audit_summary() {
  local mode="${1:-text}"
  local log_file exists=false
  local total=0 v_allow=0 v_ask=0 v_block=0 d_approved=0 d_denied=0 d_blocked=0
  local counts

  log_file="$(_audit_log_path)"
  if [[ -f "$log_file" && ! -L "$log_file" ]]; then
    exists=true
    counts="$(awk -F'\t' '
      {
        total++
        for (i = 1; i <= NF; i++) {
          if ($i == "verdict=ALLOW") allow++
          else if ($i == "verdict=ASK") ask++
          else if ($i == "verdict=BLOCK") block++
          else if ($i ~ /^decision=APPROVED/) approved++
          else if ($i ~ /^decision=DENIED/) denied++
          else if ($i == "decision=BLOCKED") blocked++
        }
      }
      END {
        printf "%d %d %d %d %d %d %d\n", total+0, allow+0, ask+0, block+0, approved+0, denied+0, blocked+0
      }
    ' "$log_file")"
    read -r total v_allow v_ask v_block d_approved d_denied d_blocked <<< "$counts"
  fi

  if [[ "$mode" == "--json" ]]; then
    if command -v jq >/dev/null 2>&1; then
      jq -n \
        --arg log_file "$log_file" \
        --argjson exists "$exists" \
        --argjson total "$total" \
        --argjson allow "$v_allow" \
        --argjson ask "$v_ask" \
        --argjson block "$v_block" \
        --argjson approved "$d_approved" \
        --argjson denied "$d_denied" \
        --argjson blocked "$d_blocked" \
        '{
          log_file: $log_file,
          exists: $exists,
          total: $total,
          verdicts: {allow: $allow, ask: $ask, block: $block},
          decisions: {approved: $approved, denied: $denied, blocked: $blocked}
        }'
    else
      printf '{"log_file":"%s","exists":%s,"total":%d,"verdicts":{"allow":%d,"ask":%d,"block":%d},"decisions":{"approved":%d,"denied":%d,"blocked":%d}}\n' \
        "$log_file" "$exists" "$total" "$v_allow" "$v_ask" "$v_block" "$d_approved" "$d_denied" "$d_blocked"
    fi
  else
    printf 'Audit log: %s (exists: %s)\n' "$log_file" "$exists"
    printf 'Total: %d | Verdicts: ALLOW=%d ASK=%d BLOCK=%d | Decisions: approved=%d denied=%d blocked=%d\n' \
      "$total" "$v_allow" "$v_ask" "$v_block" "$d_approved" "$d_denied" "$d_blocked"
  fi
}
