#!/usr/bin/env bash
# src/admin/common.sh: shared rendering, portability, confirmation, and
# formatting helpers for standalone OS-Buddy admin scripts.
#
# Designed to work offline on both Linux and macOS (POSIX/Bash 3.2+ compatible).
# Reports go to stdout; diagnostic messages and prompts go to stderr.

if [[ -n "${_OSBUDDY_SRC_ADMIN_COMMON_LOADED:-}" ]]; then
  return 0
fi
_OSBUDDY_SRC_ADMIN_COMMON_LOADED=1

# ---- Standard exit codes ----
ADMIN_OK=0
ADMIN_ERR=1
ADMIN_USAGE=2
ADMIN_WARN=4
ADMIN_CRIT=5

# ---- Thresholds and runtime flags ----
: "${OSBUDDY_WARN_PCT:=70}"
: "${OSBUDDY_CRIT_PCT:=90}"
: "${ADMIN_YES:=0}"
: "${ADMIN_DRY_RUN:=0}"

# ---- Terminal capabilities (colors & box-drawing) ----
admin_init_display() {
  # Report colors (stdout)
  if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    VIZ_RED=$'\e[31m'
    VIZ_GREEN=$'\e[32m'
    VIZ_YELLOW=$'\e[33m'
    VIZ_CYAN=$'\e[36m'
    VIZ_DIM=$'\e[2m'
    VIZ_BOLD=$'\e[1m'
    VIZ_RESET=$'\e[0m'
  else
    VIZ_RED="" VIZ_GREEN="" VIZ_YELLOW="" VIZ_CYAN="" VIZ_DIM="" VIZ_BOLD="" VIZ_RESET=""
  fi

  # Diagnostic/prompt colors (stderr)
  if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
    UI_RED=$'\e[31m'
    UI_GREEN=$'\e[32m'
    UI_YELLOW=$'\e[33m'
    UI_BLUE=$'\e[34m'
    UI_DIM=$'\e[2m'
    UI_BOLD=$'\e[1m'
    UI_RESET=$'\e[0m'
  else
    UI_RED="" UI_GREEN="" UI_YELLOW="" UI_BLUE="" UI_DIM="" UI_BOLD="" UI_RESET=""
  fi

  # Box-drawing characters require UTF-8; otherwise fall back to ASCII.
  if [[ "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" == *[Uu][Tt][Ff]* ]]; then
    VIZ_H="─" VIZ_V="│" VIZ_FULL="█" VIZ_EMPTY="░"
    VIZ_TL="┌" VIZ_TR="┐" VIZ_BL="└" VIZ_BR="┘"
    VIZ_TM="┬" VIZ_BM="┴" VIZ_ML="├" VIZ_MR="┤" VIZ_MM="┼"
  else
    VIZ_H="-" VIZ_V="|" VIZ_FULL="#" VIZ_EMPTY="."
    VIZ_TL="+" VIZ_TR="+" VIZ_BL="+" VIZ_BR="+"
    VIZ_TM="+" VIZ_BM="+" VIZ_ML="+" VIZ_MR="+" VIZ_MM="+"
  fi
}
admin_init_display

# ---- Diagnostic messages (stderr) ----
admin_info()    { printf '%s==>%s %s\n'      "${UI_BLUE}"   "${UI_RESET}" "$*" >&2; }
admin_success() { printf '%sok:%s %s\n'      "${UI_GREEN}"  "${UI_RESET}" "$*" >&2; }
admin_warn()    { printf '%swarning:%s %s\n' "${UI_YELLOW}" "${UI_RESET}" "$*" >&2; }
admin_error()   { printf '%serror:%s %s\n'   "${UI_RED}"    "${UI_RESET}" "$*" >&2; }

# ---- Approval & confirmation (stderr) ----
admin_is_interactive() {
  [[ -t 0 && -t 2 ]]
}

# Ask yes/no. Returns 0 for yes, 1 for no.
# Accepts optional $2 approved flag (1 = pre-approved).
admin_confirm() {
  local question="$1" approved="${2:-0}" answer
  [[ "$approved" == 1 || "${ADMIN_YES:-0}" == 1 ]] && return 0
  if ! admin_is_interactive; then
    admin_error "no interactive terminal to confirm; pass --yes or set approved=1"
    return 1
  fi
  printf '%s%s%s [y/N] ' "${UI_BOLD}" "$question" "${UI_RESET}" >&2
  read -r answer || { echo >&2; return 1; }
  case "$answer" in
    y|Y|yes|Yes|YES) return 0 ;;
    *)               return 1 ;;
  esac
}

