_run_history_dir() { printf '%s/run-history' "${RELAY_DIR}"; }

# Per-directory "last name run here" pointer so `relay run -c`/`--resume` can
# replay the same account/provider without retyping it — a crashed or
# Ctrl-C'd `relay run <provider>` has no other record of what backend that
# session used, since exec replaces the process before any trap could fire.
_run_history_key() { printf '%s' "${PWD}" | cksum | awk '{print $1}'; }

_run_record_last() {
  mkdir -p "$(_run_history_dir)"
  printf '%s' "$1" > "$(_run_history_dir)/$(_run_history_key)"
}

_run_last_name_for_cwd() {
  local f; f="$(_run_history_dir)/$(_run_history_key)"
  [[ -f "${f}" ]] && cat "${f}"
}

# Lists the model names the local LiteLLM config serves and asks which to use.
_run_pick_model() {
  local models=() line
  [[ -f "${PROXY_LITELLM_CONFIG}" ]] || { err "No LiteLLM config — run 'relay proxy init --gemini|--chatgpt' first" >&2; return 1; }
  while IFS= read -r line; do models+=("${line}"); done < <(sed -n 's/^[[:space:]]*-[[:space:]]*model_name:[[:space:]]*//p' "${PROXY_LITELLM_CONFIG}")
  [[ ${#models[@]} -gt 0 ]] || { err "No models listed in ${PROXY_LITELLM_CONFIG}" >&2; return 1; }
  local i=1 m choice
  for m in "${models[@]}"; do printf '    %d) %s\n' "${i}" "${m}" >&2; i=$((i+1)); done
  printf '  Model [1-%d]: ' "${#models[@]}" >&2
  read -r choice || return 1
  case "${choice}" in ''|*[!0-9]*) err "Invalid choice" >&2; return 1 ;; esac
  [[ "${choice}" -ge 1 && "${choice}" -le ${#models[@]} ]] || { err "Invalid choice" >&2; return 1; }
  printf '%s' "${models[$((choice-1))]}"
}

# `relay run` with no name: one numbered list of every account and provider.
# New providers (relay provider add / relay proxy setup) show up automatically.
_run_menu() {
  local items=() kinds=() n choice i=1
  while IFS= read -r n; do [[ -n "${n}" ]] && { items+=("${n}"); kinds+=("account"); }; done < <(list_account_names)
  while IFS= read -r n; do [[ -n "${n}" ]] && { items+=("${n}"); kinds+=("provider"); }; done < <(list_provider_names)
  [[ ${#items[@]} -gt 0 ]] || { err "No accounts or providers yet — add one with 'relay add', 'relay provider add' or 'relay proxy setup'" >&2; return 1; }
  hdr "relay run — pick a target" >&2
  for n in "${items[@]}"; do
    printf '    %d) %-18s %s\n' "${i}" "${n}" "${D}${kinds[$((i-1))]}${R}" >&2
    i=$((i+1))
  done
  printf '  Choice [1-%d]: ' "${#items[@]}" >&2
  read -r choice || return 1
  case "${choice}" in ''|*[!0-9]*) err "Invalid choice" >&2; return 1 ;; esac
  [[ "${choice}" -ge 1 && "${choice}" -le ${#items[@]} ]] || { err "Invalid choice" >&2; return 1; }
  printf '%s' "${items[$((choice-1))]}"
}

# If a provider points at the local LiteLLM proxy and it is not running, start
# it and wait for the port, so `relay run <provider>` just works.
_run_ensure_proxy() {
  local base_url="$1" port
  case "${base_url}" in
    http://127.0.0.1:*|http://localhost:*) port="${base_url##*:}"; port="${port%%/*}" ;;
    *) return 0 ;;
  esac
  [[ -f "${PROXY_LITELLM_CONFIG}" ]] || return 0
  (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null && return 0
  litellm_ensure || { warn "Local proxy on port ${port} is down and LiteLLM is not installed — run: relay proxy install"; return 0; }
  log "Starting the local LiteLLM proxy on port ${port}…"
  _proxy_pid_alive litellm || cmd_proxy_start litellm --port "${port}" >&2
  local waited=0 limit="${RELAY_PROXY_WAIT_SECONDS:-30}"
  while [[ "${waited}" -lt "${limit}" ]]; do
    (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null && { ok "Proxy is ready"; return 0; }
    sleep 1; waited=$((waited+1))
  done
  warn "Proxy not answering on port ${port} yet — check: relay proxy log litellm"
  return 0
}

# Bare `relay run`: the provider that fronts the local LiteLLM proxy. Prefers
# the one last run in this directory, else the first; none -> empty output.
_run_default_target() {
  local n u first="" last; last=$(_run_last_name_for_cwd)
  while IFS= read -r n; do
    [[ -z "${n}" ]] && continue
    u=$(_provider_field "${n}" base_url) || continue
    case "${u}" in http://127.0.0.1:*|http://localhost:*) ;; *) continue ;; esac
    [[ "${n}" == "${last}" ]] && { printf '%s' "${n}"; return 0; }
    [[ -z "${first}" ]] && first="${n}"
  done < <(list_provider_names)
  printf '%s' "${first}"
}

cmd_run() {
  local name="${1:-}" from_menu=0
  case "${name}" in
    --menu) name=$(_run_menu) || exit 1; from_menu=1; shift ;;
    ''|--model|--fast-model|--pick|--codex|--claude|--)
      name=$(_run_default_target)
      [[ -z "${name}" ]] && { name=$(_run_menu) || exit 1; }
      from_menu=1 ;;
  esac

  case "${name}" in
    -c|--continue|-r|--resume)
      # Reuse the last account/provider run from this directory; leave "$@"
      # untouched so -c/--resume (and any session id after it) still reach claude.
      name=$(_run_last_name_for_cwd)
      [[ -z "${name}" ]] && { err "No previous 'relay run <name>' recorded for this directory — run 'relay run <name>' once first"; exit 1; }
      ;;
    *)
      [[ "${from_menu}" == 1 ]] || shift
      ;;
  esac

  local agent_override="" model_override="" fast_override="" pick=0
  while :; do
    case "${1:-}" in
      --codex) agent_override="codex"; shift ;;
      --claude) agent_override="claude"; shift ;;
      --model) model_override="${2:-}"; [[ -z "${model_override}" ]] && { err "--model needs a value"; exit 1; }; shift 2 ;;
      --fast-model) fast_override="${2:-}"; [[ -z "${fast_override}" ]] && { err "--fast-model needs a value"; exit 1; }; shift 2 ;;
      --pick) pick=1; shift ;;
      *) break ;;
    esac
  done
  [[ "${1:-}" == "--" ]] && shift

  if account_exists "${name}"; then
    if [[ "${agent_override}" == "codex" ]]; then
      err "'${name}' is an account (Claude OAuth credential) — --codex is not valid for accounts"
      exit 1
    fi
    require_claude
    _run_record_last "${name}"
    do_switch "${name}"
    exec "${REAL_CLAUDE}" "$@"
  elif provider_exists "${name}"; then
    local agent="${agent_override}"
    if [[ -z "${agent}" ]]; then
      agent=$(_provider_field "${name}" agent) || return $?
    fi
    [[ -z "${agent}" ]] && agent="claude"

    _run_record_last "${name}"
    local base_url token model subagent_model fast_model discover settings_file
    base_url=$(_provider_field "${name}" base_url) || return $?
    token=$(_provider_field "${name}" auth_token) || return $?
    model=$(_provider_field "${name}" model) || return $?
    subagent_model=$(_provider_field "${name}" subagent_model) || return $?
    fast_model=$(_provider_field "${name}" fast_model) || return $?
    discover=$(_provider_discover "${name}") || return $?
    _run_ensure_proxy "${base_url}"
    if [[ "${pick}" == 1 ]]; then
      model_override=$(_run_pick_model) || exit 1
    fi
    [[ -n "${model_override}" ]] && model="${model_override}"
    [[ -n "${fast_override}" ]] && fast_model="${fast_override}"

    if [[ "${agent}" == "codex" ]]; then
      require_codex
      if [[ -z "${model}" ]]; then
        model=$(_relay_data codex-model-pick "$(provider_file "${name}")") || return $?
        [[ -n "${model}" ]] && ok "Rotated Codex model for '${name}': ${model}"
      fi
      [[ -z "${model}" ]] && { err "Provider '${name}' has no --model or codex_models set — Codex requires an explicit model (no discovery fallback)"; exit 1; }

      # Codex's Responses wire API always POSTs "${base_url}/responses" — the
      # OpenAI-style convention is a base_url that already ends in /v1, so
      # append it here unless the provider's base_url already has it.
      local codex_base_url="${base_url}"
      case "${codex_base_url}" in
        */v1) ;;
        *) codex_base_url="${codex_base_url%/}/v1" ;;
      esac

      local base_url_toml model_toml
      base_url_toml=$(_toml_str "${codex_base_url}")
      model_toml=$(_toml_str "${model}")

      local codex_args=(
        -c model_provider="relay"
        -c model_providers.relay.name="relay"
        -c "model_providers.relay.base_url=${base_url_toml}"
        -c model_providers.relay.env_key="RELAY_CODEX_API_KEY"
        -c model_providers.relay.wire_api="responses"
        -c model_providers.relay.stream_idle_timeout_ms=600000
        -c "model=${model_toml}"
      )
      RELAY_CODEX_API_KEY="${token}" exec "${REAL_CODEX}" "${codex_args[@]}" "$@"
    fi

    require_claude

    # Opportunistic cleanup: a prior `relay run <provider>` can't clean up
    # after itself (exec replaces the process, so no trap ever fires) —
    # sweep anything old enough that the session which created it has
    # almost certainly ended, so these don't accumulate indefinitely.
    find "${RELAY_DIR}" -maxdepth 1 -name '.run-settings.*' -mtime +1 -delete 2>/dev/null || true

    # Written to a chmod-600 file under RELAY_DIR (mktemp's default file
    # mode is already 0600) rather than passed inline via `claude`'s own
    # argv — the exec'd claude process's cmdline would otherwise expose
    # this provider's auth token to any local user via `ps`/`ps aux` for
    # the entire session lifetime.
    settings_file=$(mktemp "${RELAY_DIR}/.run-settings.XXXXXX")
    RELAY_RUN_BASE_URL="${base_url}" \
    RELAY_RUN_TOKEN="${token}" \
    RELAY_RUN_MODEL="${model}" \
    RELAY_RUN_SUBAGENT_MODEL="${subagent_model}" \
    RELAY_RUN_FAST_MODEL="${fast_model}" \
    RELAY_RUN_DISCOVER="${discover}" \
    RELAY_RUN_SETTINGS_FILE="${settings_file}" \
    _relay_data run-settings || return $?

    exec "${REAL_CLAUDE}" --settings "${settings_file}" "$@"
  else
    err "Unknown account or provider: ${name}"
    exit 1
  fi
}
