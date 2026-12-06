# ══════════════════════════════════════════════════════════════════
# agy (Antigravity CLI) accounts (relay agy ...)
# agy keeps one Google login in the macOS Keychain (service "gemini", account
# "antigravity", written by go-keyring through /usr/bin/security). relay keeps
# raw snapshots of that value in ${AGY_CREDS_STORE}. As with Codex there is no
# "current" pointer: the active account is the snapshot whose identity (the
# login's email) matches the live Keychain item.
# ══════════════════════════════════════════════════════════════════

_agy_scoped() {
  local CREDS_STORE="${AGY_CREDS_STORE}" ORDER_FILE="${AGY_ORDER_FILE}"
  "$@"
}

_agy_creds() { echo "${AGY_CREDS_STORE}/$1.json"; }
_agy_exists() { [[ -f "$(_agy_creds "$1")" ]]; }
_agy_live() { echo "${AGY_RELAY_DIR}/.live"; }

_agy_require_keychain() {
  command -v security >/dev/null 2>&1 && return 0
  err "relay agy needs the macOS Keychain — other platforms are not supported yet"
  exit 1
}

# A running agy holds its token in memory and may write it back over a switch.
_agy_require_stopped() {
  pgrep -x "${AGY_PROC}" >/dev/null 2>&1 || return 0
  err "agy is running — quit every agy session first, then retry"
  log "Background service too, if you started it: ${B}agy remote-control stop${R}"
  return 1
}

# Copy the live Keychain value into $(_agy_live). Returns 1 only when there is no
# login (security exits 44, "item not found"). Any other failure, such as a
# locked Keychain or denied access, returns 2: the login may exist, so callers
# must not treat it as absent and overwrite it.
_agy_dump_live() {
  local dst tmp status=0
  dst=$(_agy_live); tmp="${dst}.tmp.$$"
  ( umask 077; security find-generic-password -s "${AGY_KC_SVC}" -a "${AGY_KC_ACCT}" -w > "${tmp}" 2>/dev/null ) || status=$?
  if [[ "${status}" -ne 0 ]]; then
    rm -f "${tmp}" "${dst}"
    [[ "${status}" -eq 44 ]] && return 1
    err "Cannot read the agy login from the Keychain (security exit ${status}) — unlock it and retry"
    return 2
  fi
  mv -f "${tmp}" "${dst}"
}

# Write a snapshot into the Keychain. The value goes through stdin, never argv,
# and must be go-keyring's own encoding so it cannot break the command line.
_agy_write_live() {
  local src="$1" value
  value=$(<"${src}")
  if [[ ! "${value}" =~ ^go-keyring-base64:[A-Za-z0-9+/=]+$ ]]; then
    err "Stored agy login has an unexpected format — run: relay agy refresh <name>"
    return 1
  fi
  printf 'add-generic-password -U -s "%s" -a "%s" -w "%s"\n' "${AGY_KC_SVC}" "${AGY_KC_ACCT}" "${value}" \
    | security -i >/dev/null 2>&1
  if ! _agy_dump_live || [[ "$(<"$(_agy_live)")" != "${value}" ]]; then
    err "Could not write the agy login to the Keychain"
    return 1
  fi
}

_agy_delete_live() {
  security delete-generic-password -s "${AGY_KC_SVC}" -a "${AGY_KC_ACCT}" >/dev/null 2>&1 || true
  rm -f "$(_agy_live)"
}

_agy_id() {
  local info; info=$(_relay_data agy-identity "$1" 2>/dev/null) || return 1
  [[ -n "${info}" ]] || return 1
  printf '%s' "${info%%$'\t'*}"
}

_agy_label() {
  local info; info=$(_relay_data agy-identity "$1" 2>/dev/null) || { printf 'unreadable'; return 0; }
  local rest="${info#*$'\t'}"
  local email="${rest%%$'\t'*}" method="${rest#*$'\t'}"
  [[ "${method}" == "-" ]] && printf '%s' "${email}" || printf '%s  %s' "${email}" "${method}"
}

