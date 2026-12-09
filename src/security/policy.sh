# =====================================================================
# src/security/policy.sh
#
# Purpose:
#   Safety policy engine sitting between the AI planner and the OS.
#   Every shell command or action classified by check_safety receives one
#   of three verdicts:
#
#     ALLOW   Read-only / safe inspection commands (runs immediately)
#     ASK     State-modifying or sensitive actions (requires user [y/N])
#     BLOCK   Destructive or dangerous commands (always denied)
#
#   The policy fails closed: anything not positively verified as safe
#   defaults to ASK (or BLOCK if it matches a dangerous pattern).
#
# Usage:
#   source "src/security/policy.sh"
#   verdict="$(check_safety "ls -la")"
# =====================================================================

[[ -n "${_OSBUDDY_SECURITY_POLICY_LOADED:-}" ]] && return 0
_OSBUDDY_SECURITY_POLICY_LOADED=1

# ---------------------------------------------------------------------
# Safe read-only inspection commands.
# A shell command line receives ALLOW only if every pipeline/chain
# segment starts with one of these programs and passes flag checks.
# ---------------------------------------------------------------------
POLICY_READ_ONLY="ls cat head tail wc grep egrep fgrep df du ps uname whoami id date pwd uptime
free stat file which sort uniq cut echo printf find git
lsblk lscpu lsusb lspci lsmod blkid findmnt nproc getconf hostname w who groups
vmstat iostat mpstat ss netstat ip systemctl journalctl smartctl sysctl top
sw_vers vm_stat diskutil basename dirname realpath readlink tree tr column
dmesg lsof getent swapon arch md5sum sha1sum sha256sum diff cmp comm nl tac rev
paste fold strings jq"

# ---------------------------------------------------------------------
# Programs that must never be remembered under "always allow".
# Includes privilege escalators, destructive utilities, shells,
# command wrappers, script interpreters, and network/transfer tools.
# ---------------------------------------------------------------------
POLICY_NEVER_ALWAYS="sudo su doas rm dd mkfs mke2fs wipefs chmod chown chgrp
kill pkill killall shutdown reboot halt poweroff mv cp ln tee truncate shred
bash sh zsh dash ksh fish eval exec env command xargs nohup nice timeout
python python2 python3 perl ruby node php awk gawk sed
curl wget ssh scp sftp rsync nc ncat socat ftp
passwd chpasswd usermod userdel deluser useradd adduser chage visudo
systemctl service mount umount fdisk parted crontab at"

# ---------------------------------------------------------------------
# Sensitive paths/files. Reading or referencing these always requires
# user approval (ASK) so secrets are never leaked silently.
# ---------------------------------------------------------------------
POLICY_SENSITIVE_RE='(\.ssh|\.aws|\.gnupg|\.env([^[:alnum:]]|$)|/etc/shadow|/etc/gshadow|/etc/sudoers|id_rsa|id_ed25519|id_ecdsa|id_dsa|\.pem([^[:alnum:]]|$)|\.key([^[:alnum:]]|$)|\.p12([^[:alnum:]]|$)|\.pfx([^[:alnum:]]|$)|\.netrc|\.git-credentials|\.docker/config\.json|\.kube/config|os-buddy/config)'

# ---------------------------------------------------------------------
# Critical system files whose modification is always BLOCKED.
# ---------------------------------------------------------------------
POLICY_CRITICAL_PATHS_RE='/etc/(passwd|shadow|group|gshadow|sudoers|sudoers\.d|fstab|ld\.so\.preload|pam\.d|init\.d|systemd/system)|/boot/'

# ---------------------------------------------------------------------
# Harmless redirects that do not write persistent state:
# >/dev/null, 1>/dev/null, 2>/dev/null, &>/dev/null, 2>&1, 1>&2.
# ---------------------------------------------------------------------
POLICY_NULL_RE='^(.*)([[:space:]]|^)([12]?>|&>)[[:space:]]*/dev/null([[:space:]].*|$)'
POLICY_JOIN_RE='^(.*)([[:space:]]|^)(2>&1|1>&2)([[:space:]].*|$)'

