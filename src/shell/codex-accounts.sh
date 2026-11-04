# ══════════════════════════════════════════════════════════════════
# Codex CLI accounts (relay codex ...)
# A separate namespace from Claude accounts: snapshots of Codex's auth.json in
# ${CODEX_CREDS_STORE}. There is no "current" pointer — the active account is
# whichever snapshot has the same identity as the live auth.json, so a direct
# `codex login` can never leave relay believing the wrong account is active.
# ══════════════════════════════════════════════════════════════════

# Run an order/index helper from account-store.sh against the Codex store
# (bash dynamic scoping: the helpers read these two names).
_codex_scoped() {
  local CREDS_STORE="${CODEX_CREDS_STORE}" ORDER_FILE="${CODEX_ORDER_FILE}"
  "$@"
}

_codex_creds() { echo "${CODEX_CREDS_STORE}/$1.json"; }
_codex_exists() { [[ -f "$(_codex_creds "$1")" ]]; }

# Print the identity of an auth file; fails if it holds no usable login.
_codex_id() {
  local info; info=$(_relay_data codex-identity "$1" 2>/dev/null) || return 1
  [[ -n "${info}" ]] || return 1
  printf '%s' "${info%%$'\t'*}"
}

# Print "<email>  <plan>" for display.
_codex_label() {
  local info; info=$(_relay_data codex-identity "$1" 2>/dev/null) || { printf 'unreadable'; return 0; }
  local rest="${info#*$'\t'}"
  local email="${rest%%$'\t'*}" plan="${rest#*$'\t'}"
  [[ "${plan}" == "-" ]] && printf '%s' "${email}" || printf '%s  %s' "${email}" "${plan}"
}

# Print the stored account holding this identity, if any.
_codex_owner() {
  local id="$1" name stored
  while IFS= read -r name; do
    stored=$(_codex_id "$(_codex_creds "${name}")") || continue
    [[ "${stored}" == "${id}" ]] && { printf '%s' "${name}"; return 0; }
  done < <(_codex_scoped list_account_names)
  return 0
}

_codex_copy() {
  local src="$1" dst="$2" tmp="$2.tmp.$$"
  ( umask 077; cp "${src}" "${tmp}" ) || { rm -f "${tmp}"; err "Cannot write ${dst}"; return 1; }
  chmod 600 "${tmp}" && mv -f "${tmp}" "${dst}"
}

# Switching rewrites auth.json, which Codex ignores unless it stores credentials in a file.
_codex_require_file_store() {
  local config="${CODEX_HOME_DIR}/config.toml"
  [[ -f "${config}" ]] || return 0
  if grep -Eq '^[[:space:]]*cli_auth_credentials_store[[:space:]]*=[[:space:]]*["'"'"'](keyring|auto|ephemeral)["'"'"']' "${config}"; then
    err "Codex is not storing credentials in auth.json, so relay cannot switch them"
    log "Set ${B}cli_auth_credentials_store = \"file\"${R} in ${config}, then log in again"
    return 1
  fi
}

_codex_validate_name() {
  case "$1" in
    "") err "usage: relay codex <add|save|refresh|remove> <name>"; return 1 ;;
    *[!a-zA-Z0-9_-]*) err "name must contain only letters, numbers, underscores, or hyphens"; return 1 ;;
    *[!0-9]*) ;;
    *) err "name cannot be only digits — numbers select accounts by index"; return 1 ;;
  esac
  case "$1" in
    add|save|refresh|list|ls|switch|sw|use|remove|rm|del|rename|mv|help)
      err "'$1' is a relay codex command — pick a different name"; return 1 ;;
  esac
}

# Save the live login back into its account before anything replaces it. Codex
# rotates refresh tokens, so an older snapshot may no longer work. A login relay
# has no copy of would be lost for good, so refuse rather than overwrite it.
_codex_preserve_live() {
  [[ -e "${CODEX_AUTH}" ]] || return 0
  local id owner
  id=$(_codex_id "${CODEX_AUTH}") || { err "${CODEX_AUTH} is not a readable Codex login — fix or remove it first"; return 1; }
  owner=$(_codex_owner "${id}")
  if [[ -z "${owner}" ]]; then
    err "The current Codex login ($(_codex_label "${CODEX_AUTH}")) is not saved in relay and would be lost"
    log "Save it: ${B}relay codex save <name>${R}, or discard it: ${B}codex logout${R}"
    return 1
  fi
  _codex_copy "${CODEX_AUTH}" "$(_codex_creds "${owner}")"
}