_agy_owner() {
  local id="$1" name stored
  while IFS= read -r name; do
    stored=$(_agy_id "$(_agy_creds "${name}")") || continue
    [[ "${stored}" == "${id}" ]] && { printf '%s' "${name}"; return 0; }
  done < <(_agy_scoped list_account_names)
  return 0
}

_agy_copy() {
  local src="$1" dst="$2" tmp="$2.tmp.$$"
  ( umask 077; cp "${src}" "${tmp}" ) || { rm -f "${tmp}"; err "Cannot write ${dst}"; return 1; }
  chmod 600 "${tmp}" && mv -f "${tmp}" "${dst}"
}

_agy_validate_name() {
  case "$1" in
    "") err "usage: relay agy <add|save|refresh|remove> <name>"; return 1 ;;
    *[!a-zA-Z0-9_-]*) err "name must contain only letters, numbers, underscores, or hyphens"; return 1 ;;
    *[!0-9]*) ;;
    *) err "name cannot be only digits — numbers select accounts by index"; return 1 ;;
  esac
  case "$1" in
    add|save|refresh|list|ls|switch|sw|use|remove|rm|del|rename|mv|help)
      err "'$1' is a relay agy command — pick a different name"; return 1 ;;
  esac
}

# Save the live login back into its account before anything replaces it, and
# refuse when relay has no copy of it (it would be lost for good).
_agy_preserve_live() {
  local live id owner status=0
  _agy_dump_live || status=$?
  [[ "${status}" -eq 1 ]] && return 0
  [[ "${status}" -eq 0 ]] || return 1
  live=$(_agy_live)
  id=$(_agy_id "${live}") || { err "The agy login in the Keychain is not readable — sign in again inside agy first"; return 1; }
  owner=$(_agy_owner "${id}")
  if [[ -z "${owner}" ]]; then
    err "The current agy login ($(_agy_label "${live}")) is not saved in relay and would be lost"
    log "Save it: ${B}relay agy save <name>${R}, or discard it: run ${B}/logout${R} inside agy"
    return 1
  fi
  _agy_copy "${live}" "$(_agy_creds "${owner}")"
}

_agy_switch_locked() {
  local name="$1" src target_id live
  src=$(_agy_creds "${name}")
  target_id=$(_agy_id "${src}") || { err "Stored login for '${name}' is unreadable — run: relay agy refresh ${name}"; return 1; }
  _agy_preserve_live || return 1
  live=$(_agy_live)
  if [[ -f "${live}" ]] && [[ "$(_agy_id "${live}")" == "${target_id}" ]]; then
    ok "Already on agy account '${B}${name}${R}'"
    return 0
  fi
  _agy_write_live "${src}" || return 1
  printf "\n  ${GR}${B}✓ agy switched → %s${R}  ${D}%s${R}\n" "${name}" "$(_agy_label "${src}")"
  printf "  ${D}Start agy to use it. Resume: ${CY}agy -c${R}\n\n"
}

_agy_store_locked() {
  local name="$1" live id owner stored status=0
  _agy_dump_live || status=$?
  [[ "${status}" -eq 1 ]] && { err "No agy login found — sign in by running: agy"; return 1; }
  [[ "${status}" -eq 0 ]] || return 1
  live=$(_agy_live)
  id=$(_agy_id "${live}") || { err "The agy login in the Keychain is not readable"; return 1; }
  owner=$(_agy_owner "${id}")
  if [[ -n "${owner}" && "${owner}" != "${name}" ]]; then
    _agy_copy "${live}" "$(_agy_creds "${owner}")"
    err "This login is already saved as '${owner}' (its tokens were updated)"
    log "To add a different account, pick the other Google account in the browser"
    return 1
  fi
  if _agy_exists "${name}" && [[ "${owner}" != "${name}" ]]; then
    if stored=$(_agy_id "$(_agy_creds "${name}")") && [[ "${stored}" != "${id}" ]]; then
      err "'${name}' holds a different login — this one ($(_agy_label "${live}")) was not saved"
      log "Save it under a new name: ${B}relay agy save <name>${R}"
      return 1
    fi
  fi
  _agy_copy "${live}" "$(_agy_creds "${name}")" || return 1
  _agy_scoped add_to_order "${name}"
}