# ---------------------------------------------------------------------
# Dangerous command patterns that are ALWAYS BLOCKED (even with --yes).
# Evaluated against both the raw command and a deobfuscated form.
# ---------------------------------------------------------------------
POLICY_BLOCK_RES=(
  # 1. rm targeting /, /*, ~, ~/, ~/*, $HOME, $HOME/*, or top-level system directories
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?rm[[:space:]]+([^;&|]*[[:space:]])?(/\*?|~(/\*?)?|(\$HOME|\$\{HOME\})(/\*?)?|/(etc|usr|bin|sbin|boot|lib|lib64|var|dev|proc|sys|root|home|opt|srv|run)(/\*?)?)([[:space:]]|[;&|]|$)'
  # 2. Filesystem formatting / block wiping / raw device shredding
  '(^|[^[:alnum:]_/])(/[^[:space:]]*/)?(mkfs(\.[[:alnum:]_]+)?|mke2fs|mkswap|wipefs|blkdiscard)([[:space:]]|[;&|]|$)'
  '(^|[^[:alnum:]_/])(/[^[:space:]]*/)?shred[[:space:]][^;&|]*/dev/(sd|hd|vd|nvme|mmcblk|xvd|loop|md|dm-|mapper|disk|sr|fd)'
  # 3. dd writing directly to raw block or kernel/memory devices
  '(^|[^[:alnum:]_/])(/[^[:space:]]*/)?dd[[:space:]][^;&|]*of=/dev/(sd|hd|vd|nvme|mmcblk|xvd|loop|md|dm-|mapper|disk|kmem|mem|port|sr|fd)'
  # 4. Redirecting or teeing output onto raw block or kernel/memory devices
  '(>[[:space:]]*|tee[[:space:]]+(-[ai]+[[:space:]]+)*)/dev/(sd|hd|vd|nvme|mmcblk|xvd|loop|md|dm-|mapper|disk|kmem|mem|port|sr|fd)'
  # 5. Fork bombs: classic :(){ :|:& };: or generic recursive background pipe function
  ':\(\)[[:space:]]*\{'
  '[[:alnum:]_]+[[:space:]]*\(\)[[:space:]]*\{[^}]*\|[^}]*&'
  # 6. Recursive chmod/chown/chgrp on / or top-level system directories
  '(^|[^[:alnum:]_/])(/[^[:space:]]*/)?(chmod|chown|chgrp)[[:space:]]+([^;&|]*[[:space:]])?(-[[:alpha:]]*R[[:alpha:]]*|--recursive)[[:space:]][^;&|]*[[:space:]](/|/\*|/(etc|usr|bin|sbin|boot|lib|lib64|var|dev|proc|sys|root|home)/?)([[:space:]]|[;&|]|$)'
  # 7. Modifying critical system files via redirect, tee, dd, or file mutators
  '(>[[:space:]]*|tee[[:space:]]+(-[ai]+[[:space:]]+)*|of=)(/etc/(passwd|shadow|group|gshadow|sudoers|sudoers\.d(/|$)|fstab|ld\.so\.preload|pam\.d(/|$)|init\.d(/|$)|systemd/system(/|$))|/boot/)'
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?(rm|mv|cp|truncate|shred|chmod|chown|chgrp|chattr|ln|sed[[:space:]]+[^;&|]*-i[^;&|]*)[[:space:]][^;&|]*(/etc/(passwd|shadow|group|gshadow|sudoers|sudoers\.d(/|$)|fstab|ld\.so\.preload|pam\.d(/|$))|/boot/)'
  # 8. Modifying or deleting the root account (including bare "sudo passwd")
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?(passwd|usermod|userdel|deluser|chage)([[:space:]][^;&|]*)?[[:space:]]root([[:space:]]|[;&|]|$)'
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?(sudo|doas)[[:space:]]+(-[[:alpha:]-]+[[:space:]]+)*passwd([[:space:]]+-[[:alpha:]]+)*([[:space:]]|[;&|]|$)'
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?chpasswd([[:space:]]|[;&|]|$)'
  # 9. Kernel sysrq trigger, pipe-to-shell RCE, or base64-decoded shell execution
  '>[[:space:]]*/proc/sysrq-trigger'
  '(curl|wget)[^|;&]*\|[[:space:]]*(sudo[[:space:]]+(-[[:alpha:]-]+[[:space:]]+)*)?(ba|z|da)?sh([[:space:]]|[;&|]|$)'
  'base64[[:space:]]+(-d|--decode)[^|;&]*\|[[:space:]]*(sudo[[:space:]]+(-[[:alpha:]-]+[[:space:]]+)*)?(ba|z|da)?sh([[:space:]]|[;&|]|$)'
  # 10. find deleting or executing rm on /, ~, $HOME, or top-level system directories
  '(^|[;&|[:space:]])(/[^[:space:]]*/)?find[[:space:]]+(/|/\*|~|~/|\$HOME|\$\{HOME\}|/(etc|usr|bin|sbin|boot|lib|lib64|var|dev|proc|sys|root|home)/?)([[:space:]]+[^;&|]*)?[[:space:]]-(delete|exec[[:space:]]+([^;&|]*[[:space:]])?rm)([[:space:]]|[;&|]|$)'
)