_codex_switch_locked() {
  local name="$1" src target_id
  src=$(_codex_creds "${name}")
  target_id=$(_codex_id "${src}") || { err "Stored login for '${name}' is unreadable — run: relay codex refresh ${name}"; return 1; }
  _codex_preserve_live || return 1
  if [[ -e "${CODEX_AUTH}" ]] && [[ "$(_codex_id "${CODEX_AUTH}")" == "${target_id}" ]]; then
    ok "Already on Codex account '${B}${name}${R}'"
    return 0
  fi
  mkdir -p "${CODEX_HOME_DIR}"
  _codex_copy "${src}" "${CODEX_AUTH}" || return 1
  printf "\n  ${GR}${B}✓ codex switched → %s${R}  ${D}%s${R}\n" "${name}" "$(_codex_label "${src}")"
  printf "  ${D}Restart running Codex sessions to apply. Resume: ${CY}codex resume --last${R}\n\n"
}

# Store the live login under <name>. Each identity lives under exactly one name,
# because the active account is found by identity.
_codex_store_locked() {
  local name="$1" id owner stored
  id=$(_codex_id "${CODEX_AUTH}") || { err "No usable Codex login found in ${CODEX_AUTH} — log in first with: codex login"; return 1; }
  owner=$(_codex_owner "${id}")
  if [[ -n "${owner}" && "${owner}" != "${name}" ]]; then
    _codex_copy "${CODEX_AUTH}" "$(_codex_creds "${owner}")"
    err "This login is already saved as '${owner}' (its tokens were updated)"
    log "To add a different account, sign out in the browser first, then retry"
    return 1
  fi
  if _codex_exists "${name}" && [[ "${owner}" != "${name}" ]]; then
    if stored=$(_codex_id "$(_codex_creds "${name}")") && [[ "${stored}" != "${id}" ]]; then
      err "'${name}' holds a different login — this one ($(_codex_label "${CODEX_AUTH}")) was not saved"
      log "Save it under a new name: ${B}relay codex save <name>${R}"
      return 1
    fi
  fi
  _codex_copy "${CODEX_AUTH}" "$(_codex_creds "${name}")" || return 1
  _codex_scoped add_to_order "${name}"
}

# Run `codex login` and confirm it actually produced a new login. Not under the
# lock: a browser login can take minutes and would block the autoswitch daemon.
_codex_login() {
  local before="" after=""
  [[ -f "${CODEX_AUTH}" ]] && before=$(cat "${CODEX_AUTH}")
  warn "Complete the login, then return to this terminal"
  echo ""
  "${REAL_CODEX}" login "$@" || true
  [[ -f "${CODEX_AUTH}" ]] && after=$(cat "${CODEX_AUTH}")
  if [[ -z "${after}" ]]; then
    err "No Codex login found after 'codex login'"
    return 1
  fi
  if [[ "${before}" == "${after}" ]]; then
    err "Login did not complete (auth.json unchanged)"
    return 1
  fi
}

