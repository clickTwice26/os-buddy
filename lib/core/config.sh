# =====================================================================
# lib/core/config.sh
#
# Purpose:
#   Settings and command-line flags.
#
# Where a setting comes from (a later source wins over an earlier one):
#   1. built-in defaults
#   2. the config file
#   3. environment variables
#   4. command-line flags
# =====================================================================


# ---------------------------------------------------------------------
# Choose the config file. The first match wins:
#   1. OSBUDDY_CONFIG_FILE, if the user set it
#   2. .env in the os-buddy project folder (next to bin/ and lib/)
#   3. ~/.config/os-buddy/config
# We use the PROJECT's .env, never the current folder's, so os-buddy
# never reads the .env of some other project by accident.
# ---------------------------------------------------------------------
if [[ -z "${OSBUDDY_CONFIG_FILE:-}" ]]; then
  if [[ -n "${OSBUDDY_ROOT:-}" && -f "$OSBUDDY_ROOT/.env" ]]; then
    OSBUDDY_CONFIG_FILE="$OSBUDDY_ROOT/.env"
  else
    OSBUDDY_CONFIG_FILE="$HOME/.config/os-buddy/config"
  fi
fi


# ---------------------------------------------------------------------
# config_make_private FILE
#   The config file may hold the API key, so only its owner should be
#   able to read it (permissions 600). Fixes the permissions if needed.
# ---------------------------------------------------------------------
config_make_private() {
  local file="$1"
  local permissions

  # GNU stat (Linux) and BSD stat (macOS) take different options.
  permissions="$(stat -c '%a' "$file" 2> /dev/null || stat -f '%Lp' "$file" 2> /dev/null)"
  if [[ "$permissions" == 600 ]]; then
    return 0
  fi

  if ! chmod 600 "$file" 2> /dev/null; then
    ui_warn "$file should be private: run chmod 600 $file"
  fi
}


# ---------------------------------------------------------------------
# config_read_file FILE
#   Reads KEY=VALUE lines from the config file.
#
#   Accepted forms:  KEY=value   KEY="value"   KEY='value'   export KEY=value
#   Only known keys are used; every other line is ignored.
#   A value already set in the environment wins over the file.
#
#   Security: the file is parsed line by line, never run with "source",
#   so it cannot execute code.
# ---------------------------------------------------------------------
config_read_file() {
  local file="$1"
  local key value

  if [[ ! -f "$file" ]]; then
    return 0
  fi
  config_make_private "$file"

  # The "|| [[ -n $key ]]" part also reads a last line with no newline.
  while IFS='=' read -r key value || [[ -n "${key:-}" ]]; do
    key="$(trim "$key")"
    key="${key#export }"
    key="$(trim "$key")"
    value="$(trim "$value")"

    # Remove one pair of outer quotes: "abc" -> abc,  'abc' -> abc
    if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi

    # Google also calls the Gemini key GOOGLE_API_KEY.
    if [[ "$key" == GOOGLE_API_KEY ]]; then
      key=GEMINI_API_KEY
    fi

    case "$key" in
      GEMINI_API_KEY|OSBUDDY_MODEL|OSBUDDY_MAX_STEPS)
        # Set it only if the environment did not set it already.
        # "${!key}" reads the variable whose name is stored in $key.
        if [[ -z "${!key:-}" ]]; then
          printf -v "$key" '%s' "$value"
        fi
        ;;
    esac
  done < "$file"
}


# ---------------------------------------------------------------------
# config_load
#   Reads the config file, then fills in a default for every setting
#   that is still empty.
# ---------------------------------------------------------------------
config_load() {
  config_read_file "$OSBUDDY_CONFIG_FILE"

  OSBUDDY_MODEL="${OSBUDDY_MODEL:-gemini-3.6-flash}"
  OSBUDDY_MAX_STEPS="${OSBUDDY_MAX_STEPS:-30}"
  OSBUDDY_YES="${OSBUDDY_YES:-0}"
  OSBUDDY_VERBOSE="${OSBUDDY_VERBOSE:-0}"
  OSBUDDY_API_BASE="${OSBUDDY_API_BASE:-https://generativelanguage.googleapis.com/v1beta}"
  OSBUDDY_GOAL=""
}


# ---------------------------------------------------------------------
# config_usage
#   Prints the help text.
# ---------------------------------------------------------------------
config_usage() {
  cat <<'EOF'
Usage:
  os-buddy                 open a chat (/reset, /help, /exit)
  os-buddy "goal"          complete one task, then exit
  os-buddy status          one dashboard for everything (no API key needed)
  os-buddy disk [PATH]     disk usage report (no API key needed)
  os-buddy health          system health report (no API key needed)
  os-buddy proc [find W | kill PID]   processes: top lists, search, stop
  os-buddy backup ACTION   create, list, verify, restore, schedule backups
  os-buddy users [add|lock|unlock|delete NAME]   accounts, admins, logins

Options:
  -y, --yes            approve all "ask" actions (blocked ones stay blocked)
  -m, --model M        Gemini model to use
  -n, --max-steps N    stop after N steps (default 30)
  -v, --verbose        show debug output
  -h, --help           show this help
      --version        show the version

Config file: .env in the project folder, else ~/.config/os-buddy/config
(KEY=VALUE lines, chmod 600)
EOF
}


# ---------------------------------------------------------------------
# config_usage_error MESSAGE
#   Prints an error and the help text, then exits with code 2.
# ---------------------------------------------------------------------
config_usage_error() {
  ui_error "$1"
  config_usage >&2
  exit 2
}


# ---------------------------------------------------------------------
# config_parse_args ARGUMENTS...
#   Turns command-line flags into settings. Every word that is not a
#   flag becomes part of the goal (OSBUDDY_GOAL).
# ---------------------------------------------------------------------
config_parse_args() {
  local words=()

  while (( $# > 0 )); do
    case "$1" in
      -y|--yes)
        OSBUDDY_YES=1
        ;;
      -v|--verbose)
        OSBUDDY_VERBOSE=1
        ;;
      -m|--model)
        if (( $# < 2 )); then
          config_usage_error "$1 needs a value"
        fi
        OSBUDDY_MODEL="$2"
        shift
        ;;
      -n|--max-steps)
        if [[ ! "${2:-}" =~ ^[1-9][0-9]*$ ]]; then
          config_usage_error "$1 needs a positive number"
        fi
        OSBUDDY_MAX_STEPS="$2"
        shift
        ;;
      -h|--help)
        config_usage
        exit 0
        ;;
      --version)
        echo "os-buddy $OSBUDDY_VERSION"
        exit 0
        ;;
      --)
        # Everything after "--" is part of the goal, even if it starts with "-".
        shift
        words+=("$@")
        break
        ;;
      -*)
        config_usage_error "unknown option: $1"
        ;;
      *)
        words+=("$1")
        ;;
    esac
    shift
  done

  OSBUDDY_GOAL="${words[*]}"      # all words joined with spaces
}
