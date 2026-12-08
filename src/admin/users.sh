#!/usr/bin/env bash
# src/admin/users.sh: standalone user management script for OS-Buddy.
# Works offline on Linux (standard + BusyBox/Alpine) and macOS.
#
# Usage:
#   users.sh [info NAME | add NAME [--admin] [--shell PATH] [--home PATH] | lock NAME | unlock NAME | delete NAME] [--json] [--yes] [--dry-run] [-h|--help]

set -u
set -o pipefail

if [[ -z "${_OSBUDDY_SRC_ADMIN_USERS_LOADED:-}" ]]; then
  _OSBUDDY_SRC_ADMIN_USERS_LOADED=1

  _USERS_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/admin/common.sh
  source "$_USERS_DIR/common.sh"

  users_usage() {
    cat <<'EOF'
Usage: users.sh [ACTION NAME] [--admin] [--shell PATH] [--home PATH] [--json] [--yes] [--dry-run]

  (nothing)       people accounts, administrators, who is logged in
  info NAME       detailed profile for one user (UID, groups, home, lock, processes)
  add NAME        create an account with a home folder (--admin, --shell, --home)
  lock NAME       block logins for the account (files are kept)
  unlock NAME     allow logins again
  delete NAME     remove the account; the home folder is KEPT

  -j, --json      emit machine-readable JSON output (overview and info)

Changes need sudo/root. root, your own account and system accounts are protected.
Exit code: 0 done, 1 error or refused, 2 usage error.
EOF
  }

  # ---- inspection ----

  users_uid_min() {
    if [[ "$(admin_os_type)" == Darwin ]]; then
      echo 500
    else
      awk '$1 == "UID_MIN" { print $2; found = 1 } END { if (!found) print 1000 }' /etc/login.defs 2>/dev/null ||
        echo 1000
    fi
  }

  users_all() {
    local u uid
    if [[ "$(admin_os_type)" == Darwin ]]; then
      dscl . -list /Users UniqueID 2>/dev/null | while read -r u uid; do
        [[ -n "$u" && "$u" != _* ]] || continue
        printf '%s\t%s\t%s\t%s\n' "$u" "$uid" \
          "$(dscl . -read "/Users/$u" NFSHomeDirectory 2>/dev/null | awk '{ print $2 }')" \
          "$(dscl . -read "/Users/$u" UserShell 2>/dev/null | awk '{ print $2 }')"
      done
    else
      { getent passwd 2>/dev/null || cat /etc/passwd; } |
        awk -F: -v OFS='\t' '{ print $1, $3, $6, $7 }'
    fi
  }

  users_people() {
    users_all | awk -F'\t' -v min="$(users_uid_min)" '$2 == 0 || ($2 >= min && $2 < 65534)'
  }

  users_admins() {
    local g
    if [[ "$(admin_os_type)" == Darwin ]]; then
      dscl . -read /Groups/admin GroupMembership 2>/dev/null | tr ' ' '\n' | sed 1d
    else
      for g in sudo wheel admin; do
        { getent group "$g" 2>/dev/null || grep "^$g:" /etc/group 2>/dev/null || true; } |
          cut -d: -f4 | tr ',' '\n'
      done
    fi | grep -v '^$' | sort -u || true
  }

  users_exists() {
    id "$1" >/dev/null 2>&1
  }

  # Best-effort check whether an account is locked (returns 0 if locked, 1 otherwise).
  users_is_locked() {
    local name="$1" state auth
    if [[ "$(admin_os_type)" == Darwin ]]; then
      auth="$(dscl . -read "/Users/$name" AuthenticationAuthority 2>/dev/null || true)"
      [[ "$auth" == *DisabledUser* ]] && return 0
      return 1
    fi
    if command -v passwd >/dev/null 2>&1; then
      state="$(passwd -S "$name" 2>/dev/null | awk '{ print $2 }' || true)"
      [[ "$state" == L || "$state" == LK ]] && return 0
    fi
    if [[ -r /etc/shadow ]]; then
      state="$(awk -F: -v u="$name" '$1 == u { print substr($2, 1, 1); exit }' /etc/shadow 2>/dev/null || true)"
      [[ "$state" == "!" ]] && return 0
    fi
    return 1
  }

  USERS_SUDO=()
  users_set_sudo() {
    USERS_SUDO=()
    (( EUID == 0 )) || USERS_SUDO=(sudo)
  }

  users_admin_group() {
    if getent group sudo >/dev/null 2>&1 || grep -q '^sudo:' /etc/group 2>/dev/null; then
      echo sudo
    else
      echo wheel
    fi
  }

  users_who_table() {
    local rows
    rows="$(who 2>/dev/null | awk -v OFS='\t' '{
      from = "local"
      if (match($0, /\(.*\)/)) from = substr($0, RSTART + 1, RLENGTH - 2)
      since = $3 " " $4; if ($5 !~ /^\(/ && $5 != "") since = since " " $5
      print $1, $2, since, from
    }' || true)"
    if [[ -z "$rows" ]]; then
      viz_badge info "nobody is logged in on a terminal"
      return 0
    fi
    rows="$(while IFS=$'\t' read -r u t s f; do
      [[ -n "$u" ]] || continue
      [[ "$u" =~ ^[0-9]+$ ]] && u="$(id -nu "$u" 2>/dev/null || echo "$u")"
      printf '%s\t%s\t%s\t%s\n' "$u" "$t" "$s" "$f"
    done <<< "$rows")"
    printf 'User\tTerminal\tSince\tFrom\n%s\n' "$rows" | viz_table
  }

  users_overview() {
    local name uid home shell admins admin_line status rows="" is_locked is_adm is_super
    local -a json_people=() json_admins=() json_who=()
    admins="$(users_admins)"
    admin_line="$(printf '%s' "$admins" | tr '\n' ' ')"
    admin_line="${admin_line% }"

    while IFS=$'\t' read -r name uid home shell; do
      [[ -n "$name" ]] || continue
      status="active"
      is_locked=false is_adm=false is_super=false
      [[ "$shell" == */nologin || "$shell" == */false ]] && status="no login"
      if users_is_locked "$name"; then
        status="$status, ${VIZ_RED}locked${VIZ_RESET}"
        is_locked=true
      fi
      if grep -qx "$name" <<< "$admins"; then
        status="$status, ${VIZ_YELLOW}admin${VIZ_RESET}"
        is_adm=true
      fi
      if (( uid == 0 )); then
        status="${VIZ_YELLOW}superuser${VIZ_RESET}"
        is_super=true
      fi
      json_people+=("$(admin_json_object \
        "$(admin_json_kv name "$name")" \
        "$(admin_json_kv uid "$uid" num)" \
        "$(admin_json_kv home "$home")" \
        "$(admin_json_kv shell "${shell:--}")" \
        "$(admin_json_kv locked "$is_locked" bool)" \
        "$(admin_json_kv admin "$is_adm" bool)" \
        "$(admin_json_kv superuser "$is_super" bool)")")
      [[ "$name" == "$(id -un)" ]] && name="$name (you)"
      rows+="$name"$'\t'"$uid"$'\t'"$home"$'\t'"${shell:--}"$'\t'"$status"$'\n'
    done < <(users_people)

    if (( ${ADMIN_JSON:-0} == 1 )); then
      local a u t s f all_cnt
      all_cnt="$(users_all | grep -c . || true)"
      for a in $admins; do
        json_admins+=("$(admin_json_escape "$a")")
      done
      while IFS=$'\t' read -r u t s f; do
        [[ -n "$u" ]] || continue
        json_who+=("$(admin_json_object \
          "$(admin_json_kv user "$u")" \
          "$(admin_json_kv terminal "$t")" \
          "$(admin_json_kv since "$s")" \
          "$(admin_json_kv from "$f")")")
      done < <(who 2>/dev/null | awk -v OFS='\t' '{
        from = "local"
        if (match($0, /\(.*\)/)) from = substr($0, RSTART + 1, RLENGTH - 2)
        since = $3 " " $4; if ($5 !~ /^\(/ && $5 != "") since = since " " $5
        print $1, $2, since, from
      }' || true)
      admin_json_object \
        "$(admin_json_kv people "$(admin_json_array ${json_people[@]+"${json_people[@]}"})" raw)" \
        "$(admin_json_kv all_accounts "$all_cnt" num)" \
        "$(admin_json_kv administrators "$(admin_json_array ${json_admins[@]+"${json_admins[@]}"})" raw)" \
        "$(admin_json_kv logged_in "$(admin_json_array ${json_who[@]+"${json_who[@]}"})" raw)"
      printf '\n'
      return 0
    fi

    viz_title "Users"
    viz_section "Accounts for people"
    printf 'User\tUID\tHome\tShell\tStatus\n%s' "$rows" | viz_table
    viz_kv "All accounts" "$(users_all | grep -c . || true) (including system accounts)"
    viz_kv "Administrators" "${admin_line:-none}"

    viz_section "Logged in now"
    users_who_table

    if command -v last >/dev/null 2>&1; then
      viz_section "Recent logins"
      { last -n 5 2>/dev/null || last -5 2>/dev/null || true; } |
        grep -v -e '^$' -e 'begins' | head -n 5 | sed "s/^/  $VIZ_DIM/; s/\$/$VIZ_RESET/" || true
    fi
    return 0
  }

  users_info() {
    local name="${1:-}" row uid gid home shell groups_str locked=false home_exists=false active_procs=0
    local -a grp_json=()
    local g
    [[ -n "$name" ]] || { admin_error "users info needs a NAME"; return "$ADMIN_USAGE"; }
    users_exists "$name" || { admin_error "no user named '$name'"; return "$ADMIN_ERR"; }

    row="$(users_all | awk -F'\t' -v n="$name" '$1 == n { print; exit }' || true)"
    IFS=$'\t' read -r _ uid home shell <<< "${row:-$name	$(id -u "$name")	-	-}"
    gid="$(id -g "$name" 2>/dev/null || printf '0')"
    groups_str="$(id -Gn "$name" 2>/dev/null || printf '%s' "$name")"
    users_is_locked "$name" && locked=true
    [[ -n "$home" && -d "$home" ]] && home_exists=true
    active_procs="$(ps -u "$name" -o pid= 2>/dev/null | grep -c . || true)"

    if (( ${ADMIN_JSON:-0} == 1 )); then
      for g in $groups_str; do
        grp_json+=("$(admin_json_escape "$g")")
      done
      admin_json_object \
        "$(admin_json_kv name "$name")" \
        "$(admin_json_kv uid "${uid:-0}" num)" \
        "$(admin_json_kv gid "${gid:-0}" num)" \
        "$(admin_json_kv groups "$(admin_json_array ${grp_json[@]+"${grp_json[@]}"})" raw)" \
        "$(admin_json_kv home "${home:--}")" \
        "$(admin_json_kv home_exists "$home_exists" bool)" \
        "$(admin_json_kv shell "${shell:--}")" \
        "$(admin_json_kv locked "$locked" bool)" \
        "$(admin_json_kv active_processes "$active_procs" num)"
      printf '\n'
      return 0
    fi

    viz_title "User $name"
    viz_section "Profile"
    viz_kv "UID / GID" "${uid:-?} / ${gid:-?}"
    viz_kv "Groups" "$groups_str"
    viz_kv "Home" "${home:--} ($( [[ "$home_exists" == true ]] && echo exists || echo missing ))"
    viz_kv "Shell" "${shell:--}"
    viz_kv "Locked" "$( [[ "$locked" == true ]] && echo yes || echo no )"
    viz_kv "Processes" "$active_procs running"
    return 0
  }

  # ---- validation ----

  users_check() {
    local name="${1:-}" mode="${2:-}" uid
    [[ -n "$name" ]] || { admin_error "a user NAME is needed"; return "$ADMIN_USAGE"; }
    if [[ ! "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
      admin_error "invalid name '$name': use lowercase letters, digits, - or _ (max 32), starting with a letter"
      return "$ADMIN_USAGE"
    fi
    if [[ "$mode" == new ]]; then
      users_exists "$name" && { admin_error "user '$name' already exists"; return "$ADMIN_ERR"; }
      return 0
    fi
    users_exists "$name" || { admin_error "no user named '$name'"; return "$ADMIN_ERR"; }
    uid="$(id -u "$name")"
    (( uid == 0 )) && { admin_error "refusing to change root"; return "$ADMIN_ERR"; }
    [[ "$name" == "$(id -un)" ]] && { admin_error "refusing to change your own account while you use it"; return "$ADMIN_ERR"; }
    if (( uid < $(users_uid_min) || uid >= 65534 )); then
      admin_error "refusing to change system account '$name' (uid $uid)"
      return "$ADMIN_ERR"
    fi
    return 0
  }

  users_check_shell() {
    local shell="$1"
    [[ "$shell" == /* && -x "$shell" ]] || {
      admin_error "invalid login shell (must be an executable absolute path): $shell"
      return "$ADMIN_USAGE"
    }
    if [[ -r /etc/shells ]] && ! grep -qxF "$shell" /etc/shells; then
      admin_error "shell '$shell' is not listed in /etc/shells"
      return "$ADMIN_USAGE"
    fi
    return 0
  }

  # ---- state-changing operations ----

  # Args: $1=name, $2=is_admin (0|1), $3=approved (0|1, optional), $4=shell (optional), $5=home (optional)
  users_add() {
    local name="${1:-}" is_admin="${2:-0}" approved="${3:-${ADMIN_YES:-0}}" shell="${4:-}" home="${5:-}"
    local -a cmd
    users_check "$name" new || return $?
    [[ -n "$shell" ]] && { users_check_shell "$shell" || return $?; }
    if [[ -n "$home" && "$home" != /* ]]; then
      admin_error "--home must be an absolute path: $home"
      return "$ADMIN_USAGE"
    fi
    users_set_sudo
    viz_title "Add user $name"

    if [[ "$(admin_os_type)" == Darwin ]]; then
      cmd=(${USERS_SUDO[@]+"${USERS_SUDO[@]}"} sysadminctl -addUser "$name" -fullName "$name" -password -)
      [[ "$is_admin" == 1 ]] && cmd+=(-admin)
      admin_exec "Create the account (you will type its password)" --approved "$approved" "${cmd[@]}" || return "$ADMIN_ERR"
      if [[ -n "$shell" ]]; then
        admin_exec "Set login shell to $shell" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} dscl . -create "/Users/$name" UserShell "$shell" || return "$ADMIN_ERR"
      fi
      if [[ -n "$home" ]]; then
        admin_exec "Set home directory to $home" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} dscl . -create "/Users/$name" NFSHomeDirectory "$home" || return "$ADMIN_ERR"
      fi
    elif command -v useradd >/dev/null 2>&1; then
      cmd=(${USERS_SUDO[@]+"${USERS_SUDO[@]}"} useradd -m -s "${shell:-/bin/bash}")
      [[ -n "$home" ]] && cmd+=(-d "$home")
      cmd+=("$name")
      admin_exec "Create the account with a home folder" --approved "$approved" "${cmd[@]}" || return "$ADMIN_ERR"
      if [[ "$is_admin" == 1 ]]; then
        admin_exec "Make it an administrator" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} usermod -aG "$(users_admin_group)" "$name" || return "$ADMIN_ERR"
      fi
    else
      cmd=(${USERS_SUDO[@]+"${USERS_SUDO[@]}"} adduser -D -s "${shell:-/bin/sh}")
      [[ -n "$home" ]] && cmd+=(-h "$home")
      cmd+=("$name")
      admin_exec "Create the account with a home folder" --approved "$approved" "${cmd[@]}" || return "$ADMIN_ERR"
      if [[ "$is_admin" == 1 ]]; then
        admin_exec "Make it an administrator" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} addgroup "$name" "$(users_admin_group)" || return "$ADMIN_ERR"
      fi
    fi
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && return 0

    viz_badge ok "user $name created"
    if [[ "$(admin_os_type)" != Darwin ]]; then
      viz_badge info "the account has no password yet, so nobody can log in with one"
      if [[ "$approved" != 1 ]] && admin_is_interactive && admin_confirm "Set a password now?"; then
        ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} passwd "$name"
      else
        printf '  %sSet one later with: %s passwd %s%s\n' "$VIZ_DIM" "${USERS_SUDO[*]:-}" "$name" "$VIZ_RESET"
      fi
    fi
    return 0
  }

  users_busybox_passwd() {
    local out rc
    out="$("$@" 2>&1)"
    rc=$?
    [[ -n "$out" ]] && printf '    %s\n' "$out"
    if (( rc != 0 )) && [[ "$out" == *already* || "$out" == *unchanged* || "$out" == *"not locked"* ]]; then
      viz_badge info "no change needed: the account was already in that state"
      return 0
    fi
    return "$rc"
  }

  # Args: $1=name, $2=action (lock|unlock), $3=approved (0|1, optional)
  users_lock() {
    local name="${1:-}" action="${2:-lock}" approved="${3:-${ADMIN_YES:-0}}"
    users_check "$name" existing || return $?
    users_set_sudo
    viz_title "$( [[ "$action" == lock ]] && echo Lock || echo Unlock ) user $name"

    if [[ "$(admin_os_type)" == Darwin ]]; then
      if [[ "$action" == lock ]]; then
        admin_exec "Block logins" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} pwpolicy -u "$name" disableuser || return "$ADMIN_ERR"
      else
        admin_exec "Allow logins" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} pwpolicy -u "$name" enableuser || return "$ADMIN_ERR"
      fi
    elif command -v usermod >/dev/null 2>&1; then
      if [[ "$action" == lock ]]; then
        admin_exec "Block password logins" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} usermod -L "$name" || return "$ADMIN_ERR"
      else
        admin_exec "Allow password logins" --approved "$approved" \
          ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} usermod -U "$name" || return "$ADMIN_ERR"
      fi
    else
      if [[ "$action" == lock ]]; then
        ADMIN_SHOW="${USERS_SUDO[*]:+${USERS_SUDO[*]} }passwd -l $name" \
          admin_exec "Block password logins" --approved "$approved" \
          users_busybox_passwd ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} passwd -l "$name" || return "$ADMIN_ERR"
      else
        ADMIN_SHOW="${USERS_SUDO[*]:+${USERS_SUDO[*]} }passwd -u $name" \
          admin_exec "Allow password logins" --approved "$approved" \
          users_busybox_passwd ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} passwd -u "$name" || return "$ADMIN_ERR"
      fi
    fi
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && return 0

    viz_badge ok "user $name ${action}ed"
    [[ "$action" == lock ]] &&
      printf '  %sNote: SSH keys can still work; remove ~%s/.ssh/authorized_keys to block them too.%s\n' \
        "$VIZ_DIM" "$name" "$VIZ_RESET"
    return 0
  }

  # Args: $1=name, $2=approved (0|1, optional)
  users_delete() {
    local name="${1:-}" approved="${2:-${ADMIN_YES:-0}}" home active_procs
    users_check "$name" existing || return $?
    users_set_sudo
    home="$(users_all | awk -F'\t' -v n="$name" '$1 == n { print $3 }')"
    viz_title "Delete user $name"
    viz_kv "Home folder" "${home:--} (kept)"
    if who 2>/dev/null | awk '{ print $1 }' | grep -qx "$name"; then
      admin_error "$name is logged in right now; log them out first"
      return "$ADMIN_ERR"
    fi
    active_procs="$(ps -u "$name" -o pid= 2>/dev/null | grep -c . || true)"
    if (( active_procs > 0 )); then
      admin_error "$name still owns $active_procs running process(es); stop them first"
      return "$ADMIN_ERR"
    fi

    if [[ "$(admin_os_type)" == Darwin ]]; then
      admin_exec "Delete the account, keep the home folder" --approved "$approved" \
        ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} sysadminctl -deleteUser "$name" -keepHome || return "$ADMIN_ERR"
    elif command -v userdel >/dev/null 2>&1; then
      admin_exec "Delete the account, keep the home folder" --approved "$approved" \
        ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} userdel "$name" || return "$ADMIN_ERR"
    else
      admin_exec "Delete the account, keep the home folder" --approved "$approved" \
        ${USERS_SUDO[@]+"${USERS_SUDO[@]}"} deluser "$name" || return "$ADMIN_ERR"
    fi
    [[ "${ADMIN_DRY_RUN:-0}" == 1 ]] && return 0
    viz_badge ok "user $name deleted; files are still in ${home:-its home folder}"
    return 0
  }

  admin_cmd_users() {
    local is_admin=0 approved="${ADMIN_YES:-0}" shell="" home="" i=0 arg
    local -a pos=() args=("$@")

    while (( i < ${#args[@]} )); do
      arg="${args[i]}"
      case "$arg" in
        -h|--help)
          users_usage
          return 0
          ;;
        --admin)
          is_admin=1
          ;;
        --shell)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--shell requires a path"; return "$ADMIN_USAGE"; }
          shell="${args[i]}"
          ;;
        --shell=*)
          shell="${arg#--shell=}"
          ;;
        --home)
          i=$(( i + 1 ))
          (( i < ${#args[@]} )) || { admin_error "--home requires a path"; return "$ADMIN_USAGE"; }
          home="${args[i]}"
          ;;
        --home=*)
          home="${arg#--home=}"
          ;;
        -*)
          admin_error "unknown option: $arg"
          users_usage >&2
          return "$ADMIN_USAGE"
          ;;
        *)
          pos+=("$arg")
          ;;
      esac
      i=$(( i + 1 ))
    done

    case "${pos[0]:-}" in
      "")        users_overview ;;
      info)      users_info "${pos[1]:-}" ;;
      add)       users_add "${pos[1]:-}" "$is_admin" "$approved" "$shell" "$home" ;;
      lock)      users_lock "${pos[1]:-}" lock "$approved" ;;
      unlock)    users_lock "${pos[1]:-}" unlock "$approved" ;;
      delete)    users_delete "${pos[1]:-}" "$approved" ;;
      *)         admin_error "unknown users action: ${pos[0]}"; users_usage >&2; return "$ADMIN_USAGE" ;;
    esac
  }
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  admin_parse_flags "$@"
  admin_cmd_users ${ADMIN_ARGS[@]+"${ADMIN_ARGS[@]}"}
  exit $?
fi
