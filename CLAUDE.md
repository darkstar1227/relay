# relay

Multi-account switcher for Claude Code.

## Package

npm: `@dst-justin/relay` (scoped, public)  
GitHub: `darkstar1227/relay`

## Architecture

The root `relay` is generated: edit `src/shell`, `src/python`, and `src/manifest.json`, then run `npm run build`. Do not edit generated `relay` directly. The opt-in Rust core lives under `crates/relay-core`; run `npm run test:core`. Current migration boundaries and per-stage SRE evidence are in `docs/development-rust-core.md` and `docs/reports/sre-stages.md`. Key pieces:
- Command dispatch is a single `case` at the bottom of the file (search `cmd_<name>` for each subcommand's implementation).
- The autoswitch daemon is Python, embedded as a heredoc inside `relay` (`_extract_daemon()`) and written out to `~/.claude-relay/autoswitch-daemon.py` at install time. It's managed via a macOS launchd plist or Linux systemd user service — there is no separate daemon source file in this repo.
- Credentials: macOS uses Keychain (service `Claude Code-credentials`); Linux uses `~/.claude/.credentials.json`. Relay's own per-account store lives at `~/.claude-relay/credentials/<name>.json`.
- Account display/switch order is persisted in `~/.claude-relay/order` (one name per line, add-order) — this is the single source of truth for ordering; every listing/index/autoswitch-default path reads it instead of sorting filenames. Self-healing: stale entries are dropped and untracked credential files are appended automatically. Use `relay reorder` to change it.
- LiteLLM provider mode: `~/.claude-relay/providers/<name>.json` (chmod 600, same convention as account credentials) stores `base_url`/`auth_token`/`model`/`discover_models`/`agent` for each configured LiteLLM proxy. There is no global "always-on" provider switch — all provider usage goes through `relay run <name>`, a one-off exec that never touches `${CLAUDE_DIR}/settings.json`: for an account it's switch-then-exec `claude`; for a provider it defaults to `claude --settings '<inline JSON>'` unless the provider's `agent` field (or a `--codex`/`--claude` override passed to `relay run`) selects Codex CLI instead, in which case it execs `codex` with `-c model_provider=...` TOML overrides and the auth token passed only via a child-process env var (`RELAY_CODEX_API_KEY`), never in argv. `relay provider add <name> --codex` sets `agent=codex` (requires `--model`; `--discover-models`/`--subagent-model` don't apply to Codex). An optional `fast_model` field (`--fast-model`) makes `relay run` map Claude Code's haiku/background requests to it and opus/sonnet to `model`, for gateways serving non-Claude models.
- Codex accounts (`relay codex`, `src/shell/codex-accounts.sh`): snapshots of Codex's `auth.json` at `~/.claude-relay/codex/credentials/<name>.json`, independent of Claude accounts. There is no current-account pointer: the active account is the snapshot whose identity (`codex-identity` data operation, from the `id_token` claims or API key) matches the live `auth.json`. `relay.ps1` has its own port of this logic. Autoswitch and usage display do not cover Codex.
- agy accounts (`relay agy`, `src/shell/agy-accounts.sh`): macOS only. agy keeps its Google login in the Keychain (service `gemini`, account `antigravity`, a go-keyring `go-keyring-base64:` value written via `/usr/bin/security`). Snapshots of that raw value live at `~/.claude-relay/agy/credentials/<name>.json`; the active account is the one whose `agy-identity` (login email) matches the live item. Writes go through `security -i` on stdin, never argv. A Keychain read failure other than exit 44 (not found) must be treated as unreadable, never as signed out. relay refuses while an `agy` process runs. Tests override `RELAY_AGY_KEYCHAIN_SERVICE` and `RELAY_AGY_PROCESS_NAME` and use a fake `security`; never touch the real item. No `relay.ps1` port.
- Gotcha: on macOS, `relay` deliberately prefers `/usr/bin/python3` over a Homebrew python3 — the system Python uses the correct TLS cert store, Homebrew's often doesn't (see comment at `relay:19-25`).

Known issues and in-flight design context: see `TODOS.md` and `docs/plans/*.md`.

## Version

Single source of truth: `package.json` → `"version"`

The `relay` script reads version from `package.json` at runtime — no hardcoded version anywhere else.

**Before every npm publish**, bump `package.json` version:
- patch (bug fix): `npm version patch`
- minor (new feature): `npm version minor`
- major (breaking): `npm version major`

These commands update `package.json` AND create a git tag automatically.

## Publish checklist

```bash
npm version patch        # or minor/major
git push && git push --tags
npm publish --access public
```

**Every version bump must also:**
1. Add an entry to the `## Changelog` section in `README.md` — format:
   ```
   ### vX.Y.Z — YYYY-MM-DD
   - what changed (one bullet per meaningful change)
   ```
2. Create a GitHub release for the tag with the same release notes:
   ```bash
   gh release create vX.Y.Z --title "vX.Y.Z" --notes "$(cat <<'EOF'
   - what changed
   EOF
   )"
   ```

## Files

- `relay` — main bash script (macOS/Linux)
- `relay.js` — npm entry point, routes to relay or relay.ps1
- `relay.ps1` — PowerShell version (Windows)
- `relay.cmd` — Windows cmd shim

## Skill routing

When the user's request matches an available skill, invoke it via the Skill tool. When in doubt, invoke the skill.

Key routing rules:
- Product ideas/brainstorming → invoke /office-hours
- Strategy/scope → invoke /plan-ceo-review
- Architecture → invoke /plan-eng-review
- Design system/plan review → invoke /design-consultation or /plan-design-review
- Full review pipeline → invoke /autoplan
- Bugs/errors → invoke /investigate
- QA/testing site behavior → invoke /qa or /qa-only
- Code review/diff check → invoke /review
- Visual polish → invoke /design-review
- Ship/deploy/PR → invoke /ship or /land-and-deploy
- Save progress → invoke /context-save
- Resume context → invoke /context-restore
- Author a backlog-ready spec/issue → invoke /spec

<!-- OPENWIKI:START -->

## OpenWiki

This repository uses OpenWiki for recurring code documentation. Start with `openwiki/quickstart.md`, then follow its links to architecture, workflows, domain concepts, operations, integrations, testing guidance, and source maps.

The scheduled OpenWiki GitHub Actions workflow refreshes the repository wiki. Do not hand-edit generated OpenWiki pages unless explicitly asked; prefer updating source code/docs and letting OpenWiki regenerate.

<!-- OPENWIKI:END -->
