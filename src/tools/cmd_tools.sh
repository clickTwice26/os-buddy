#!/usr/bin/env bash
# src/tools/cmd_tools.sh: low-level command execution, system report, and
# user prompt tools for OS-Buddy.
#
# Portable across Linux and macOS (no GNU timeout or pkill required).

if [[ -z "${_OSBUDDY_SRC_TOOLS_CMD_LOADED:-}" ]]; then
  _OSBUDDY_SRC_TOOLS_CMD_LOADED=1

  _TOOLS_CMD_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  _TOOLS_ADMIN_DIR="$(cd -P "$_TOOLS_CMD_DIR/../admin" && pwd)"
  # shellcheck source=src/tools/common.sh
  source "$_TOOLS_CMD_DIR/common.sh"

  # Recursively signal a process and all of its descendants using a single ps snapshot.
  _tools_kill_tree() {
    local root="$1" sig="${2:-TERM}" targets pid
    targets="$(ps -A -o pid=,ppid= 2>/dev/null | awk -v root="$root" '
      { p[NR] = $1; pp[NR] = $2; n = NR }
      function walk(parent,   i) {
        for (i = 1; i <= n; i++) {
          if (pp[i] == parent) {
            walk(p[i])
            print p[i]
          }
        }
      }
      END { walk(root); print root }
    ' || true)"
    for pid in $targets; do
      kill -s "$sig" "$pid" 2>/dev/null || true
    done
  }

  # Direct low-level command runner (no JSON required).
  #   $1 command string
  #   $2 timeout_seconds (default 120)
  #   $3 stdout_out_file
  #   $4 stderr_out_file
  #   $5 timed_out_flag_file (created if command timed out)
  #   $6 optional working directory
  #   $7 optional max output bytes (clamped to TOOLS_OUTPUT_CAP)
  # Returns the command's exit code directly (or 1 if cwd is invalid).
  tool_exec_command() {
    local cmd="$1" timeout="${2:-120}" stdout_file="$3" stderr_file="$4" timeout_marker="$5" cwd="${6:-}" cap="${7:-$TOOLS_OUTPUT_CAP}"
    local pid watcher code
    local -a env_scrub=(
      -u GEMINI_API_KEY
      -u GOOGLE_API_KEY
      -u OPENAI_API_KEY
      -u ANTHROPIC_API_KEY
      -u AWS_SECRET_ACCESS_KEY
      -u GITHUB_TOKEN
      -u GH_TOKEN
    )
    [[ "$timeout" =~ ^[0-9]+$ ]] && (( timeout > 0 )) || timeout=120
    [[ "$cap" =~ ^[0-9]+$ ]] && (( cap >= 256 && cap <= TOOLS_OUTPUT_CAP )) || cap="$TOOLS_OUTPUT_CAP"
    if [[ -n "$cwd" && ! -d "$cwd" ]]; then
      printf 'cwd is not a directory: %s\n' "$cwd" > "$stderr_file"
      : > "$stdout_file"
      return 1
    fi

    # Strip sensitive API/token env vars so child commands never observe them.
    if [[ -n "$cwd" ]]; then
      ( cd "$cwd" && exec env "${env_scrub[@]}" bash -c "$cmd" ) < /dev/null > "$stdout_file" 2> "$stderr_file" &
    else
      env "${env_scrub[@]}" bash -c "$cmd" < /dev/null > "$stdout_file" 2> "$stderr_file" &
    fi
    pid=$!

    (
      sleep "$timeout"
      : > "$timeout_marker"
      _tools_kill_tree "$pid" TERM
      sleep 0.2
      _tools_kill_tree "$pid" KILL
    ) > /dev/null 2>&1 &
    watcher=$!

    wait "$pid"
    code=$?

    _tools_kill_tree "$watcher" TERM
    wait "$watcher" 2>/dev/null || true

    tools_truncate_file "$stdout_file" "$cap"
    tools_truncate_file "$stderr_file" "$cap"
    return "$code"
  }

  # JSON tool: run_command(command, timeout_seconds, [cwd], [max_output_bytes])
  #   $1 args JSON file   $2 out JSON file   $3 optional approved flag (0|1)
  tool_run_command() {
    local args="$1" out="$2" approved="${3:-0}" cmd timeout cwd cap dir code=0 timed_out=false rc
    local start_s duration_ms
    tools_require_json "$args" "$out" || return 1

    cmd="$(jq -r '.command // ""' "$args")"
    timeout="$(tools_json_int "$args" timeout_seconds 120)"
    cwd="$(jq -r '.cwd // ""' "$args")"
    cap="$(tools_json_int "$args" max_output_bytes "$TOOLS_OUTPUT_CAP")"
    [[ "$timeout" =~ ^[0-9]+$ ]] && (( timeout > 0 )) || timeout=120
    (( cap >= 256 && cap <= TOOLS_OUTPUT_CAP )) || cap="$TOOLS_OUTPUT_CAP"
    [[ -n "$cmd" ]] || { tools_error "command is empty" "$out"; return 1; }
    if [[ -n "$cwd" && ! -d "$cwd" ]]; then
      tools_error "cwd is not a directory: $cwd" "$out"
      return 1
    fi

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
    tools_register_tmp "$dir"
    start_s="$(date +%s)"
    tool_exec_command "$cmd" "$timeout" "$dir/stdout" "$dir/stderr" "$dir/timed_out" "$cwd" "$cap" || code=$?
    duration_ms=$(( ($(date +%s) - start_s) * 1000 ))
    [[ -e "$dir/timed_out" ]] && timed_out=true

    jq -n \
      --rawfile o "$dir/stdout" \
      --rawfile e "$dir/stderr" \
      --argjson c "$code" \
      --argjson t "$timed_out" \
      --argjson d "$duration_ms" \
      '{exit_code: $c, timed_out: $t, duration_ms: $d, stdout: $o, stderr: $e}' > "$out"
    rm -rf "$dir"
    return 0
  }

  # Direct low-level read-only admin report runner.
  #   $1 report name (status|health|disk|proc|users|backup)
  #   $2 optional read-only target/option (e.g. PATH for disk, search word for proc, or --json)
  #   $3 optional "--json" flag
  # Prints plain-text (or JSON) report to stdout; returns admin script exit code.
  tool_exec_system_report() {
    local name="${1:-}" arg="${2:-}" json_flag="${3:-}" script
    local -a cmd_args=()
    if [[ "$arg" == "--json" ]]; then
      json_flag="--json"
      arg=""
    fi
    case "$name" in
      status)
        [[ "$arg" == "--brief" ]] && cmd_args+=(--brief)
        ;;
      health)
        [[ "$arg" == "--short" ]] && cmd_args+=(--short)
        ;;
      disk)
        if [[ -n "$arg" ]]; then
          [[ -d "$arg" ]] || return 1
          cmd_args+=("$arg")
        fi
        ;;
      proc)
        [[ -n "$arg" ]] && cmd_args+=(find "$arg")
        ;;
      users)
        ;;
      backup)
        [[ "$arg" == "verify" ]] && cmd_args+=(verify) || cmd_args+=(list)
        ;;
      *) return 2 ;;
    esac
    [[ "$json_flag" == "--json" ]] && cmd_args+=(--json)
    script="$_TOOLS_ADMIN_DIR/$name.sh"
    [[ -f "$script" ]] || return 1
    NO_COLOR=1 ADMIN_YES=0 ADMIN_DRY_RUN=0 bash "$script" ${cmd_args[@]+"${cmd_args[@]}"} < /dev/null 2>&1
  }

  # JSON tool: system_report(report, [arg], [json])
  tool_system_report() {
    local args="$1" out="$2" name arg want_json text code=0
    tools_require_json "$args" "$out" || return 1

    name="$(jq -r '.report // ""' "$args")"
    arg="$(jq -r '.arg // ""' "$args")"
    want_json="$(tools_json_bool "$args" json false)"
    case "$name" in
      status|health|disk|proc|users|backup) ;;
      *) tools_error "unknown report '$name'; use status, health, disk, proc, users or backup" "$out"
         return 1 ;;
    esac

    text="$(tool_exec_system_report "$name" "$arg" "$( [[ "$want_json" == true ]] && echo --json || true )")" || code=$?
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
    tools_require_json "$args" "$out" || return 1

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
