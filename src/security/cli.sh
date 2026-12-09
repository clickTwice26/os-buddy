#!/usr/bin/env bash
# =====================================================================
# src/security/cli.sh
#
# Purpose:
#   Command-line and sourceable operator interface for OS-Buddy's
#   security subsystem. Useful for inspecting policy verdicts, running
#   diagnostics, viewing audit summaries, and scrubbing secrets.
#
# Usage:
#   bash src/security/cli.sh check [--json] [--explain] [--strict] CMD
#   bash src/security/cli.sh self-check [--json]
#   bash src/security/cli.sh audit [summary [--json] | recent [COUNT]]
#   bash src/security/cli.sh redact [FILE]
# =====================================================================

if [[ -z "${_OSBUDDY_SECURITY_CLI_LOADED:-}" ]]; then
  _OSBUDDY_SECURITY_CLI_LOADED=1

  _SECURITY_CLI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=gate.sh
  source "$_SECURITY_CLI_DIR/gate.sh"
  unset _SECURITY_CLI_DIR

  # -------------------------------------------------------------------
  # security_cli_usage
  #   Prints CLI usage instructions.
  # -------------------------------------------------------------------
  security_cli_usage() {
    cat <<'EOF'
Usage:
  cli.sh check [--json] [--explain] [--strict] [--] <command_or_action>
  cli.sh self-check [--json]
  cli.sh rules [--json]
  cli.sh audit [summary [--json] | recent [COUNT] | filter [--verdict V] [--decision D] [--limit N]]
  cli.sh redact [FILE]
  cli.sh --help

Subcommands:
  check       Classify a command/action (ALLOW, ASK, or BLOCK).
              With --strict, exits 0=ALLOW, 1=ASK, 2=BLOCK.
  self-check  Verify security modules, sanity verdicts, and audit hygiene.
  rules       Display active policy rule counts and allowlist summary.
  audit       Show audit summary (default), recent entries, or filtered matches.
  redact      Scrub secrets from FILE in-place, or filter stdin to stdout.
EOF
  }

  # -------------------------------------------------------------------
  # _cli_cmd_check [OPTIONS] [--] ACTION
  # -------------------------------------------------------------------
  _cli_cmd_check() {
    local want_json=0 want_explain=0 strict=0
    local action="" verdict explanation program

    while (( $# > 0 )); do
      case "$1" in
        --json)    want_json=1 ;;
        --explain) want_explain=1 ;;
        --strict)  strict=1 ;;
        --)
          shift
          action="$*"
          break
          ;;
        -*)
          printf 'error: unknown option for check: %s\n' "$1" >&2
          return 2
          ;;
        *)
          action="$*"
          break
          ;;
      esac
      shift
    done

    if [[ -z "$action" ]]; then
      printf 'error: check requires a command or action\n' >&2
      return 2
    fi

    verdict="$(check_safety "$action")"
    explanation="$(policy_explain "$action")"
    program="$(policy_program "$action")"

    if (( want_json )); then
      if command -v jq >/dev/null 2>&1; then
        jq -n \
          --arg action "$action" \
          --arg verdict "$verdict" \
          --arg program "$program" \
          --arg explanation "$explanation" \
          '{action: $action, verdict: $verdict, program: $program, explanation: $explanation}'
      else
        printf '{"action":%s,"verdict":"%s","program":%s,"explanation":%s}\n' \
          "$(_gate_json_escape "$action")" "$verdict" \
          "$(_gate_json_escape "$program")" "$(_gate_json_escape "$explanation")"
      fi
    elif (( want_explain )); then
      printf '%s: %s\n' "$verdict" "$explanation"
    else
      printf '%s\n' "$verdict"
    fi

    if (( strict )); then
      case "$verdict" in
        ALLOW) return 0 ;;
        BLOCK) return 2 ;;
        *)     return 1 ;;
      esac
    fi
    return 0
  }

  # -------------------------------------------------------------------
  # security_cli [SUBCOMMAND] [ARGS...]
  # -------------------------------------------------------------------
  security_cli() {
    local subcmd="${1:-}"
    if [[ -z "$subcmd" ]]; then
      security_cli_usage >&2
      return 2
    fi
    shift

    case "$subcmd" in
      -h|--help|help)
        security_cli_usage
        return 0
        ;;
      check)
        _cli_cmd_check "$@"
        ;;
      self-check)
        security_self_check "$@"
        ;;
      rules)
        policy_list_rules "$@"
        ;;
      audit)
        local action="${1:-summary}"
        (( $# > 0 )) && shift
        case "$action" in
          summary) audit_summary "$@" ;;
          recent)  audit_read_recent "$@" ;;
          filter)  audit_filter "$@" ;;
          *)
            printf 'error: unknown audit action: %s\n' "$action" >&2
            return 2
            ;;
        esac
        ;;
      redact)
        if (( $# > 0 )) && [[ -n "${1:-}" ]]; then
          redact_file "$1"
        else
          redact_secrets
        fi
        ;;
      *)
        printf 'error: unknown subcommand: %s\n' "$subcmd" >&2
        security_cli_usage >&2
        return 2
        ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  security_cli "$@"
fi