# Show a state-changing command, ask for confirmation (unless pre-approved or
# dry-run), and execute it.
# Usage: admin_exec "description" [approved_flag] -- command [args...]
# Or:    admin_exec "description" command [args...]
# Use ADMIN_SHOW="custom text" to override the displayed command string.
admin_exec() {
  local what="$1" approved=0 shown
  shift
  if [[ "${1:-}" == "--approved" ]]; then
    approved="${2:-0}"
    shift 2
  fi
  shown="${ADMIN_SHOW:-$(printf '%q ' "$@")}"
  printf '  %s%s%s\n    %s$ %s%s\n' "${VIZ_BOLD}" "$what" "${VIZ_RESET}" \
    "${VIZ_DIM}" "${shown% }" "${VIZ_RESET}"

  if [[ "${ADMIN_DRY_RUN:-0}" == 1 ]]; then
    viz_badge info "dry run: nothing was changed"
    return 0
  fi

  if ! admin_confirm "Run it?" "$approved"; then
    viz_badge info "cancelled, nothing was changed"
    return 1
  fi
  "$@"
}

# ---- Visual report helpers (stdout) ----
viz_width() {
  local w="${COLUMNS:-}"
  [[ "$w" =~ ^[0-9]+$ ]] || w="$(tput cols 2>/dev/null || true)"
  [[ "$w" =~ ^[0-9]+$ ]] || w=80
  (( w > 100 )) && w=100
  printf '%s' "$w"
}

viz_repeat() {
  local out="" i
  for (( i = 0; i < $2; i++ )); do out+="$1"; done
  printf '%s' "$out"
}

viz_len() {
  local s="$1" code
  for code in "$VIZ_RED" "$VIZ_GREEN" "$VIZ_YELLOW" "$VIZ_CYAN" \
              "$VIZ_DIM" "$VIZ_BOLD" "$VIZ_RESET"; do
    [[ -n "$code" ]] && s="${s//"$code"/}"
  done
  printf '%s' "${#s}"
}

viz_level_color() {
  if   (( $1 >= OSBUDDY_CRIT_PCT )); then printf '%s' "$VIZ_RED"
  elif (( $1 >= OSBUDDY_WARN_PCT )); then printf '%s' "$VIZ_YELLOW"
  else                                    printf '%s' "$VIZ_GREEN"
  fi
}

viz_level() {
  if   (( $1 >= OSBUDDY_CRIT_PCT )); then printf 'crit'
  elif (( $1 >= OSBUDDY_WARN_PCT )); then printf 'warn'
  else                                    printf 'ok'
  fi
}

viz_title() {
  local w line
  w="$(viz_width)"
  line="$(viz_repeat "$VIZ_H" "$w")"
  printf '%s%s%s\n' "$VIZ_CYAN" "$line" "$VIZ_RESET"
  printf '%s %s%s  %s%s  %s%s\n' "$VIZ_BOLD" "$1" "$VIZ_RESET" \
    "$VIZ_DIM" "$(uname -n)" "$(date '+%Y-%m-%d %H:%M:%S')" "$VIZ_RESET"
  printf '%s%s%s\n' "$VIZ_CYAN" "$line" "$VIZ_RESET"
}

viz_section() {
  local w rest
  w="$(viz_width)"
  rest=$(( w - ${#1} - 4 ))
  (( rest < 3 )) && rest=3
  printf '\n%s%s %s %s%s\n' "$VIZ_BOLD" "$VIZ_H$VIZ_H" "$1" \
    "$(viz_repeat "$VIZ_H" "$rest")" "$VIZ_RESET"
}

viz_bar() {
  local pct="$1" width="${2:-30}" full color
  (( pct < 0 )) && pct=0
  (( pct > 100 )) && pct=100
  full=$(( (pct * width + 50) / 100 ))
  color="$(viz_level_color "$pct")"
  printf '%s%s%s%s%s %3d%%' "$color" "$(viz_repeat "$VIZ_FULL" "$full")" \
    "$VIZ_DIM" "$(viz_repeat "$VIZ_EMPTY" $(( width - full )))" "$VIZ_RESET" "$pct"
}

viz_badge() {
  local color label
  case "$1" in
    ok)   color="$VIZ_GREEN"  label=" OK " ;;
    warn) color="$VIZ_YELLOW" label="WARN" ;;
    crit) color="$VIZ_RED"    label="CRIT" ;;
    *)    color="$VIZ_CYAN"   label="INFO" ;;
  esac
  printf '%s%s[%s]%s %s\n' "$color" "$VIZ_BOLD" "$label" "$VIZ_RESET" "$2"
}

viz_kv() {
  printf '  %s%-16s%s %s\n' "$VIZ_DIM" "$1" "$VIZ_RESET" "$2"
}

