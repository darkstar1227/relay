<p align="center"><img src="assets/banner.png" alt="relay" width="600"></p>

A lightweight CLI tool for switching between multiple Claude Code accounts instantly.

Contributors: `relay` is generated from grouped sources; see [development](docs/development.md), [Rust core progress](docs/development-rust-core.md), and [per-stage SRE reports](docs/reports/sre-stages.md). Rust is currently development opt-in, not the published default.

## Platform Support

| Platform | Credential Storage |
|----------|--------------------|
| macOS | Keychain (`Claude Code-credentials`) |
| Linux / WSL | `~/.claude/.credentials.json` |
| Windows | `%USERPROFILE%\.claude\.credentials.json` |

## Requirements

- [`claude`](https://docs.anthropic.com/en/docs/claude-code) CLI installed
- macOS / Linux / WSL: `python3` available
- Windows: PowerShell 5.1+ (built into Windows 10/11)

---

## Installation

### npx (no install required)

Run once without installing anything permanently:

```bash
npx @dst-justin/relay install
```

This copies the `relay` script to `/usr/local/bin/relay` (or `~/bin/relay` as fallback). After that, use `relay` directly.

---

### npm (global install — recommended)

Requires Node.js 16+. Installs the `relay` command globally:

```bash
npm install -g @dst-justin/relay
```

To update later:

```bash
npm update -g @dst-justin/relay
# or from inside relay:
relay update
```

---

### macOS / Linux / WSL (manual, no Node.js)

```bash
git clone https://github.com/darkstar1227/relay.git
cd relay

# Make the script executable
chmod +x relay

# Install (copies script to /usr/local/bin)
./relay install
```

This copies the script to `/usr/local/bin/relay` (falls back to `~/bin/relay` if permissions are restricted).

#### Verify permissions

```bash
ls -l $(which relay)
# expected: -rwxr-xr-x ... or lrwxr-xr-x ...

ls -la ~/.claude-relay/
# expected: drwx------  ~/.claude-relay/
# expected: drwx------  ~/.claude-relay/credentials/
```

If any permissions are wrong:

```bash
chmod 700 ~/.claude-relay ~/.claude-relay/credentials
chmod 600 ~/.claude-relay/credentials/*.json
```

---

### Windows (CMD / PowerShell, manual)

If you prefer not to use npm, clone the repo and add it to PATH manually.

```powershell
git clone https://github.com/darkstar1227/relay.git
cd relay
```

**Add to PATH permanently:**

```powershell
$dir = (Get-Location).Path
[Environment]::SetEnvironmentVariable(
    "PATH",
    "$([Environment]::GetEnvironmentVariable('PATH','User'));$dir",
    "User"
)
```

Restart your terminal after running this.

**Allow the script to execute (first time only):**

```powershell
Unblock-File .\relay.ps1
```

**Verify:**

```powershell
relay help
```

---

## Quick Start

```bash
# Add your first account (opens browser — must run outside Claude Code)
relay add personal

# Add a second account
relay add work

# Switch accounts
relay 2        # by index
relay work     # by name
```

## Usage Inside Claude Code

Prefix commands with `!` to run them inline:

| Command | Description |
|---------|-------------|
| `!relay` | Account menu with 5-hour usage |
| `!relay 2` | Switch to account #2 |
| `!relay work` | Switch to account named "work" |
| `!relay status` | Detailed usage for current account |

## Account Management

| Command | Description |
|---------|-------------|
| `relay add <name>` | Add account via browser login |
| `relay add-force <name>` | Force re-login for existing account |
| `relay save <name>` | Save current login state as a named account |
| `relay rename <old> <new>` | Rename an account |
| `relay list` | Full list with weekly usage |
| `relay list --no-usage` | List without querying the API |
| `relay remove <name>` | Delete an account |
| `relay sessions` | Show all Claude Code sessions |
| `relay version` | Show current version |
| `relay update` | Check GitHub releases and update to the latest version |
| `relay uninstall` | Remove relay and all account data (macOS/Linux only) |
| `relay autoswitch config` | Interactive setup wizard |
| `relay autoswitch start` | Install and start background daemon |
| `relay autoswitch stop` | Stop and remove daemon |
| `relay autoswitch status` | Daemon state and per-account thresholds |
| `relay autoswitch log` | Recent auto-switch history |
| `relay warmup add <account> <HH:MM>` | Schedule an account warmup time |
| `relay warmup remove <account> [HH:MM]` | Remove one or all warmup times for an account |
| `relay warmup list` | Show configured warmup schedules |
| `relay warmup pause` / `relay warmup resume` | Temporarily pause or resume warmups |

## Codex CLI Accounts

`relay codex` switches OpenAI Codex CLI logins. It is separate from Claude accounts: the same name can exist in both, and switching one never touches the other. Both ChatGPT and API-key logins work.

| Command | Description |
|---------|-------------|
| `relay codex` | List Codex accounts and mark the active one (alias: `relay cx`) |
| `relay codex <name\|#>` | Switch by name or index (also `relay codex switch <name\|#>`) |
| `relay codex save <name>` | Save the current Codex login as `<name>` |
| `relay codex add <name>` | Run `codex login` and save the result; extra args go to `codex login`, e.g. `--device-auth` |
| `relay codex refresh <name>` | Log in again to replace an expired login; the new login must be the same account |
| `relay codex rename <old> <new>` | Rename a Codex account |
| `relay codex remove <name>` | Delete a Codex account; removing the active one switches to the next |

Start by saving the login you already have, then add the others:

```bash
relay codex save personal
relay codex add work
relay codex personal
```

- Snapshots live in `~/.claude-relay/codex/credentials/` (chmod 600). Switching replaces `auth.json` in `$CODEX_HOME` (default `~/.codex`).
- The active account is read from `auth.json` itself, so a direct `codex login` shows up correctly.
- Before replacing `auth.json`, relay saves its refreshed tokens back to the owning account. If relay has no copy of the current login, it refuses to switch until you `relay codex save <name>` or `codex logout`.
- Requires Codex's default file credential store: relay refuses to switch when `cli_auth_credentials_store` is `keyring`, `auto`, or `ephemeral`.
- Running Codex sessions need a restart to pick up the switch (`codex resume --last`). Usage display and autoswitch stay Claude-only.

## agy (Antigravity CLI) Accounts

`relay agy` switches Google logins for Google's Antigravity CLI (`agy`). Like Codex accounts, it is separate from Claude accounts. It currently supports macOS only, where agy keeps its login in the Keychain.

| Command | Description |
|---------|-------------|
| `relay agy` | List agy accounts and mark the active one |
| `relay agy <name\|#>` | Switch by name or index (also `relay agy switch <name\|#>`) |
| `relay agy save <name>` | Save the current agy login as `<name>` |
| `relay agy add <name>` | Sign out of agy, launch it so you can sign in to another Google account, and save the result |
| `relay agy refresh <name>` | Sign in again to replace an expired login; the new login must be the same account |
| `relay agy rename <old> <new>` | Rename an agy account |
| `relay agy remove <name>` | Delete an agy account; removing the active one switches to the next |

```bash
relay agy save personal
relay agy add work      # agy opens a browser sign-in; pick the work account, then quit agy
relay agy personal
```

- Quit every agy session first. A running agy keeps its token in memory and could write it back over the switch, so relay refuses while one runs.
- agy has no login command: with no saved login it signs in on launch. `relay agy add` relies on this. If agy exits without a new login, relay restores the previous one. In the browser, make sure you pick the other account; it may auto-select the previous one.
- Snapshots live in `~/.claude-relay/agy/credentials/` (chmod 600). Switching rewrites the Keychain item (service `gemini`, account `antigravity`) through `/usr/bin/security`, passing the login on stdin, never in argv.
- The active account is read from the Keychain itself, by the login's email. Before switching, relay saves the current login back to its account. If relay has no copy of it, or cannot read the Keychain (for example, when locked), it refuses to switch.
- Usage display and autoswitch stay Claude-only.

## Autoswitch

relay can automatically switch accounts when a 5-hour usage threshold is hit.

**Setup:**

```bash
relay autoswitch config   # interactive wizard
relay autoswitch start    # install daemon (launchd / systemd / cron)
relay autoswitch status   # verify it's running
```

**Config file** (`~/.claude-relay/autoswitch.json`):

```json
{
  "order": ["work", "personal", "backup"],
  "thresholds": { "work": 70, "personal": 80 },
  "poll": { "low_minutes": 10, "high_minutes": 2, "high_threshold": 50 }
}
```

- Only accounts listed in `order` with a `thresholds` entry participate.
- No config file = autoswitch disabled entirely.
- Manual switches (`!relay work`) are respected until that account hits its threshold.
- If all accounts are over threshold, relay switches to the least-used one.

## Warmup

Warmup runs a real, non-interactive `claude -p ping` call to Anthropic's API on your machine in the background at the scheduled time — it does not send your credentials anywhere, and it does not increase your weekly usage cap. It only starts your rolling 5-hour usage window earlier.

Use warmup when you want an account's 5-hour usage window to start before you sit down to work.

```bash
relay warmup add <account> <HH:MM>     # e.g. relay warmup add work 06:00
relay warmup remove <account> [HH:MM]
relay warmup list
relay warmup pause
relay warmup resume
```

Warmup requires the autoswitch daemon to be running (`relay autoswitch start`) to actually fire. `relay warmup add` warns if the daemon is not running.

**Config shape** (`~/.claude-relay/autoswitch.json`):

```json
{
  "warmup_enabled": true,
  "warmup": [
    { "account": "work", "time": "06:00" },
    { "account": "personal", "time": "08:30" }
  ]
}
```

## LiteLLM providers

Beyond subscription accounts, relay can route Claude Code through a [LiteLLM](https://docs.litellm.ai/) proxy — useful for supplementing subscription usage with other model providers.

```bash
relay provider add mylitellm --base-url http://localhost:4000 --token sk-your-litellm-key [--model claude-sonnet-4-5] [--discover-models]
relay provider list
relay provider use mylitellm   # routes every future `claude` launch through it
relay provider off             # stop routing, subscription account resumes
relay provider remove mylitellm
```

`--discover-models` lets Claude Code's `/model` picker show every model configured in your LiteLLM proxy's `config.yaml`, switchable live mid-session.

For a gateway serving non-Claude models, add `--fast-model <model>`. `relay run` then points Claude Code's haiku and background requests at that model, and its opus/sonnet aliases at `--model`, so no request names a Claude model the gateway lacks. Gateway discovery only keeps model IDs containing `claude` or `anthropic`, so pair this with `--no-discover-models`.

For a one-off session on a specific account or provider, without touching any global state:

```bash
relay run mylitellm -- -p "say hi"   # or any claude args
relay run work                       # same as relay work, then claude
```

Minimal LiteLLM `config.yaml`:
```yaml
model_list:
  - model_name: claude-sonnet-4-5
    litellm_params:
      model: openai/gpt-4o
      api_key: os.environ/OPENAI_API_KEY

general_settings:
  master_key: sk-your-litellm-master-key
```

## How It Works

relay stores a snapshot of each account's OAuth credentials in `~/.claude-relay/credentials/`. Switching writes the target account's credentials back into the store that Claude Code reads from.

Sessions live in `~/.claude/projects/` and are shared across all accounts — after switching, use `claude -c` to resume the last session or `claude --resume <id>` to pick a specific one.

> **Note:** `relay add` must be run in a regular Terminal, not inside Claude Code, because the browser login flow is not available inside an active session.

## Files

```
~/.claude-relay/
├── credentials/   # Per-account credential snapshots (chmod 700 on Unix)
├── meta/          # Per-account email cache
└── current        # Name of the active account
```

### Windows-specific files

| File | Purpose |
|------|---------|
| `relay.ps1` | Full PowerShell implementation |
| `relay.cmd` | Thin CMD wrapper — delegates to `relay.ps1` |


---

## Changelog

### v3.1.2 — 2026-12-07
- `relay run` with no name now launches Claude Code straight away on the local LiteLLM proxy provider (auto-starting the proxy); `relay run --menu` lists every account and provider.
- Add `relay proxy install` and automatic LiteLLM installation into a relay-owned venv at `~/.claude-relay/litellm-venv`, using uv when detected (PATH or common install paths), else `python3 -m venv`; the chosen environment is reported. Offered automatically by `proxy setup`, `proxy start` and `run`.

### v3.1.1 — 2026-12-07
- Add `relay proxy setup`: guided sign-in for Gemini API keys and ChatGPT/Codex logins, with several accounts per backend written in priority order so LiteLLM fails over automatically when one is rate limited.
- Add `relay proxy account add|list|remove`; `relay proxy start` now defaults to litellm.
- `relay run` with no name lists every account and provider, and `relay run <provider>` auto-starts the local LiteLLM proxy when the provider points at it.

### v3.1.0 — 2026-12-07
- Add `relay agy` (macOS): switch Google accounts for the Antigravity CLI by snapshotting its Keychain login, with the same identity-matching model as `relay codex`. Refuses while `agy` is running or the Keychain is unreadable, and never prints tokens.
- Add `relay proxy init --gemini` / `--chatgpt`: generate a LiteLLM config and register a provider so Claude Code can run on Gemini models or on LiteLLM's ChatGPT-subscription provider (ToS warning included). Both coexist in one proxy.
- Add `relay run <provider> --model`, `--fast-model` and `--pick` to choose or mix proxy models per launch.
- Add `provider add --fast-model` to map Claude Code's haiku/background requests to a separate model on non-Claude gateways (Python and Rust core).

### v3.0.1 — 2026-09-13
- Fix `relay remove` leaving the account switcher on an empty account: deleting the currently active account now auto-switches to the next remaining account instead of just clearing state.
- `relay remove` now also prunes the deleted account from `autoswitch.json`'s `order`/`thresholds`/`locks`, so the daemon never rotates onto a name with no credential file — warmup config is left untouched, so this never forces a warmup reconfigure.
- Fix the autoswitch daemon's rotation skipping the first account in the order list when the current account isn't in it (embedded daemon + Rust core).
- Harden the Rust core: native macOS Keychain access (no more secrets in process argv), atomic config writes deduped through one helper, best-effort daemon logging that can't take down the process, DST-safe local-time handling, and a stdin-write deadlock fix in the self-update downloader.

### v2.9.2 — 2026-09-08
- Fix `relay run <name> --codex` 404ing on every request — Codex's Responses wire API always POSTs `<base_url>/responses`, so relay now appends `/v1` to the provider's `base_url` for Codex runs (unless already present), matching the OpenAI-style convention the gateway expects.

### v2.9.1 — 2026-09-08
- Add `relay provider codex-models <name> [model1,model2,...]` — stores a rotation list of models for `--codex` runs (no argument shows the current list). Lets one LiteLLM provider serve both Claude Code (via its existing `discover_models`/`model`) and Codex CLI at once.
- `relay run <name> --codex` now falls back to that rotation list when the provider has no pinned `--model`: each invocation advances to the next model and persists the cursor, instead of hard-erroring.

### v2.9.0 — 2026-09-06
- Add `relay proxy` (alias `px`): manual-only local process supervisor for a LiteLLM proxy and a user-supplied "bridge" command — `init`/`start`/`stop`/`status`/`log`, plus `proxy bridge set-command '<cmd>'`. Never auto-started by the autoswitch daemon or any other relay command; no launchd/systemd registration, so nothing survives reboot without an explicit `relay proxy start` again.
- LiteLLM installs itself: `relay proxy install` (also offered automatically by `relay proxy setup`, `relay proxy start` and `relay run` when `litellm` is missing and you are on a terminal; `RELAY_AUTO_INSTALL=1` skips the question) creates a relay-owned virtualenv at `~/.claude-relay/litellm-venv` with `uv` when it is installed, otherwise `python3 -m venv` + pip, and installs `litellm[proxy]` there. A `litellm` already on your PATH is used first; nothing is installed globally.
- `relay proxy setup` is the guided way in: it asks for a port, lets you add Gemini API keys and/or ChatGPT/Codex logins (a hidden key prompt, or LiteLLM's device-code sign-in kept separate from your Codex CLI login), asks for models, writes the LiteLLM config, registers the `gemini` / `chatgpt` providers and offers to start the proxy. Add several accounts per backend and relay writes them in order with LiteLLM pre-call checks and a retry/cooldown policy, so when one account hits its rate limit requests automatically fail over to the next one. Manage them later with `relay proxy account add|list|remove <gemini|chatgpt> [name]` (restart the proxy afterwards). Gemini keys are stored chmod 600 under `~/.claude-relay/proxy/accounts/` and reach LiteLLM only through its environment, never argv or the config file.
- `relay run` with no name launches Claude Code straight away with the local proxy attached: it picks the provider that points at the local LiteLLM proxy (the one last used in this directory, else the first), starts the proxy if it is not running and waits for the port, then execs `claude`. Everything after `--` goes to Claude Code, `--model <m>` / `--fast-model <m>` / `--pick` choose models from the proxy config, and `relay run --menu` shows a numbered list of every Claude account and provider (including ones added later) to choose from instead.
- `relay proxy init --gemini [--model M] [--fast-model F] [--port P] [--force]` writes a LiteLLM config for Gemini models (key from `GEMINI_API_KEY`, never stored) and registers a `gemini` provider; `relay proxy init --chatgpt --model <name>` does the same for LiteLLM's ChatGPT-subscription provider (same ToS caveat; sign in once with LiteLLM's device-code login, which keeps its own token directory separate from your Codex CLI login). Then `relay proxy start litellm` and `relay run gemini` / `relay run chatgpt`. Pick any proxy model per launch with `relay run <provider> --model <name>` mix backends in one launch with `--model <main> --fast-model <background>` (e.g. a Gemini main model with a ChatGPT fast model), or pick interactively with `relay run <provider> --pick` (lists every model in the shared config, Gemini and ChatGPT together); inside Claude Code, `/model <name>` also switches to any model the proxy serves. Both can be set up and used at the same time: they share one LiteLLM process and config (assembled from per-backend fragments under `~/.claude-relay/proxy/backends/`), and `--force` only replaces the backend you name (or, if the config was hand-written, the whole file).
- `relay proxy init` (no flag) scaffolds a local LiteLLM config template (including a commented-out example for LiteLLM's own "ChatGPT Subscription" provider, with an inline warning that bridging a personal ChatGPT/Codex login this way may violate OpenAI's Terms of Service) — relay does not fill that section in or implement any token-bridging logic itself; the bridge process is entirely user-supplied.

### v2.8.0 — 2026-09-06
- **Removed** `relay provider use <name>` and `relay provider off` — the global "always-on" provider switch (which mutated `${CLAUDE_DIR}/settings.json`) is gone entirely. All provider usage now goes through `relay run <name>`, which never touches global state.
- Add Codex CLI as an alternate `relay run` exec target: `relay provider add <name> --codex` stores `agent=codex` (requires `--model`; `--discover-models`/`--subagent-model` are ignored with a warning), and `relay run <name> --codex`/`--claude` override the stored agent for a single invocation.
- Codex runs pass the LiteLLM `base_url`/`model` via `-c` TOML overrides; the auth token is handed to the `codex` process only through a child-process env var, never argv.

### v2.7.0 — 2026-09-04
- `relay provider add` now turns on gateway model discovery by default (previously required `--discover-models`); opt out with `--no-discover-models`.

### v2.6.0 — 2026-09-04
- Add `relay run -c`/`--continue`/`-r`/`--resume` — replays the last account/provider `relay run` used in the current directory, so a crashed or Ctrl-C'd one-off provider session can resume without retyping the provider name.

### v2.5.0 — 2026-08-12
- Add `--subagent-model` to `relay provider add`, storing a `subagent_model` field that `relay provider use`/`relay run` inject as `CLAUDE_CODE_SUBAGENT_MODEL` — lets a LiteLLM provider pin the subagent model independently of the main `ANTHROPIC_MODEL`.
- `relay provider list` now also shows `subagent_model` when set.
- Expand `relay help` with every subcommand's flags (provider add's `--base-url`/`--token`/`--model`/`--subagent-model`/`--discover-models`, `list -f`/`--no-usage`, `run -- <args>`, `warmup test`, aliases, etc.)

### v2.4.0 — 2026-07-25
- Add LiteLLM provider support: `relay provider add/list/use/off/remove` routes Claude Code through a LiteLLM proxy instead of a subscription account, via `${CLAUDE_DIR}/settings.json`'s env block (never touches Keychain/credentials).
- Add `relay run <name>` for a one-off session pinned to a specific account or provider, independent of any global switch.

### v2.3.1 — 2026-07-12
- Fix: autoswitch daemon now auto-redeploys and restarts after relay itself is updated — previously the daemon file was only regenerated by `relay autoswitch start`, so an already-running daemon would silently keep running stale code (missing new features and previously-fixed bugs) until manually restarted
- Fix: `relay reorder` no longer drops accounts omitted from the typed order — they're now appended in their prior relative order instead of being silently removed from autoswitch rotation
- Fix: autoswitch reorder wizard no longer discards a typed order; supports concatenated digit shorthand (e.g. `231`)
- Add: standalone `relay reorder` command
- Fix: lock/warmup auto-default configs, autoswitch daemon auto-default order, and `render_table` all respect the persisted account order file instead of falling back to alphabetical sort
- Fix: account order file stays in sync on add/save/remove/rename

### v2.3.0 — 2026-07-10
- Add scheduled warmup: `relay warmup add/remove/list/pause/resume` to pre-warm a 5hr session at set times
- Daemon warmup engine (`check_warmup`/`do_warmup`) fires scheduled warmups; always pings (`claude -p ping`) on fire rather than skipping when the account looks "already active" — an idle-overnight account was silently missing its pre-warm
- Daemon now records the resolved `claude` binary path at autoswitch start, so it can find it regardless of the daemon's runtime PATH
- Add warmup health warning to `relay status`
- Fix: unify the cross-process credential lock across bash and Python — the bash mkdir-based fallback (used on macOS, which lacks `flock(1)`) never actually synchronized against the daemon's `fcntl.flock()`, defeating the lock's purpose; also fixes a TOCTOU race in token refresh where the current-account file was read before the lock was acquired
- Refactor: atomic JSON writes for the daemon usage cache, preventing corruption from concurrent writes

### v2.2.7 — 2026-07-05
- `relay lock <name>` / `relay unlock <name>`: lock an account so it won't be cycled back to when over its usage threshold
- `relay lock` (no args): show locked accounts
- Autoswitch daemon now auto-enables with default 80% threshold when 2+ accounts exist — no config required
- Cycling follows `order` sequence; locked+over-threshold accounts are skipped; if all candidates are blocked, stays on current account and notifies
- Lock badge (🔒) shown in `relay list` and `relay autoswitch status`

### v2.2.6 — 2026-07-04
- `relay status -f` / `relay status --follow`: live-refresh current account status, same 30-second interval as `relay list -f`

### v2.2.5 — 2026-07-04
- `relay list -f` / `relay list --follow`: live-refresh mode — clears the screen and redraws the account table every 30 seconds, Ctrl+C to exit

### v2.2.4 — 2026-07-04
- Fix: `relay switch` from another terminal no longer gets clobbered by a concurrent `relay list` / `!relay` menu run. Root cause: `try_refresh()` in the parallel usage-fetch used a stale snapshot of the current account, causing it to write the old account's refreshed token back to keychain and undo the switch. Now reads `CURRENT_FILE` freshly at write time.
- Active sessions pick up an account switch on the next message without restarting

### v2.2.3 — 2026-06-28
- Fix OAuth token refresh: use correct endpoint (`/v1/oauth/token`), required `client_id`, and `anthropic-version: oauth-2025-04-20` header — `relay refresh-all` now works

### v2.2.0 — 2026-06-28
- Silent OAuth auto-refresh: `relay list` and `relay status` now silently refresh expired tokens using the stored `refreshToken` — no browser login needed for routine expiry
- Pre-emptive refresh: tokens are refreshed 5 minutes before expiry, not just after
- Autoswitch daemon now refreshes tokens proactively every 30 minutes and on expiry detection, ensuring the daemon never switches to a dead account
- New `relay refresh-all` command: silently refreshes all accounts via OAuth in one go
- Windows (`relay.ps1`): token refresh wired into `Show-Table` usage loop

### v2.1.1 — 2026-06-24
- Display current version and latest version at the end of `list`, `status`, `relay` (menu), `sessions`, and `help` commands
- Background version check (24h cache) — non-blocking, never slows down output
- `relay update` now detects original install method: uses `npm install -g` for npm installs, `git pull` for git clones, and direct GitHub download for bare script copies
- `npm install -g` post-install script automatically patches `~/.bashrc`, `~/.zshrc`, `~/.profile`, and fish `config.fish` if the npm bin dir is missing from PATH

### v2.1.3 — 2026-06-24
- `relay autoswitch` with no subcommand: auto-routes to config wizard (first time) or status panel (already configured)
- Autoswitch status and log panels now show version info and update notice at the bottom
- Status panel shows available commands inline

### v2.1.2 — 2026-06-24
- Improve autoswitch config wizard: 3-step flow with numbered account list, space-separated number input for order, visual chain preview (`work → personal → (cycle)`), and summary after save
- `relay update` now writes the live-fetched version to cache immediately, so display commands reflect the latest version without waiting 24h

### v2.1.0 — 2026-06-24
- Upgraded GitHub Actions workflow to `actions/checkout@v6` and `actions/setup-node@v6` (Node 24 runtime, removes Node 20 deprecation warning)

### v2.0.2 — 2026-06-23
- Skip `npm install` during `relay update` when already on the latest version or when version check fails

## License

MIT © [darkstar1227](https://github.com/darkstar1227)