# agy has no login command: with no login in the Keychain it signs in on launch.
# Clear the item, run agy interactively, and restore the previous login if no
# new one appears. Not under the lock: a browser login can take minutes.
_agy_login() {
  local previous="$1"
  with_credential_lock _agy_delete_live || return 1
  warn "agy will open a browser sign-in. Pick the Google account to add,"
  warn "then quit agy (/exit or Ctrl-C) to return here"
  echo ""
  "${REAL_AGY}" || true
  local status=0
  _agy_dump_live || status=$?
  [[ "${status}" -eq 2 ]] && return 1
  if [[ "${status}" -eq 0 ]] && _agy_id "$(_agy_live)" >/dev/null; then
    return 0
  fi
  err "No agy login found after agy exited"
  if [[ -n "${previous}" ]] && _agy_exists "${previous}"; then
    with_credential_lock _agy_write_live "$(_agy_creds "${previous}")" \
      && log "Restored the previous login ('${previous}')"
  fi
  return 1
}

# Print the account that owns the live login, if any.
_agy_live_owner() {
  _agy_dump_live || return 0
  local id; id=$(_agy_id "$(_agy_live)") || return 0
  _agy_owner "${id}"
}

_agy_add() {
  local name="${1:-}"
  _agy_validate_name "${name}" || return 1
  _agy_require_keychain
  [[ -n "${REAL_AGY}" ]] || { err "agy not found — install the Antigravity CLI first"; return 1; }
  if _agy_exists "${name}"; then
    warn "agy account '${name}' already exists"
    log "To sign in again: ${B}relay agy refresh ${name}${R}"
    return 0
  fi
  _agy_require_stopped || return 1
  hdr "Add agy account: ${name}"
  with_credential_lock _agy_preserve_live || return 1
  _agy_login "$(_agy_live_owner)" || return 1
  with_credential_lock _agy_store_locked "${name}" || return 1
  ok "agy account '${B}${name}${R}' added  ${D}$(_agy_label "$(_agy_creds "${name}")")${R}"
}

_agy_refresh() {
  local name="${1:-}"
  [[ -n "${name}" ]] || { err "usage: relay agy refresh <name>"; return 1; }
  _agy_exists "${name}" || { err "agy account '${name}' not found"; return 1; }
  _agy_require_keychain
  [[ -n "${REAL_AGY}" ]] || { err "agy not found — install the Antigravity CLI first"; return 1; }
  _agy_require_stopped || return 1
  hdr "Refresh agy account: ${name}"
  with_credential_lock _agy_preserve_live || return 1
  _agy_login "$(_agy_live_owner)" || return 1
  with_credential_lock _agy_store_locked "${name}" || return 1
  ok "agy account '${B}${name}${R}' refreshed and active  ${D}$(_agy_label "$(_agy_creds "${name}")")${R}"
}

_agy_save() {
  local name="${1:-}"
  _agy_validate_name "${name}" || return 1
  _agy_require_keychain
  with_credential_lock _agy_store_locked "${name}" || return 1
  ok "agy account '${B}${name}${R}' saved  ${D}$(_agy_label "$(_agy_creds "${name}")")${R}"
}

_agy_switch() {
  local target="${1:-}" name="${1:-}"
  [[ -n "${target}" ]] || { err "usage: relay agy switch <name|#>"; return 1; }
  if [[ "${target}" =~ ^[0-9]+$ ]]; then
    name=$(_agy_scoped account_by_index "${target}") || { err "No agy account at index ${target}"; _agy_list; return 1; }
  elif ! _agy_exists "${target}"; then
    err "agy account '${target}' not found"; _agy_list; return 1
  fi
  _agy_require_keychain
  _agy_require_stopped || return 1
  with_credential_lock _agy_switch_locked "${name}"
}