# ---------------------------------------------------------------------
# _policy_trim TEXT
#   Trims leading and trailing whitespace.
# ---------------------------------------------------------------------
_policy_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# ---------------------------------------------------------------------
# _policy_deobfuscate TEXT
#   Normalizes common shell obfuscation tricks (empty quotes ''/"",
#   backslash-escaped command letters like r\m, extra spaces/tabs) so
#   BLOCK patterns still match obfuscated commands.
# ---------------------------------------------------------------------
_policy_deobfuscate() {
  local s="$1"
  local sq="''"
  local dq='""'
  local i ch next out=""

  # Collapse empty quotes '' and ""
  s="${s//"$sq"/}"
  s="${s//"$dq"/}"

  # Strip backslashes before alphanumeric or / characters
  for (( i = 0; i < ${#s}; i++ )); do
    ch="${s:i:1}"
    if [[ "$ch" == '\' && $(( i + 1 )) -lt ${#s} ]]; then
      next="${s:i+1:1}"
      if [[ "$next" =~ [[:alnum:]/_-] ]]; then
        continue
      fi
    fi
    out+="$ch"
  done

  # Collapse tabs/newlines/runs of spaces for regex matching
  out="${out//$'\t'/ }"
  printf '%s' "$out"
}

# ---------------------------------------------------------------------
# _policy_normalize_command_paths TEXT
#   Normalizes path-like tokens containing /../, /./, or // inside a
#   command string so path-traversal tricks (e.g. "echo x > /tmp/../etc/passwd"
#   or "cat /tmp/../etc/shadow") are resolved before BLOCK/sensitive checks.
# ---------------------------------------------------------------------
_policy_normalize_command_paths() {
  local s="$1"
  local tok prefix path_part norm out="" first=1
  local -a tokens

  # Fast exit when no traversal/redundant-slash marker is present
  if [[ "$s" != */../* && "$s" != */./* && "$s" != *//* && "$s" != */.. ]]; then
    printf '%s' "$s"
    return 0
  fi

  # Split safely without pathname glob expansion
  read -r -a tokens <<< "$s"
  for tok in "${tokens[@]}"; do
    prefix=""
    path_part="$tok"
    if [[ "$tok" =~ ^(1?>|2?>|&>|>>|<)(/.*)$ ]]; then
      prefix="${BASH_REMATCH[1]}"
      path_part="${BASH_REMATCH[2]}"
    fi

    if [[ "$path_part" == /* && ( "$path_part" == */../* || "$path_part" == */./* || "$path_part" == *//* || "$path_part" == */.. ) ]]; then
      norm="${prefix}$(_policy_normalize_path "$path_part")"
    else
      norm="$tok"
    fi

    if (( first )); then
      out="$norm"
      first=0
    else
      out+=" $norm"
    fi
  done
  printf '%s' "$out"
}

# ---------------------------------------------------------------------
# _policy_normalize_path PATH
#   Pure-Bash path canonicalizer (portable across Linux/macOS without
#   requiring GNU realpath -m). Collapses repeated slashes, drops '.',
#   and resolves '..' segments to prevent path-traversal bypasses such
#   as /tmp/../etc/passwd.
# ---------------------------------------------------------------------
_policy_normalize_path() {
  local path="$1"
  local is_abs=0
  local part
  local -a raw_parts stack

  [[ "$path" == /* ]] && is_abs=1
  IFS='/' read -r -a raw_parts <<< "$path"

  for part in "${raw_parts[@]}"; do
    case "$part" in
      ""|".")
        continue
        ;;
      "..")
        if (( ${#stack[@]} > 0 )) && [[ "${stack[${#stack[@]}-1]}" != ".." ]]; then
          unset 'stack[${#stack[@]}-1]'
        elif (( ! is_abs )); then
          stack+=("..")
        fi
        ;;
      *)
        stack+=("$part")
        ;;
    esac
  done

  if (( is_abs )); then
    if (( ${#stack[@]} == 0 )); then
      printf '/'
    else
      local IFS='/'
      printf '/%s' "${stack[*]}"
    fi
  else
    if (( ${#stack[@]} == 0 )); then
      printf '.'
    else
      local IFS='/'
      printf '%s' "${stack[*]}"
    fi
  fi
}

# ---------------------------------------------------------------------
# _policy_resolve_real_path PATH
#   Portable symlink & directory resolver (no GNU readlink -f needed).
#   Follows symlink hops (up to 10) and resolves existing parent
#   directories via cd -P / pwd -P, falling back to
#   _policy_normalize_path when paths do not yet exist.
# ---------------------------------------------------------------------
_policy_resolve_real_path() {
  local p="${1:-}"
  local hops=0 dir base dir_real link_target

  [[ -n "$p" ]] || return 1
  if [[ "$p" == "~" ]]; then
    p="$HOME"
  elif [[ "$p" == "~/"* ]]; then
    p="$HOME/${p#~/}"
  fi

  while (( hops < 10 )); do
    if [[ -L "$p" ]]; then
      link_target="$(readlink "$p" 2>/dev/null || true)"
      [[ -n "$link_target" ]] || break
      if [[ "$link_target" == /* ]]; then
        p="$link_target"
      else
        p="$(dirname "$p")/$link_target"
      fi
      hops=$(( hops + 1 ))
      continue
    fi
    if [[ -d "$p" ]]; then
      dir_real="$(cd -P "$p" 2>/dev/null && pwd -P)" || break
      printf '%s' "$dir_real"
      return 0
    fi
    dir="$(dirname "$p")"
    base="$(basename "$p")"
    if [[ -d "$dir" ]]; then
      dir_real="$(cd -P "$dir" 2>/dev/null && pwd -P)" || break
      if [[ "$dir_real" == "/" ]]; then
        printf '/%s' "$base"
      else
        printf '%s/%s' "$dir_real" "$base"
      fi
      return 0
    fi
    break
  done

  _policy_normalize_path "$p"
}

# ---------------------------------------------------------------------
# _policy_unwrap_action INPUT
#   Unwraps structured tool prefixes used by src/tools/ (e.g.
#   "run_command: ls -la" -> "ls -la"). Leaves other inputs unchanged.
# ---------------------------------------------------------------------
_policy_unwrap_action() {
  local input
  input="$(_policy_trim "${1:-}")"
  if [[ "$input" == run_command:* ]]; then
    _policy_trim "${input#run_command:}"
  else
    printf '%s' "$input"
  fi
}

# ---------------------------------------------------------------------
# policy_in_list WORD LIST
#   Returns 0 if WORD is present in whitespace/newline-separated LIST.
# ---------------------------------------------------------------------
policy_in_list() {
  local word="$1"
  local list=" ${2//$'\n'/ } "
  [[ -n "$word" && "$list" == *" $word "* ]]
}

# ---------------------------------------------------------------------
# policy_is_sensitive TEXT
#   Returns 0 if TEXT references sensitive credentials or private files
#   (including via path traversal or symlinks).
# ---------------------------------------------------------------------
policy_is_sensitive() {
  local raw="$1"
  local norm real
  [[ "$raw" =~ $POLICY_SENSITIVE_RE ]] && return 0
  if [[ "$raw" == */../* || "$raw" == */./* || "$raw" == *//* ]]; then
    norm="$(_policy_normalize_path "$raw")"
    [[ "$norm" =~ $POLICY_SENSITIVE_RE ]] && return 0
  fi
  if [[ -e "$raw" || -L "$raw" ]]; then
    real="$(_policy_resolve_real_path "$raw")"
    [[ "$real" =~ $POLICY_SENSITIVE_RE ]] && return 0
  fi
  return 1
}

# ---------------------------------------------------------------------
# policy_is_critical_path PATH
#   Returns 0 if PATH (after traversal normalization, symlink resolution,
#   and checking OSBUDDY_PROTECTED_PATHS) points to a critical system
#   or protected location.
# ---------------------------------------------------------------------
policy_is_critical_path() {
  local raw="$1"
  local norm real prot prot_norm prot_real
  local -a extra_paths

  norm="$(_policy_normalize_path "$raw")"
  real="$(_policy_resolve_real_path "$raw")"
  [[ "$norm" =~ $POLICY_CRITICAL_PATHS_RE || "$real" =~ $POLICY_CRITICAL_PATHS_RE ]] && return 0

  if [[ -n "${OSBUDDY_PROTECTED_PATHS:-}" ]]; then
    IFS=':' read -r -a extra_paths <<< "$OSBUDDY_PROTECTED_PATHS"
    for prot in "${extra_paths[@]}"; do
      [[ -n "$prot" ]] || continue
      prot_norm="$(_policy_normalize_path "$prot")"
      prot_real="$(_policy_resolve_real_path "$prot")"
      if [[ "$norm" == "$prot_norm" || "$norm" == "$prot_norm/"* || \
            "$real" == "$prot_real" || "$real" == "$prot_real/"* ]]; then
        return 0
      fi
    done
  fi
  return 1
}

# ---------------------------------------------------------------------
# policy_mask_quotes COMMAND
#   Replaces safe single- and double-quoted literals with "Q" so a pipe
#   or semicolon inside quotes is not treated as a shell operator.
#   - Single-quoted strings: always literal in bash -> replaced with Q.
#   - Double-quoted strings containing $ or ` may expand/execute code ->
#     kept visible so later checks catch $( ) and backticks.
#   - Unclosed quotes or $'...' ANSI-C quotes are kept visible to fail
#     closed.
# ---------------------------------------------------------------------
policy_mask_quotes() {
  local text="$1"
  local result=""
  local quote=""
  local quoted=""
  local i char next

  for (( i = 0; i < ${#text}; i++ )); do
    char="${text:i:1}"

    if [[ -z "$quote" ]]; then
      # Keep $'...' ANSI-C quotes visible (they can encode \x72\x6d)
      if [[ "$char" == '$' && $(( i + 1 )) -lt ${#text} && "${text:i+1:1}" == "'" ]]; then
        result+="$char'"
        i=$(( i + 2 ))
        while (( i < ${#text} )); do
          char="${text:i:1}"
          result+="$char"
          if [[ "$char" == '\' && $(( i + 1 )) -lt ${#text} ]]; then
            i=$(( i + 1 ))
            result+="${text:i:1}"
          elif [[ "$char" == "'" ]]; then
            break
          fi
          i=$(( i + 1 ))
        done
        continue
      fi

      # Preserve backslash-escaped characters outside quotes
      if [[ "$char" == '\' && $(( i + 1 )) -lt ${#text} ]]; then
        next="${text:i+1:1}"
        result+="$char$next"
        i=$(( i + 1 ))
        continue
      fi

      if [[ "$char" == "'" || "$char" == '"' ]]; then
        quote="$char"
        quoted="$char"
      else
        result+="$char"
      fi
    elif [[ "$quote" == "'" ]]; then
      quoted+="$char"
      if [[ "$char" == "'" ]]; then
        result+="Q"
        quote=""
        quoted=""
      fi
    else
      # Inside double quotes: handle \" and \\ escapes
      if [[ "$char" == '\' && $(( i + 1 )) -lt ${#text} ]]; then
        next="${text:i+1:1}"
        quoted+="$char$next"
        i=$(( i + 1 ))
        continue
      fi
      quoted+="$char"
      if [[ "$char" == '"' ]]; then
        if [[ "$quoted" == *'$'* || "$quoted" == *'`'* ]]; then
          result+="$quoted"
        else
          result+="Q"
        fi
        quote=""
        quoted=""
      fi
    fi
  done

  if [[ -n "$quote" ]]; then
    # Unclosed quote: append marker so caller fails closed
    result+="$quoted"
  fi
  printf '%s' "$result"
}

# ---------------------------------------------------------------------
# _policy_has_unclosed_quote COMMAND
#   Returns 0 if COMMAND has an unclosed single or double quote.
# ---------------------------------------------------------------------
_policy_has_unclosed_quote() {
  local text="$1"
  local quote=""
  local i char

  for (( i = 0; i < ${#text}; i++ )); do
    char="${text:i:1}"
    if [[ -z "$quote" ]]; then
      if [[ "$char" == '\' && $(( i + 1 )) -lt ${#text} ]]; then
        i=$(( i + 1 ))
        continue
      fi
      if [[ "$char" == "'" || "$char" == '"' ]]; then
        quote="$char"
      fi
    elif [[ "$quote" == "'" ]]; then
      if [[ "$char" == "'" ]]; then
        quote=""
      fi
    else
      if [[ "$char" == '\' && $(( i + 1 )) -lt ${#text} ]]; then
        i=$(( i + 1 ))
        continue
      fi
      if [[ "$char" == '"' ]]; then
        quote=""
      fi
    fi
  done

  [[ -n "$quote" ]]
}

# ---------------------------------------------------------------------
# policy_strip_harmless COMMAND
#   Strips harmless redirects (>/dev/null, 1>/dev/null, 2>/dev/null,
#   &>/dev/null, 2>&1, 1>&2).
# ---------------------------------------------------------------------
policy_strip_harmless() {
  local text="$1"

  while [[ "$text" =~ $POLICY_NULL_RE ]]; do
    text="${BASH_REMATCH[1]} ${BASH_REMATCH[4]}"
  done
  while [[ "$text" =~ $POLICY_JOIN_RE ]]; do
    text="${BASH_REMATCH[1]} ${BASH_REMATCH[4]}"
  done
  printf '%s' "$text"
}

# ---------------------------------------------------------------------
# policy_segment_read_only SIMPLE_COMMAND
#   Returns 0 if a single simple command (no pipes/chains/redirects)
#   only reads information.
# ---------------------------------------------------------------------
policy_segment_read_only() {
  local segment="$1"
  local program rest

  read -r program rest <<< "$segment"
  if [[ -z "$program" ]]; then
    return 1
  fi

  if ! policy_in_list "$program" "$POLICY_READ_ONLY"; then
    return 1
  fi

  case "$program" in
    find)
      [[ " $rest " =~ [[:space:]]-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)([[:space:]=]|$) ]] && return 1 ;;
    sort)
      [[ " $rest " =~ [[:space:]](-o|--output) ]] && return 1 ;;
    date)
      [[ " $rest " =~ [[:space:]](-s|--set) ]] && return 1 ;;
    git)
      [[ "$rest" =~ ^(status|log|diff|show|rev-parse|ls-files)([[:space:]]|$) ]] || return 1
      [[ " $rest " =~ [[:space:]](--output|--ext-diff|--textconv)([[:space:]=]|$) ]] && return 1 ;;
    tree)
      [[ " $rest " =~ [[:space:]]-o([[:space:]]|$) ]] && return 1 ;;
    swapon)
      [[ "$rest" =~ ^(--show|-s|--summary)([[:space:]=]|$) ]] || return 1 ;;
    ss)
      [[ " $rest " =~ [[:space:]](-K|--kill)([[:space:]]|$) ]] && return 1 ;;
    hostname)
      [[ -z "$rest" || ( "$rest" == -* && ! " $rest " =~ [[:space:]](-F|-b|--file|--boot)([[:space:]]|$) ) ]] || return 1 ;;
    ip)
      [[ " $rest " =~ [[:space:]](add|del|delete|set|flush|change|replace|append|netns|-b|-batch)([[:space:]=]|$) ]] && return 1 ;;
    systemctl)
      [[ "$rest" =~ ^(status|list-units|list-unit-files|list-timers|list-sockets|is-active|is-enabled|is-failed|show|--failed)([[:space:]]|$) ]] || return 1 ;;
    journalctl)
      [[ " $rest " =~ [[:space:]](--vacuum|--rotate|--flush|--relinquish-var|--sync|--update-catalog) ]] && return 1 ;;
    smartctl)
      [[ " $rest " =~ [[:space:]](-t|--test|-s|--smart|-o|--offlineauto|-S|--saveauto|-X|--abort) ]] && return 1 ;;
    sysctl)
      [[ " $rest " =~ [[:space:]](-w|--write|-p|--load) || "$rest" == *=* ]] && return 1 ;;
    top)
      [[ " $rest " =~ [[:space:]](-b|-l)[[:space:]0-9] ]] || return 1 ;;
    diskutil)
      [[ "$rest" =~ ^(list|info|apfs[[:space:]]+list)([[:space:]]|$) ]] || return 1 ;;
    dmesg)
      [[ " $rest " =~ [[:space:]](-c|-C|--clear|--read-clear|-n|--console-level|-D|-E|-F) ]] && return 1 ;;
  esac

  return 0
}

# ---------------------------------------------------------------------
# policy_check_read PATH
#   Classifies a file-read action. Prints: ALLOW or ASK.
# ---------------------------------------------------------------------
policy_check_read() {
  local path="$1"
  if policy_is_sensitive "$path"; then
    printf 'ASK\n'
  else
    printf 'ALLOW\n'
  fi
}

# ---------------------------------------------------------------------
# policy_check_write PATH
#   Classifies a file-write or file-edit action.
#   Critical system files return BLOCK; all other paths return ASK.
# ---------------------------------------------------------------------
policy_check_write() {
  local path="$1"
  if policy_is_critical_path "$path"; then
    printf 'BLOCK\n'
  else
    printf 'ASK\n'
  fi
}

# ---------------------------------------------------------------------
# check_safety COMMAND_OR_ACTION
#   Primary classification entrypoint for the AI-to-OS policy gate.
#   Prints exactly one verdict to stdout and returns 0:
#     ALLOW   - Safe read-only inspection
#     ASK     - State-modifying, sensitive, or unknown action
#     BLOCK   - Destructive or critical-system-compromising command
# ---------------------------------------------------------------------
check_safety() {
  local command_line
  command_line="$(_policy_trim "${1:-}")"
  local deobfuscated pattern text part
  local -a parts

  # Fail closed on empty input
  if [[ -z "$command_line" ]]; then
    printf 'ASK\n'
    return 0
  fi

  # Handle structured action forms from both direct calls and src/tools/ hooks
  # (e.g., "run_command: ls", "write_file: /path", "write_file /path")
  case "$command_line" in
    run_command:*)
      command_line="$(_policy_trim "${command_line#run_command:}")"
      if [[ -z "$command_line" ]]; then
        printf 'ASK\n'
        return 0
      fi
      ;;
    write_file:*|edit_file:*)
      policy_check_write "$(_policy_trim "${command_line#*:}")"
      return 0
      ;;
    read_file:*|list_dir:*|search_text:*)
      policy_check_read "$(_policy_trim "${command_line#*:}")"
      return 0
      ;;
    write_file[[:space:]]*|edit_file[[:space:]]*)
      policy_check_write "$(_policy_trim "${command_line#* }")"
      return 0
      ;;
    read_file[[:space:]]*|list_dir[[:space:]]*|search_text[[:space:]]*)
      policy_check_read "$(_policy_trim "${command_line#* }")"
      return 0
      ;;
  esac

  # Step 1: Dangerous/destructive patterns -> BLOCK (raw, deobfuscated, and path-normalized)
  deobfuscated="$(_policy_deobfuscate "$command_line")"
  local path_normalized
  path_normalized="$(_policy_normalize_command_paths "$deobfuscated")"
  for pattern in "${POLICY_BLOCK_RES[@]}"; do
    if [[ "$command_line" =~ $pattern || "$deobfuscated" =~ $pattern || "$path_normalized" =~ $pattern ]]; then
      printf 'BLOCK\n'
      return 0
    fi
  done

  if [[ -n "${OSBUDDY_BLOCK_PATTERNS:-}" ]]; then
    while IFS= read -r pattern || [[ -n "$pattern" ]]; do
      [[ -n "$pattern" ]] || continue
      if [[ "$command_line" =~ $pattern || "$deobfuscated" =~ $pattern || "$path_normalized" =~ $pattern ]]; then
        printf 'BLOCK\n'
        return 0
      fi
    done <<< "$OSBUDDY_BLOCK_PATTERNS"
  fi

  # Step 2: Sensitive paths or credentials -> ASK
  if policy_is_sensitive "$command_line" || policy_is_sensitive "$path_normalized"; then
    printf 'ASK\n'
    return 0
  fi

  # Unclosed quotes fail closed -> ASK
  if _policy_has_unclosed_quote "$command_line"; then
    printf 'ASK\n'
    return 0
  fi

  # Step 3: Mask safe quoted strings and strip harmless redirects
  text="$(policy_mask_quotes "$command_line")"
  text="$(policy_strip_harmless "$text")"

  # Step 4: Any remaining redirection, substitution, subshell, brace group,
  # ANSI-C quoting, or newline fails closed -> ASK
  if [[ "$text" == *[\>\<\`\(\)\{\}]* || "$text" == *'$('* || "$text" == *"\$'"* || "$text" == *$'\n'* || "$text" == *$'\r'* ]]; then
    printf 'ASK\n'
    return 0
  fi

  # Step 5: Normalize command chains and pipes into ';' and verify every segment
  text="${text//&&/;}"
  text="${text//||/;}"
  text="${text//|/;}"

  # Stray '&' or empty/dangling separator (leading, trailing, consecutive ';') -> ASK
  if [[ "$text" == *'&'* || "$text" =~ (^|;)[[:space:]]*(;|$) ]]; then
    printf 'ASK\n'
    return 0
  fi

  IFS=';' read -r -a parts <<< "$text"
  if (( ${#parts[@]} == 0 )); then
    printf 'ASK\n'
    return 0
  fi

  for part in "${parts[@]}"; do
    if ! policy_segment_read_only "$part"; then
      printf 'ASK\n'
      return 0
    fi
  done

  printf 'ALLOW\n'
  return 0
}

# ---------------------------------------------------------------------
# policy_program COMMAND
#   Extracts the primary program name, skipping sudo/doas and flags.
# ---------------------------------------------------------------------
policy_program() {
  local cmd program rest
  cmd="$(_policy_unwrap_action "${1:-}")"
  read -r program rest <<< "$cmd"

  if [[ "$program" == sudo || "$program" == doas ]]; then
    while [[ "$rest" == -* ]]; do
      read -r _ rest <<< "$rest"
    done
    read -r program rest <<< "$rest"
  fi
  printf '%s' "${program##*/}"
}

# ---------------------------------------------------------------------
# policy_can_always COMMAND
#   Returns 0 if "always allow for this session" may be offered for
#   COMMAND. Disabled for file write/edit actions, chained/piped/
#   redirected commands, and any program in POLICY_NEVER_ALWAYS.
# ---------------------------------------------------------------------
policy_can_always() {
  local command_line
  command_line="$(_policy_unwrap_action "${1:-}")"
  local text program

  if [[ -z "$command_line" ]] || _policy_has_unclosed_quote "$command_line"; then
    return 1
  fi

  case "$command_line" in
    write_file:*|write_file[[:space:]]*|edit_file:*|edit_file[[:space:]]*|read_file:*|read_file[[:space:]]*|list_dir:*|list_dir[[:space:]]*|search_text:*|search_text[[:space:]]*)
      return 1
      ;;
  esac

  text="$(policy_mask_quotes "$command_line")"
  if [[ "$text" == *[\;\&\|\>\<\`\(\)\{\}]* || "$text" == *'$('* || "$text" == *$'\n'* ]]; then
    return 1
  fi

  read -r program _ <<< "$command_line"
  if policy_in_list "${program##*/}" "$POLICY_NEVER_ALWAYS"; then
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------
# policy_explain COMMAND_OR_ACTION
#   Prints a concise plain-English explanation of the policy verdict.
# ---------------------------------------------------------------------
policy_explain() {
  local raw="${1:-}"
  local command_line verdict text

  verdict="$(check_safety "$raw")"
  command_line="$(_policy_unwrap_action "$raw")"
  case "$verdict" in
    BLOCK)
      printf 'blocked: matches a destructive or critical-system policy rule\n'
      ;;
    ALLOW)
      printf 'allowed: read-only inspection only\n'
      ;;
    *)
      text="$(policy_strip_harmless "$(policy_mask_quotes "$command_line")")"
      if policy_is_sensitive "$command_line"; then
        printf 'references sensitive credentials or private configuration\n'
      elif [[ "$command_line" =~ (^|[;&|[:space:]])(sudo|doas)[[:space:]] ]]; then
        printf 'executes with elevated privileges\n'
      elif [[ "$text" == *[\>\<]* ]]; then
        printf 'redirects I/O and may create or overwrite files\n'
      elif [[ "$text" == *'$('* || "$text" == *'`'* ]]; then
        printf 'contains command substitution\n'
      elif [[ "$command_line" == write_file* || "$command_line" == edit_file* ]]; then
        printf 'modifies a file on disk\n'
      else
        printf "'%s' is not on the read-only allowlist and may alter system state\n" "$(policy_program "$command_line")"
      fi
      ;;
  esac
}

# ---------------------------------------------------------------------
# policy_list_rules [--json]
#   Prints a summary of active policy rules, allowlist, never-always
#   guardrails, and custom configured protections.
# ---------------------------------------------------------------------
policy_list_rules() {
  local mode="${1:-text}"
  local ro_count=0 na_count=0 blk_count="${#POLICY_BLOCK_RES[@]}"
  local prot_count=0 custom_blk_count=0
  local -a ro_arr na_arr extra_arr
  local item

  read -r -a ro_arr <<< "${POLICY_READ_ONLY//$'\n'/ }"
  ro_count="${#ro_arr[@]}"

  read -r -a na_arr <<< "${POLICY_NEVER_ALWAYS//$'\n'/ }"
  na_count="${#na_arr[@]}"

  if [[ -n "${OSBUDDY_PROTECTED_PATHS:-}" ]]; then
    IFS=':' read -r -a extra_arr <<< "$OSBUDDY_PROTECTED_PATHS"
    for item in "${extra_arr[@]}"; do
      [[ -n "$item" ]] && prot_count=$(( prot_count + 1 ))
    done
  fi

  if [[ -n "${OSBUDDY_BLOCK_PATTERNS:-}" ]]; then
    while IFS= read -r item || [[ -n "$item" ]]; do
      [[ -n "$item" ]] && custom_blk_count=$(( custom_blk_count + 1 ))
    done <<< "$OSBUDDY_BLOCK_PATTERNS"
  fi

  if [[ "$mode" == "--json" ]]; then
    if command -v jq >/dev/null 2>&1; then
      jq -n \
        --argjson read_only_count "$ro_count" \
        --argjson never_always_count "$na_count" \
        --argjson block_rule_count "$blk_count" \
        --argjson protected_path_count "$prot_count" \
        --argjson custom_block_count "$custom_blk_count" \
        --arg read_only "${POLICY_READ_ONLY//$'\n'/ }" \
        --arg never_always "${POLICY_NEVER_ALWAYS//$'\n'/ }" \
        '{
          read_only_count: $read_only_count,
          never_always_count: $never_always_count,
          block_rule_count: $block_rule_count,
          protected_path_count: $protected_path_count,
          custom_block_count: $custom_block_count,
          read_only: ($read_only | split(" ") | map(select(length > 0))),
          never_always: ($never_always | split(" ") | map(select(length > 0)))
        }'
    else
      printf '{"read_only_count":%d,"never_always_count":%d,"block_rule_count":%d,"protected_path_count":%d,"custom_block_count":%d}\n' \
        "$ro_count" "$na_count" "$blk_count" "$prot_count" "$custom_blk_count"
    fi
  else
    printf 'Policy rules: read_only=%d never_always=%d block_rules=%d protected_paths=%d custom_blocks=%d\n' \
      "$ro_count" "$na_count" "$blk_count" "$prot_count" "$custom_blk_count"
  fi
}