_codex_add() {
  local name="${1:-}"
  _codex_validate_name "${name}" || return 1
  [[ $# -gt 0 ]] && shift
  require_codex
  _codex_require_file_store || return 1
  if _codex_exists "${name}"; then
    warn "Codex account '${name}' already exists"
    log "To log in again: ${B}relay codex refresh ${name}${R}"
    return 0
  fi
  hdr "Add Codex account: ${name}"
  with_credential_lock _codex_preserve_live || return 1
  _codex_login "$@" || return 1
  with_credential_lock _codex_store_locked "${name}" || return 1
  ok "Codex account '${B}${name}${R}' added  ${D}$(_codex_label "$(_codex_creds "${name}")")${R}"
}

_codex_refresh() {
  local name="${1:-}"
  [[ -n "${name}" ]] || { err "usage: relay codex refresh <name>"; return 1; }
  [[ $# -gt 0 ]] && shift
  _codex_exists "${name}" || { err "Codex account '${name}' not found"; return 1; }
  require_codex
  _codex_require_file_store || return 1
  hdr "Refresh Codex account: ${name}"
  with_credential_lock _codex_preserve_live || return 1
  _codex_login "$@" || return 1
  with_credential_lock _codex_store_locked "${name}" || return 1
  ok "Codex account '${B}${name}${R}' refreshed and active  ${D}$(_codex_label "$(_codex_creds "${name}")")${R}"
}

_codex_save() {
  local name="${1:-}"
  _codex_validate_name "${name}" || return 1
  _codex_require_file_store || return 1
  [[ -f "${CODEX_AUTH}" ]] || { err "No Codex login found in ${CODEX_AUTH} — log in first with: codex login"; return 1; }
  with_credential_lock _codex_store_locked "${name}" || return 1
  ok "Codex account '${B}${name}${R}' saved  ${D}$(_codex_label "$(_codex_creds "${name}")")${R}"
}

_codex_switch() {
  local target="${1:-}" name="${1:-}"
  [[ -n "${target}" ]] || { err "usage: relay codex switch <name|#>"; return 1; }
  if [[ "${target}" =~ ^[0-9]+$ ]]; then
    name=$(_codex_scoped account_by_index "${target}") || { err "No Codex account at index ${target}"; _codex_list; return 1; }
  elif ! _codex_exists "${target}"; then
    err "Codex account '${target}' not found"; _codex_list; return 1
  fi
  _codex_require_file_store || return 1
  with_credential_lock _codex_switch_locked "${name}"
}

_codex_list() {
  local live_id="" name i=1 marker count=0
  [[ -e "${CODEX_AUTH}" ]] && live_id=$(_codex_id "${CODEX_AUTH}")
  hdr "Codex accounts"
  while IFS= read -r name; do
    count=$((count+1))
    marker=" "
    [[ -n "${live_id}" ]] && [[ "$(_codex_id "$(_codex_creds "${name}")")" == "${live_id}" ]] && marker="${GR}▶${R}"
    printf "  %b ${D}%d${R}  ${B}%-16s${R} ${D}%s${R}\n" "${marker}" "${i}" "${name}" "$(_codex_label "$(_codex_creds "${name}")")"
    i=$((i+1))
  done < <(_codex_scoped list_account_names)
  [[ "${count}" -eq 0 ]] && log "No Codex accounts yet — ${B}relay codex save <name>${R} or ${B}relay codex add <name>${R}"
  if [[ -n "${live_id}" && -z "$(_codex_owner "${live_id}")" ]]; then
    warn "Current login ($(_codex_label "${CODEX_AUTH}")) is not saved — run: relay codex save <name>"
  fi
  echo ""
}

_codex_remove() {
  local name="${1:-}"
  [[ -n "${name}" ]] || { err "usage: relay codex remove <name>"; return 1; }
  _codex_exists "${name}" || { err "Codex account '${name}' not found"; return 1; }
  printf "\n  ${YL}Delete Codex account '${B}${name}${R}${YL}'? (y/N) ${R}"
  local c; read -r c
  [[ "${c}" = "y" || "${c}" = "Y" ]] || { log "cancelled"; return 0; }
  local creds; creds=$(_codex_creds "${name}")
  if [[ -e "${CODEX_AUTH}" ]] && [[ "$(_codex_id "${CODEX_AUTH}")" == "$(_codex_id "${creds}")" ]]; then
    local next; next=$(_codex_scoped list_account_names | grep -Fxv "${name}" | head -1)
    if [[ -n "${next}" ]]; then
      _codex_require_file_store || return 1
      with_credential_lock _codex_switch_locked "${next}" || return 1
    else
      warn "'${name}' stays logged in to Codex until you run: codex logout"
    fi
  fi
  rm -f "${creds}"
  _codex_scoped remove_from_order "${name}"
  ok "Deleted Codex account '${name}'"
}

_codex_rename() {
  local old="${1:-}" new="${2:-}"
  [[ -n "${old}" && -n "${new}" ]] || { err "usage: relay codex rename <old-name> <new-name>"; return 1; }
  _codex_validate_name "${new}" || return 1
  _codex_exists "${old}" || { err "Codex account '${old}' not found"; return 1; }
  _codex_exists "${new}" && { err "Codex account '${new}' already exists"; return 1; }
  mv "$(_codex_creds "${old}")" "$(_codex_creds "${new}")"
  _codex_scoped rename_in_order "${old}" "${new}"
  ok "Renamed Codex account '${B}${old}${R}' → '${B}${new}${R}'"
}

cmd_codex() {
  mkdir -p "${CODEX_CREDS_STORE}"
  chmod 700 "${CODEX_RELAY_DIR}" "${CODEX_CREDS_STORE}" 2>/dev/null || true
  local sub="${1:-}"
  [[ $# -gt 0 ]] && shift
  case "${sub}" in
    ""|list|ls)      _codex_list ;;
    add)             _codex_add "$@" ;;
    save)            _codex_save "$@" ;;
    refresh)         _codex_refresh "$@" ;;
    switch|sw|use)   _codex_switch "$@" ;;
    remove|rm|del)   _codex_remove "$@" ;;
    rename|mv)       _codex_rename "$@" ;;
    *)               _codex_switch "${sub}" ;;
  esac
}