_agy_list() {
  local live_id="" name i=1 marker count=0 live
  live=$(_agy_live)
  _agy_dump_live && live_id=$(_agy_id "${live}")
  hdr "agy accounts"
  while IFS= read -r name; do
    count=$((count+1))
    marker=" "
    [[ -n "${live_id}" ]] && [[ "$(_agy_id "$(_agy_creds "${name}")")" == "${live_id}" ]] && marker="${GR}▶${R}"
    printf "  %b ${D}%d${R}  ${B}%-16s${R} ${D}%s${R}\n" "${marker}" "${i}" "${name}" "$(_agy_label "$(_agy_creds "${name}")")"
    i=$((i+1))
  done < <(_agy_scoped list_account_names)
  [[ "${count}" -eq 0 ]] && log "No agy accounts yet — ${B}relay agy save <name>${R} or ${B}relay agy add <name>${R}"
  if [[ -n "${live_id}" && -z "$(_agy_owner "${live_id}")" ]]; then
    warn "Current login ($(_agy_label "${live}")) is not saved — run: relay agy save <name>"
  fi
  echo ""
}

_agy_remove() {
  local name="${1:-}"
  [[ -n "${name}" ]] || { err "usage: relay agy remove <name>"; return 1; }
  _agy_exists "${name}" || { err "agy account '${name}' not found"; return 1; }
  printf "\n  ${YL}Delete agy account '${B}${name}${R}${YL}'? (y/N) ${R}"
  local c; read -r c
  [[ "${c}" = "y" || "${c}" = "Y" ]] || { log "cancelled"; return 0; }
  local creds status=0; creds=$(_agy_creds "${name}")
  _agy_dump_live || status=$?
  [[ "${status}" -eq 2 ]] && return 1
  if [[ "${status}" -eq 0 ]] && [[ "$(_agy_id "$(_agy_live)")" == "$(_agy_id "${creds}")" ]]; then
    local next; next=$(_agy_scoped list_account_names | grep -Fxv "${name}" | head -1)
    if [[ -n "${next}" ]]; then
      _agy_require_stopped || return 1
      with_credential_lock _agy_switch_locked "${next}" || return 1
    else
      warn "'${name}' stays signed in to agy until you run /logout inside agy"
    fi
  fi
  rm -f "${creds}"
  _agy_scoped remove_from_order "${name}"
  ok "Deleted agy account '${name}'"
}

_agy_rename() {
  local old="${1:-}" new="${2:-}"
  [[ -n "${old}" && -n "${new}" ]] || { err "usage: relay agy rename <old-name> <new-name>"; return 1; }
  _agy_validate_name "${new}" || return 1
  _agy_exists "${old}" || { err "agy account '${old}' not found"; return 1; }
  _agy_exists "${new}" && { err "agy account '${new}' already exists"; return 1; }
  mv "$(_agy_creds "${old}")" "$(_agy_creds "${new}")"
  _agy_scoped rename_in_order "${old}" "${new}"
  ok "Renamed agy account '${B}${old}${R}' → '${B}${new}${R}'"
}

cmd_agy() {
  mkdir -p "${AGY_CREDS_STORE}"
  chmod 700 "${AGY_RELAY_DIR}" "${AGY_CREDS_STORE}" 2>/dev/null || true
  local sub="${1:-}" status=0
  [[ $# -gt 0 ]] && shift
  case "${sub}" in
    ""|list|ls)      _agy_require_keychain; _agy_list || status=$? ;;
    add)             _agy_add "$@" || status=$? ;;
    save)            _agy_save "$@" || status=$? ;;
    refresh)         _agy_refresh "$@" || status=$? ;;
    switch|sw|use)   _agy_switch "$@" || status=$? ;;
    remove|rm|del)   _agy_remove "$@" || status=$? ;;
    rename|mv)       _agy_rename "$@" || status=$? ;;
    *)               _agy_switch "${sub}" || status=$? ;;
  esac
  # The live copy is only a working file; never leave it behind.
  rm -f "$(_agy_live)"
  return "${status}"
}