# Render tab-separated lines on stdin into a boxed table (first line = header).
viz_table() {
  local -a rows=() widths=() cells=()
  local line i n len cols=0 sep top mid bot

  while IFS= read -r line || [[ -n "$line" ]]; do
    rows+=("$line")
    IFS=$'\t' read -r -a cells <<< "$line"
    (( ${#cells[@]} > cols )) && cols=${#cells[@]}
    for (( i = 0; i < ${#cells[@]}; i++ )); do
      len="$(viz_len "${cells[i]}")"
      (( len > ${widths[i]:-0} )) && widths[i]=$len
    done
  done
  (( ${#rows[@]} == 0 )) && return 0

  top="$VIZ_TL" mid="$VIZ_ML" bot="$VIZ_BL"
  for (( i = 0; i < cols; i++ )); do
    sep="$(viz_repeat "$VIZ_H" $(( ${widths[i]:-0} + 2 )))"
    top+="$sep" mid+="$sep" bot+="$sep"
    if (( i < cols - 1 )); then
      top+="$VIZ_TM" mid+="$VIZ_MM" bot+="$VIZ_BM"
    fi
  done
  top+="$VIZ_TR" mid+="$VIZ_MR" bot+="$VIZ_BR"

  printf '%s%s%s\n' "$VIZ_DIM" "$top" "$VIZ_RESET"
  for (( n = 0; n < ${#rows[@]}; n++ )); do
    IFS=$'\t' read -r -a cells <<< "${rows[n]}"
    printf '%s%s%s' "$VIZ_DIM" "$VIZ_V" "$VIZ_RESET"
    for (( i = 0; i < cols; i++ )); do
      len="$(viz_len "${cells[i]:-}")"
      if (( n == 0 )); then
        printf ' %s%s%s' "$VIZ_BOLD" "${cells[i]:-}" "$VIZ_RESET"
      else
        printf ' %s' "${cells[i]:-}"
      fi
      printf '%*s %s%s%s' $(( ${widths[i]:-0} - len )) "" "$VIZ_DIM" "$VIZ_V" "$VIZ_RESET"
    done
    printf '\n'
    (( n == 0 )) && printf '%s%s%s\n' "$VIZ_DIM" "$mid" "$VIZ_RESET"
  done
  printf '%s%s%s\n' "$VIZ_DIM" "$bot" "$VIZ_RESET"
}

# ---- Portable data & formatting helpers ----
admin_upper() {
  printf '%s' "$1" | tr '[:lower:]' '[:upper:]'
}

admin_human_kb() {
  awk -v kb="${1:-0}" 'BEGIN {
    split("K M G T P", unit, " ")
    i = 1
    while (kb >= 1024 && i < 5) { kb /= 1024; i++ }
    printf (i == 1 ? "%d%s" : "%.1f%s"), kb, unit[i]
  }'
}

admin_human_age() {
  local s="${1:-0}"
  if   (( s >= 86400 )); then printf '%dd %dh' $(( s / 86400 )) $(( s % 86400 / 3600 ))
  elif (( s >= 3600 ));  then printf '%dh %dm' $(( s / 3600 )) $(( s % 3600 / 60 ))
  elif (( s >= 60 ));    then printf '%dm' $(( s / 60 ))
  else                        printf '%ds' "$s"
  fi
}

admin_cut() {
  local text="$1" n="$2"
  if (( ${#text} > n )); then printf '%s...' "${text:0:n-3}"; else printf '%s' "$text"; fi
}

admin_worse() {
  if (( $2 > $1 )); then printf '%s' "$2"; else printf '%s' "$1"; fi
}

admin_os_type() {
  uname -s
}

# Portable absolute path resolution (macOS older than 12.3 lacks readlink -f).
admin_abspath() {
  local target="$1"
  if [[ -d "$target" ]]; then
    (cd -P "$target" && pwd)
  else
    printf '%s/%s\n' "$(cd -P "$(dirname "$target")" && pwd)" "$(basename "$target")"
  fi
}

# Portable SHA-256 hash (Linux sha256sum, macOS shasum, OpenSSL fallback).
admin_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{ print $1 }'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$file" | awk '{ print $NF }'
  else
    admin_error "no SHA-256 tool found (sha256sum, shasum, or openssl)"
    return 1
  fi
}

# Portable file modification time in epoch seconds (GNU stat or BSD stat).
admin_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

# Portable epoch seconds -> "YYYY-MM-DD HH:MM" (BSD date -r or GNU date -d).
admin_format_epoch() {
  date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -d "@$1" '+%Y-%m-%d %H:%M'
}

# Parse shared --yes/-y and --dry-run/-n flags out of an argument list,
# storing remaining positional arguments in ADMIN_ARGS.
ADMIN_ARGS=()
admin_parse_flags() {
  local arg
  ADMIN_ARGS=()
  for arg in "$@"; do
    case "$arg" in
      -y|--yes)     ADMIN_YES=1 ;;
      -n|--dry-run) ADMIN_DRY_RUN=1 ;;
      *)            ADMIN_ARGS+=("$arg") ;;
    esac
  done
}
