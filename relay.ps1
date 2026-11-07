#!/usr/bin/env pwsh
# ─────────────────────────────────────────────────────────────────────────────
# relay.ps1 — multi-account switcher for Claude Code  (Windows / PowerShell 5.1+)
# Usage: relay [command] [args...]
#   relay list          show accounts with usage
#   relay add <name>    add account via browser login
#   relay 2 / relay work  switch by index or name
# ─────────────────────────────────────────────────────────────────────────────
param(
    [Parameter(Position = 0)] [string]$Cmd  = "",
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)] [string[]]$Rest = @()
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$RELAY_DIR    = Join-Path $HOME ".claude-relay"
$CREDS_STORE  = Join-Path $RELAY_DIR "credentials"
$META_STORE   = Join-Path $RELAY_DIR "meta"
$CURRENT_FILE = Join-Path $RELAY_DIR "current"
$CLAUDE_DIR   = Join-Path $HOME ".claude"
$LIVE_CREDS   = Join-Path $CLAUDE_DIR ".credentials.json"

# ── ANSI colors ───────────────────────────────────────────────────────────────
$e  = [char]27
$R  = "$e[0m"; $B = "$e[1m"; $D = "$e[2m"
$CY = "$e[36m"; $GR = "$e[32m"; $YL = "$e[33m"; $RD = "$e[31m"; $MG = "$e[35m"

# Enable VT processing on legacy Windows Console (no-op in Windows Terminal / pwsh)
if ($env:OS -eq "Windows_NT") {
    try {
        Add-Type -Name VTEnable -Namespace Win32 -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int h);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint m);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint m);
'@ -ErrorAction SilentlyContinue
        $h = [Win32.VTEnable]::GetStdHandle(-11); $m = 0u
        [Win32.VTEnable]::GetConsoleMode($h, [ref]$m) | Out-Null
        [Win32.VTEnable]::SetConsoleMode($h, ($m -bor 4)) | Out-Null
    } catch {}
}

function fLog($t)  { Write-Host "  ${CY}->  ${R}$t" }
function fOk($t)   { Write-Host "  ${GR}✓${R} $t" }
function fWarn($t) { Write-Host "  ${YL}⚠${R} $t" }
function fErr($t)  { Write-Host "  ${RD}✗${R} $t" }
function fHdr($t)  {
    Write-Host ""
    Write-Host "  ${B}${MG}${t}${R}"
    Write-Host "  ${D}─────────────────────────────────────${R}"
}

# ── Directory setup ───────────────────────────────────────────────────────────
foreach ($dir in @($CREDS_STORE, $META_STORE, $CLAUDE_DIR)) {
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
}

# ── Core helpers ──────────────────────────────────────────────────────────────
function Get-CurrentName {
    if (Test-Path $CURRENT_FILE) { ([System.IO.File]::ReadAllText($CURRENT_FILE)).Trim() }
    else { "" }
}
function Get-CredsPath($n) { Join-Path $CREDS_STORE "$n.json" }
function Get-MetaPath($n)  { Join-Path $META_STORE $n }
function Test-Account($n)  { Test-Path (Get-CredsPath $n) }

function Get-AccountNames {
    if (-not (Test-Path $CREDS_STORE)) { return @() }
    @(Get-ChildItem $CREDS_STORE -Filter "*.json" | ForEach-Object { $_.BaseName } | Sort-Object)
}

function Get-AccountByIndex([int]$i) {
    $names = Get-AccountNames
    if ($i -lt 1 -or $i -gt $names.Count) { return $null }
    $names[$i - 1]
}

# Write UTF-8 without BOM (JSON files must not have BOM)
function Write-NoBOM($path, $content) {
    [System.IO.File]::WriteAllText($path, $content, [System.Text.UTF8Encoding]::new($false))
}

function Get-First($arr)         { $arr | Where-Object { $_ -ne '--no-usage' } | Select-Object -First 1 }
function Get-Second($arr)        { $arr | Where-Object { $_ -ne '--no-usage' } | Select-Object -Skip 1 -First 1 }

# ── Live credential store ──────────────────────────────────────────────────────
# Claude Code on Windows stores OAuth credentials at $HOME\.claude\.credentials.json
function Read-LiveCreds {
    if (Test-Path $LIVE_CREDS) { return [System.IO.File]::ReadAllText($LIVE_CREDS).Trim() }
    return $null
}

function Get-Token($json) {
    try { return ($json | ConvertFrom-Json).claudeAiOauth.accessToken } catch { return "" }
}

# ── Email meta ────────────────────────────────────────────────────────────────
function Get-EmailFromClaude {
    $f = Join-Path $HOME ".claude.json"
    if (-not (Test-Path $f)) { return "" }
    try { return (Get-Content $f -Raw | ConvertFrom-Json).oauthAccount.emailAddress } catch { return "" }
}

function Get-MetaEmail($n) {
    $f = Get-MetaPath $n
    if (Test-Path $f) { return [System.IO.File]::ReadAllText($f).Trim() }
    return "—"
}

function Save-MetaEmail($n) {
    $email = Get-EmailFromClaude
    if ($email) { Write-NoBOM (Get-MetaPath $n) $email }
}

# ── Usage API ─────────────────────────────────────────────────────────────────
function Get-Usage($tok) {
    try {
        return Invoke-RestMethod "https://api.anthropic.com/api/oauth/usage" `
            -Headers @{ Authorization = "Bearer $tok"; "User-Agent" = "relay/2.0" } `
            -TimeoutSec 6
    } catch { return $null }
}

# ponytail: intentional copy of try_refresh() — relay.ps1 is a standalone Windows script
function Invoke-TokenRefresh($credPath) {
    try {
        $d     = Get-Content $credPath -Raw | ConvertFrom-Json
        $oauth = $d.claudeAiOauth
        $rt    = $oauth.refreshToken
        if (-not $rt) { return $null }
        $body  = "grant_type=refresh_token&refresh_token=$([System.Uri]::EscapeDataString($rt))&client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e"
        $resp  = Invoke-RestMethod "https://api.anthropic.com/v1/oauth/token" -Method Post `
                     -Body $body -ContentType "application/x-www-form-urlencoded" `
                     -Headers @{ "User-Agent" = "relay/2.0"; "anthropic-version" = "oauth-2025-04-20" } -TimeoutSec 10
        $oauth.accessToken = $resp.access_token
        if ($resp.refresh_token) { $oauth.refreshToken = $resp.refresh_token }
        $expiresIn = 3600
        if ($null -ne $resp.expires_in) { $expiresIn = $resp.expires_in }
        $expiresMs = [System.DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + $expiresIn * 1000
        $oauth | Add-Member -NotePropertyName expiresAt -NotePropertyValue $expiresMs -Force
        $d.claudeAiOauth = $oauth
        $d | ConvertTo-Json -Depth 10 | Set-Content $credPath -Encoding UTF8
        return $resp.access_token
    } catch { return $null }
}

function New-Bar([int]$pct, [int]$w = 10) {
    $f = [int]([Math]::Round($pct / 100.0 * $w))
    $c = if ($pct -lt 50) { $GR } elseif ($pct -lt 80) { $YL } else { $RD }
    return "${c}[$('█' * $f)$('░' * ($w - $f))]${R}"
}

function New-ResetStr($iso) {
    try {
        $ts = [System.DateTimeOffset]::Parse($iso)
        $s  = ($ts - [System.DateTimeOffset]::UtcNow).TotalSeconds
        if ($s -le 0) { return "resetting" }
        $h = [int]($s / 3600); $m = [int](($s % 3600) / 60)
        return "${h}h$($m.ToString('00'))m"
    } catch { return "—" }
}

function New-5hrStr($u) {
    if (-not $u -or -not $u.five_hour) { return "—" }
    $fh  = $u.five_hour
    $pct = if ($null -ne $fh.utilization) { [int]$fh.utilization } else { 0 }
    $t   = if ($fh.resets_at) { New-ResetStr $fh.resets_at } else { "—" }
    $c   = if ($pct -lt 50) { $GR } elseif ($pct -lt 80) { $YL } else { $RD }
    "$(New-Bar $pct) ${c}$($pct.ToString().PadLeft(3))%${R} ${D}($t)${R}"
}

function New-7dStr($u) {
    if (-not $u -or -not $u.seven_day -or $null -eq $u.seven_day.utilization) { return "—" }
    $pct = [int]$u.seven_day.utilization
    $f   = [int]([Math]::Round($pct / 100.0 * 8))
    $c   = if ($pct -lt 50) { $GR } elseif ($pct -lt 80) { $YL } else { $RD }
    "${c}[$('█' * $f)$('░' * (8 - $f))]${R} ${c}${pct}%${R}"
}

# ── Sync live → snapshot ──────────────────────────────────────────────────────
function Sync-Creds {
    $cur = Get-CurrentName
    if (-not $cur -or -not (Test-Account $cur)) { return }
    $live = Read-LiveCreds
    if ($live) { Write-NoBOM (Get-CredsPath $cur) $live }
}

# ── Table rendering ───────────────────────────────────────────────────────────
function Show-Table([string]$mode, [bool]$noUsage = $false) {
    $names = Get-AccountNames
    if (-not $names) {
        fWarn "No accounts yet. Run: ${B}relay add <name>${R}"
        return
    }
    $cur   = Get-CurrentName
    $usage = @{}

    if (-not $noUsage) {
        Write-Host "  ${D}fetching usage...${R}" -NoNewline
        foreach ($n in $names) {
            $credPath = Get-CredsPath $n
            $raw = Get-Content $credPath -Raw -ErrorAction SilentlyContinue
            $tok = Get-Token $raw
            if ($tok) {
                # Pre-emptive: try refresh if within 5 minutes of expiry
                try {
                    $oauth = ($raw | ConvertFrom-Json).claudeAiOauth
                    $expiresAt = $oauth.expiresAt
                    $nowMs = [System.DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    if ($expiresAt -and $nowMs -gt ($expiresAt - 300000)) {
                        $newTok = Invoke-TokenRefresh $credPath
                        if ($newTok) { $tok = $newTok }
                    }
                } catch {}
                $usage[$n] = Get-Usage $tok
            } else { $usage[$n] = $null }
        }
        Write-Host "`r$(' ' * 25)`r" -NoNewline
    }

    if ($mode -eq 'quick') {
        Write-Host ""
        Write-Host "  ${B}${MG}relay${R} ${D}— switch account${R}"
        Write-Host "  ${D}$('─' * 45)${R}"
        for ($i = 0; $i -lt $names.Count; $i++) {
            $n     = $names[$i]; $isCur = ($n -eq $cur)
            $marker = if ($isCur) { "${GR}${B}●${R}" } else { "${D}$($i+1)${R}" }
            $nc     = if ($isCur) { "${GR}${B}" } else { $B }
            $u5     = if (-not $noUsage) { New-5hrStr $usage[$n] } else { "" }
            Write-Host "  $marker  ${nc}$($n.PadRight(12))${R}  ${D}$((Get-MetaEmail $n).PadRight(26))${R}  $u5"
        }
        Write-Host ""
        Write-Host "  ${D}switch:${R} ${CY}relay <index or name>${R}   ${D}details:${R} ${CY}relay status${R}"
        Write-Host ""
    } else {
        Write-Host "  ${B}$('#'.PadRight(3))$('account'.PadRight(13)) $('email'.PadRight(28)) 5hr usage                   7d usage${R}"
        Write-Host "  ${D}$('─' * 80)${R}"
        for ($i = 0; $i -lt $names.Count; $i++) {
            $n     = $names[$i]; $isCur = ($n -eq $cur)
            $marker = if ($isCur) { "${GR}●${R}" } else { " " }
            $nc     = if ($isCur) { "${GR}${B}" } else { $B }
            $u5     = if (-not $noUsage) { New-5hrStr $usage[$n] } else { "—" }
            $u7     = if (-not $noUsage) { New-7dStr  $usage[$n] } else { "—" }
            Write-Host "  $marker ${D}$($i+1) ${R}${nc}$($n.PadRight(12))${R} $((Get-MetaEmail $n).PadRight(28)) $u5  $u7"
        }
        Write-Host ""
    }
}

# ── Switch account ────────────────────────────────────────────────────────────
function Invoke-Switch($name) {
    $cur = Get-CurrentName
    if ($cur -eq $name) { fOk "Already on account '${B}${name}${R}'"; return }

    # Back up live token before switching (Claude Code refreshes tokens in-place)
    if ($cur -and (Test-Account $cur)) {
        $live = Read-LiveCreds
        if ($live) { Write-NoBOM (Get-CredsPath $cur) $live }
    }

    Write-NoBOM $CURRENT_FILE $name
    Write-NoBOM $LIVE_CREDS ([System.IO.File]::ReadAllText((Get-CredsPath $name)))

    $email = Get-MetaEmail $name
    Write-Host ""
    Write-Host "  ${GR}${B}✓ switched -> ${name}${R}  ${D}${email}${R}"
    Write-Host "  ${D}Restart claude to apply. Resume last session: ${CY}claude -c${R}"
    Write-Host ""
}

# ─────────────────────────────────────────────────────────────────────────────
# Commands
# ─────────────────────────────────────────────────────────────────────────────

function cmd_quick([bool]$noUsage) { Sync-Creds; Show-Table 'quick' $noUsage }

function cmd_list([bool]$noUsage) {
    fHdr "Account List"; Sync-Creds; Show-Table 'full' $noUsage
    Write-Host ""; fOk "Run ${CY}relay <index>${R} to switch"
}

function cmd_status {
    Sync-Creds; $cur = Get-CurrentName; fHdr "Current Status"
    if (-not $cur)                { fWarn "No account set (using system default)"; return }
    if (-not (Test-Account $cur)) { fWarn "Recorded account '$cur' no longer exists"; return }

    Write-Host "  ${B}Account:${R} ${GR}${B}${cur}${R}"
    Write-Host "  ${B}Email:${R}   $(Get-MetaEmail $cur)"

    $tok = Get-Token (Get-Content (Get-CredsPath $cur) -Raw)
    if (-not $tok) { Write-Host ""; fWarn "No access token — please log in again"; return }

    $u = Get-Usage $tok
    if (-not $u) { Write-Host ""; fErr "Usage query failed"; return }

    $fh = $u.five_hour
    if ($fh) {
        $pct = if ($null -ne $fh.utilization) { [int]$fh.utilization } else { 0 }
        $c   = if ($pct -lt 50) { $GR } elseif ($pct -lt 80) { $YL } else { $RD }
        Write-Host ""
        Write-Host "  ${B}5hr usage:${R}"
        Write-Host "    $(New-Bar $pct 24) ${c}${B}${pct}%${R}"
        Write-Host "    ${D}$(if ($fh.resets_at) { New-ResetStr $fh.resets_at } else { '—' })${R}"
    }
    $sd = $u.seven_day
    if ($sd -and $null -ne $sd.utilization) {
        $pct = [int]$sd.utilization
        $c   = if ($pct -lt 50) { $GR } elseif ($pct -lt 80) { $YL } else { $RD }
        Write-Host ""
        Write-Host "  ${B}7d usage:${R}"
        Write-Host "    $(New-Bar $pct 24) ${c}${pct}%${R}"
        if ($sd.resets_at) { Write-Host "    ${D}$(New-ResetStr $sd.resets_at)${R}" }
    }
    Write-Host ""
    $u5pct = if ($fh -and $null -ne $fh.utilization) { [int]$fh.utilization } else { 0 }
    if     ($u5pct -ge 90) { Write-Host "  ${RD}${B}⚠  Approaching limit — consider switching: relay <other>${R}" }
    elseif ($u5pct -ge 70) { Write-Host "  ${YL}⚡ Usage is high — watch for rate limits${R}" }
    else                   { fOk "Usage is normal" }

    $projDir = Join-Path $CLAUDE_DIR "projects"
    $n = if (Test-Path $projDir) {
        @(Get-ChildItem $projDir -Recurse -Filter "*.jsonl" -ErrorAction SilentlyContinue).Count
    } else { 0 }
    Write-Host ""
    Write-Host "  ${B}Sessions:${R} $n (shared across all accounts in $projDir)"
}

function cmd_add($name, [bool]$force = $false) {
    if (-not $name) { fErr "usage: relay add <name>"; exit 1 }
    if ($name -notmatch '^[a-zA-Z0-9_-]+$') {
        fErr "name must contain only letters, numbers, underscores, or hyphens"; exit 1
    }
    if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
        fErr "claude not found — install from https://claude.ai/download"; exit 1
    }
    if (-not $force -and (Test-Account $name)) {
        fWarn "Account '$name' already exists"
        fLog "To re-login: ${B}relay add-force $name${R}"; return
    }
    fHdr "Add account: $name"
    fWarn "Complete the browser login then return to this terminal"
    Write-Host ""

    $tokBefore = ""
    $before = Read-LiveCreds
    if ($before) { try { $tokBefore = Get-Token $before } catch {} }

    & claude /login

    $after = Read-LiveCreds
    if (-not $after) {
        fErr "No credentials found after login"
        fLog "If login succeeded, run: ${B}relay save $name${R}"; exit 1
    }
    $tokAfter = Get-Token $after
    if ($tokBefore -and $tokBefore -eq $tokAfter) {
        fErr "Login did not complete (token unchanged)"
        fWarn "Run relay add from a regular terminal outside Claude Code"
        fLog "To save the current account: ${B}relay save $name${R}"; exit 1
    }

    Write-NoBOM (Get-CredsPath $name) $after
    Save-MetaEmail $name
    Write-NoBOM $CURRENT_FILE $name
    fOk "Account '${B}${name}${R}' added  ${D}$(Get-MetaEmail $name)${R}"
}

function cmd_save($name) {
    if (-not $name) { fErr "usage: relay save <name>"; exit 1 }
    fHdr "Save current account as: $name"
    $creds = Read-LiveCreds
    if (-not $creds) {
        fErr "No credentials found — log in first with: claude /login"; exit 1
    }
    Write-NoBOM (Get-CredsPath $name) $creds
    fOk "Saved from $LIVE_CREDS"
    Save-MetaEmail $name
    Write-NoBOM $CURRENT_FILE $name
    fOk "Account '${B}${name}${R}' saved  ${D}$(Get-MetaEmail $name)${R}"
}

function cmd_remove($name) {
    if (-not $name) { fErr "usage: relay remove <name>"; exit 1 }
    if (-not (Test-Account $name)) { fErr "Account '$name' not found"; exit 1 }
    Write-Host "  ${YL}Delete '${B}${name}${R}${YL}'? (y/N) ${R}" -NoNewline
    $c = Read-Host
    if ($c -notmatch '^[yY]$') { fLog "cancelled"; return }
    Remove-Item (Get-CredsPath $name) -Force -ErrorAction SilentlyContinue
    Remove-Item (Get-MetaPath  $name) -Force -ErrorAction SilentlyContinue
    if ((Get-CurrentName) -eq $name) { Remove-Item $CURRENT_FILE -Force -ErrorAction SilentlyContinue }
    fOk "Deleted '$name' (sessions are unaffected)"
}

function cmd_rename($old, $new) {
    if (-not $old -or -not $new) { fErr "usage: relay rename <old-name> <new-name>"; exit 1 }
    if ($new -notmatch '^[a-zA-Z0-9_-]+$') {
        fErr "name must contain only letters, numbers, underscores, or hyphens"; exit 1
    }
    if (-not (Test-Account $old)) { fErr "Account '$old' not found"; exit 1 }
    if (Test-Account $new)        { fErr "Account '$new' already exists"; exit 1 }
    Rename-Item (Get-CredsPath $old) "$new.json"
    if (Test-Path (Get-MetaPath $old)) { Rename-Item (Get-MetaPath $old) $new }
    if ((Get-CurrentName) -eq $old) { Write-NoBOM $CURRENT_FILE $new }
    fOk "Renamed '${B}${old}${R}' → '${B}${new}${R}'"
}

function cmd_sessions {
    fHdr "Sessions (shared across all accounts)"
    $base = Join-Path $CLAUDE_DIR "projects"
    if (-not (Test-Path $base)) { fWarn "No sessions found"; return }
    $total = 0
    foreach ($proj in Get-ChildItem $base -Directory -ErrorAction SilentlyContinue | Sort-Object Name) {
        $files = @(Get-ChildItem $proj.FullName -Filter "*.jsonl" -ErrorAction SilentlyContinue |
                   Sort-Object LastWriteTime -Descending)
        if (-not $files) { continue }
        Write-Host "  ${D}$($proj.Name)${R}"
        foreach ($f in $files) {
            $sz   = if ($f.Length -gt 1MB) { "$([int]($f.Length / 1MB))M" } else { "$([int]($f.Length / 1KB))K" }
            $mark = if ($total -eq 0) { "  ${GR}<- latest${R}" } else { "" }
            Write-Host "  ${CY}$($f.BaseName.PadRight(40))${R} $($f.LastWriteTime.ToString('MM/dd HH:mm').PadRight(12)) $sz$mark"
            $total++
        }
    }
    Write-Host ""
    Write-Host "  $total session(s)"
    fLog "${CY}claude -c${R} resume last  ${D}|${R}  ${CY}claude --resume <id>${R}"
}

function Get-RelayVersion {
    $pkg = Join-Path $PSScriptRoot "package.json"
    if (Test-Path $pkg) {
        try { return (Get-Content $pkg -Raw | ConvertFrom-Json).version } catch {}
    }
    return "unknown"
}

function cmd_version {
    Write-Host "relay $(Get-RelayVersion)"
}

function cmd_update {
    fHdr "Update relay"

    $current = Get-RelayVersion
    fLog "Current version: ${B}${current}${R}"

    # Check latest GitHub release
    $latest = ""
    try {
        $r = Invoke-RestMethod "https://api.github.com/repos/darkstar1227/relay/releases/latest" `
            -Headers @{ "User-Agent" = "relay-update" } -TimeoutSec 6
        $latest = $r.tag_name.TrimStart('v')
    } catch {}

    if (-not $latest) {
        fWarn "Could not reach GitHub — skipping version check"
    } elseif ($current -eq $latest) {
        fOk "Already up to date ($current)"; return
    } else {
        fLog "Latest available: ${B}${latest}${R}"
    }

    $npmCmd = Get-Command npm -ErrorAction SilentlyContinue
    if ($npmCmd) {
        fLog "Installing via npm..."
        & npm install -g claude-relay@latest
        fOk "Updated to $(Get-RelayVersion)"
    } else {
        fWarn "npm not found"
        fLog "Install npm or manually: git pull in the relay source directory"
    }
}

# ── Codex CLI accounts ────────────────────────────────────────────────────────
# Snapshots of Codex's auth.json. No "current" pointer: the active account is the
# snapshot with the same identity as the live auth.json.
$CODEX_HOME_DIR = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
$CODEX_AUTH     = Join-Path $CODEX_HOME_DIR "auth.json"
$CODEX_STORE    = Join-Path (Join-Path $RELAY_DIR "codex") "credentials"

function Get-CodexCreds($n) { Join-Path $CODEX_STORE "$n.json" }
function Test-CodexAccount($n) { Test-Path (Get-CodexCreds $n) }
function Get-CodexNames {
    @(Get-ChildItem $CODEX_STORE -Filter "*.json" -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName } | Sort-Object)
}

# Returns @{Id; Label} for an auth file, or $null if it holds no usable login. Never exposes tokens.
function Get-CodexIdentity($path) {
    if (-not (Test-Path $path)) { return $null }
    try { $d = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { return $null }
    if ($null -eq $d) { return $null }
    $key = $d.OPENAI_API_KEY
    if ($key -is [string] -and $key -and ($d.auth_mode -eq 'apikey' -or -not $d.tokens)) {
        $tail = $key.Substring([Math]::Max(0, $key.Length - 8))
        return @{ Id = "apikey:$tail"; Label = "API key" }
    }
    $claims = $null
    try {
        $part = ([string]$d.tokens.id_token).Split('.')[1].Replace('-', '+').Replace('_', '/')
        $part = $part.PadRight($part.Length + ((4 - $part.Length % 4) % 4), '=')
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($part)) | ConvertFrom-Json
    } catch {}
    $auth = if ($claims) { $claims.'https://api.openai.com/auth' } else { $null }
    $user = if ($auth -and $auth.chatgpt_user_id) { $auth.chatgpt_user_id } elseif ($auth -and $auth.user_id) { $auth.user_id } elseif ($claims) { $claims.sub } else { "" }
    $acct = if ($auth -and $auth.chatgpt_account_id) { $auth.chatgpt_account_id } else { $d.tokens.account_id }
    if (-not $user -and -not $acct) { return $null }
    $label = if ($claims -and $claims.email) { $claims.email } else { "-" }
    if ($auth -and $auth.chatgpt_plan_type) { $label = "$label  $($auth.chatgpt_plan_type)" }
    @{ Id = "chatgpt:${user}:${acct}"; Label = $label }
}

function Get-CodexOwner($id) {
    foreach ($n in Get-CodexNames) {
        $i = Get-CodexIdentity (Get-CodexCreds $n)
        if ($i -and $i.Id -eq $id) { return $n }
    }
    $null
}

function Copy-CodexAuth($src, $dst) {
    $tmp = "$dst.tmp.$PID"
    Copy-Item $src $tmp -Force
    Move-Item $tmp $dst -Force
}

# Switching rewrites auth.json, which Codex ignores unless it stores credentials in a file.
function Assert-CodexFileStore {
    $config = Join-Path $CODEX_HOME_DIR "config.toml"
    if ((Test-Path $config) -and (Select-String -Path $config -Quiet -Pattern '^\s*cli_auth_credentials_store\s*=\s*["''](keyring|auto|ephemeral)["'']')) {
        fErr "Codex is not storing credentials in auth.json, so relay cannot switch them"
        fLog "Set ${B}cli_auth_credentials_store = `"file`"${R} in $config, then log in again"
        exit 1
    }
}

function Assert-CodexName($name) {
    if (-not $name) { fErr "usage: relay codex <add|save|refresh|remove> <name>"; exit 1 }
    if ($name -notmatch '^[a-zA-Z0-9_-]+$') { fErr "name must contain only letters, numbers, underscores, or hyphens"; exit 1 }
    if ($name -match '^\d+$') { fErr "name cannot be only digits — numbers select accounts by index"; exit 1 }
    if (@('add','save','refresh','list','ls','switch','sw','use','remove','rm','del','rename','mv','help') -contains $name) {
        fErr "'$name' is a relay codex command — pick a different name"; exit 1
    }
}

# Save the live login back into its account before anything replaces it. A login
# relay has no copy of would be lost for good, so refuse rather than overwrite it.
function Save-CodexLive {
    if (-not (Test-Path $CODEX_AUTH)) { return }
    $live = Get-CodexIdentity $CODEX_AUTH
    if (-not $live) { fErr "$CODEX_AUTH is not a readable Codex login — fix or remove it first"; exit 1 }
    $owner = Get-CodexOwner $live.Id
    if (-not $owner) {
        fErr "The current Codex login ($($live.Label)) is not saved in relay and would be lost"
        fLog "Save it: ${B}relay codex save <name>${R}, or discard it: ${B}codex logout${R}"
        exit 1
    }
    Copy-CodexAuth $CODEX_AUTH (Get-CodexCreds $owner)
}

function Invoke-CodexSwitch($name) {
    $target = Get-CodexIdentity (Get-CodexCreds $name)
    if (-not $target) { fErr "Stored login for '$name' is unreadable — run: relay codex refresh $name"; exit 1 }
    Save-CodexLive
    $live = Get-CodexIdentity $CODEX_AUTH
    if ($live -and $live.Id -eq $target.Id) { fOk "Already on Codex account '${B}${name}${R}'"; return }
    if (-not (Test-Path $CODEX_HOME_DIR)) { New-Item -ItemType Directory $CODEX_HOME_DIR -Force | Out-Null }
    Copy-CodexAuth (Get-CodexCreds $name) $CODEX_AUTH
    Write-Host ""
    Write-Host "  ${GR}${B}✓ codex switched -> ${name}${R}  ${D}$($target.Label)${R}"
    Write-Host "  ${D}Restart running Codex sessions to apply. Resume: ${CY}codex resume --last${R}"
    Write-Host ""
}

# Store the live login under <name>; each identity lives under exactly one name.
function Save-CodexAs($name) {
    $live = Get-CodexIdentity $CODEX_AUTH
    if (-not $live) { fErr "No usable Codex login found in $CODEX_AUTH — log in first with: codex login"; exit 1 }
    $owner = Get-CodexOwner $live.Id
    if ($owner -and $owner -ne $name) {
        Copy-CodexAuth $CODEX_AUTH (Get-CodexCreds $owner)
        fErr "This login is already saved as '$owner' (its tokens were updated)"
        fLog "To add a different account, sign out in the browser first, then retry"
        exit 1
    }
    if (-not $owner -and (Test-CodexAccount $name) -and (Get-CodexIdentity (Get-CodexCreds $name))) {
        fErr "'$name' holds a different login — this one ($($live.Label)) was not saved"
        fLog "Save it under a new name: ${B}relay codex save <name>${R}"
        exit 1
    }
    Copy-CodexAuth $CODEX_AUTH (Get-CodexCreds $name)
}

function Invoke-CodexLogin([string[]]$loginArgs) {
    if (-not (Get-Command codex -ErrorAction SilentlyContinue)) {
        fErr "codex not found — install it with: npm i -g @openai/codex"; exit 1
    }
    $before = if (Test-Path $CODEX_AUTH) { [System.IO.File]::ReadAllText($CODEX_AUTH) } else { "" }
    fWarn "Complete the login, then return to this terminal"
    Write-Host ""
    try { & codex login @loginArgs } catch {}
    $after = if (Test-Path $CODEX_AUTH) { [System.IO.File]::ReadAllText($CODEX_AUTH) } else { "" }
    if (-not $after) { fErr "No Codex login found after 'codex login'"; exit 1 }
    if ($before -eq $after) { fErr "Login did not complete (auth.json unchanged)"; exit 1 }
}

function Show-CodexList {
    $live = Get-CodexIdentity $CODEX_AUTH
    fHdr "Codex accounts"
    $names = Get-CodexNames
    $i = 1
    foreach ($n in $names) {
        $id = Get-CodexIdentity (Get-CodexCreds $n)
        $marker = if ($live -and $id -and $id.Id -eq $live.Id) { "${GR}>${R}" } else { " " }
        $label = if ($id) { $id.Label } else { "unreadable" }
        Write-Host ("  {0} ${D}{1}${R}  ${B}{2,-16}${R} ${D}{3}${R}" -f $marker, $i, $n, $label)
        $i++
    }
    if ($names.Count -eq 0) { fLog "No Codex accounts yet — ${B}relay codex save <name>${R} or ${B}relay codex add <name>${R}" }
    if ($live -and -not (Get-CodexOwner $live.Id)) { fWarn "Current login ($($live.Label)) is not saved — run: relay codex save <name>" }
    Write-Host ""
}

function cmd_codex($argv) {
    if (-not (Test-Path $CODEX_STORE)) { New-Item -ItemType Directory $CODEX_STORE -Force | Out-Null }
    $argv = @($argv)
    $sub  = if ($argv.Count -gt 0) { $argv[0] } else { "" }
    $name = if ($argv.Count -gt 1) { $argv[1] } else { "" }
    $more = @(if ($argv.Count -gt 2) { $argv[2..($argv.Count - 1)] })
    switch -Regex ($sub) {
        '^(|list|ls)$' { Show-CodexList; return }
        '^add$' {
            Assert-CodexName $name; Assert-CodexFileStore
            if (Test-CodexAccount $name) {
                fWarn "Codex account '$name' already exists"
                fLog "To log in again: ${B}relay codex refresh $name${R}"; return
            }
            fHdr "Add Codex account: $name"
            Save-CodexLive; Invoke-CodexLogin $more; Save-CodexAs $name
            fOk "Codex account '${B}${name}${R}' added  ${D}$((Get-CodexIdentity (Get-CodexCreds $name)).Label)${R}"
            return
        }
        '^refresh$' {
            if (-not $name) { fErr "usage: relay codex refresh <name>"; exit 1 }
            if (-not (Test-CodexAccount $name)) { fErr "Codex account '$name' not found"; exit 1 }
            Assert-CodexFileStore
            fHdr "Refresh Codex account: $name"
            Save-CodexLive; Invoke-CodexLogin $more; Save-CodexAs $name
            fOk "Codex account '${B}${name}${R}' refreshed and active"
            return
        }
        '^save$' {
            Assert-CodexName $name; Assert-CodexFileStore
            Save-CodexAs $name
            fOk "Codex account '${B}${name}${R}' saved  ${D}$((Get-CodexIdentity (Get-CodexCreds $name)).Label)${R}"
            return
        }
        '^(remove|rm|del)$' {
            if (-not $name) { fErr "usage: relay codex remove <name>"; exit 1 }
            if (-not (Test-CodexAccount $name)) { fErr "Codex account '$name' not found"; exit 1 }
            Write-Host "  ${YL}Delete Codex account '${B}${name}${R}${YL}'? (y/N) ${R}" -NoNewline
            if ((Read-Host) -notmatch '^[yY]$') { fLog "cancelled"; return }
            $live = Get-CodexIdentity $CODEX_AUTH
            $mine = Get-CodexIdentity (Get-CodexCreds $name)
            if ($live -and $mine -and $live.Id -eq $mine.Id) {
                $next = Get-CodexNames | Where-Object { $_ -ne $name } | Select-Object -First 1
                if ($next) { Assert-CodexFileStore; Invoke-CodexSwitch $next }
                else { fWarn "'$name' stays logged in to Codex until you run: codex logout" }
            }
            Remove-Item (Get-CodexCreds $name) -Force
            fOk "Deleted Codex account '$name'"
            return
        }
        '^(rename|mv)$' {
            $old = $name
            $new = if ($argv.Count -gt 2) { $argv[2] } else { "" }
            if (-not $old -or -not $new) { fErr "usage: relay codex rename <old-name> <new-name>"; exit 1 }
            Assert-CodexName $new
            if (-not (Test-CodexAccount $old)) { fErr "Codex account '$old' not found"; exit 1 }
            if (Test-CodexAccount $new) { fErr "Codex account '$new' already exists"; exit 1 }
            Rename-Item (Get-CodexCreds $old) "$new.json"
            fOk "Renamed Codex account '${B}${old}${R}' → '${B}${new}${R}'"
            return
        }
    }
    $target = if ($sub -match '^(switch|sw|use)$') { $name } else { $sub }
    if (-not $target) { fErr "usage: relay codex switch <name|#>"; exit 1 }
    if ($target -match '^\d+$') {
        $names = Get-CodexNames
        $idx = [int]$target
        if ($idx -lt 1 -or $idx -gt $names.Count) { fErr "No Codex account at index $target"; Show-CodexList; exit 1 }
        $target = $names[$idx - 1]
    } elseif (-not (Test-CodexAccount $target)) {
        fErr "Codex account '$target' not found"; Show-CodexList; exit 1
    }
    Assert-CodexFileStore
    Invoke-CodexSwitch $target
}

function cmd_help {
    $ver = Get-RelayVersion
    Write-Host ""
    Write-Host "  ${B}${CY}relay${R} ${D}${ver} — multi-account switcher for Claude Code (Windows)${R}"
    Write-Host ""
    Write-Host "  ${B}Commands${R}"
    @(
        @("  relay <index|name>",      "switch to account by number or name"),
        @("  relay add <name>",        "add account via browser login"),
        @("  relay add-force <name>",  "force re-login for existing account"),
        @("  relay save <name>",       "save current login state as named account"),
        @("  relay list",              "full list with weekly usage"),
        @("  relay list --no-usage",   "list without querying API"),
        @("  relay status",            "detailed usage for current account"),
        @("  relay rename <old> <new>","rename an account"),
        @("  relay remove <name>",     "delete an account"),
        @("  relay sessions",          "show all sessions"),
        @("  relay codex",             "list Codex accounts (alias: cx)"),
        @("  relay codex <index|name>","switch Codex account"),
        @("  relay codex save <name>", "save current Codex login as named account"),
        @("  relay codex add <name>",  "run codex login and save it"),
        @("  relay codex refresh <name>","log in again to replace an expired login"),
        @("  relay codex rename <old> <new>","rename a Codex account"),
        @("  relay codex remove <name>","delete a Codex account"),
        @("  relay version",           "show current version"),
        @("  relay update",            "update to latest version"),
        @("  relay help",              "show this help")
    ) | ForEach-Object { Write-Host ("  {0,-36} {1}" -f $_[0], $_[1]) }
    Write-Host ""
    Write-Host "  ${D}credentials: $LIVE_CREDS${R}"
    Write-Host "  ${D}after switching: claude -c to resume last session${R}"
    Write-Host ""
}

# ─────────────────────────────────────────────────────────────────────────────
# Dispatch
# ─────────────────────────────────────────────────────────────────────────────
$noUsage = $Rest -contains '--no-usage'

switch ($Cmd.ToLower()) {
    ""           { cmd_quick $noUsage }
    "list"       { cmd_list  $noUsage }
    "ls"         { cmd_list  $noUsage }
    "add"        { cmd_add   (Get-First $Rest) $false }
    "add-force"  { cmd_add   (Get-First $Rest) $true  }
    "save"       { cmd_save  (Get-First $Rest) }
    "status"     { cmd_status }
    "st"         { cmd_status }
    "remove"     { cmd_remove (Get-First $Rest) }
    "rm"         { cmd_remove (Get-First $Rest) }
    "del"        { cmd_remove (Get-First $Rest) }
    "rename"     { cmd_rename (Get-First $Rest) (Get-Second $Rest) }
    "mv"         { cmd_rename (Get-First $Rest) (Get-Second $Rest) }
    "codex"      { cmd_codex $Rest }
    "cx"         { cmd_codex $Rest }
    "sessions"   { cmd_sessions }
    "sess"       { cmd_sessions }
    "version"    { cmd_version }
    "--version"  { cmd_version }
    "-v"         { cmd_version }
    "update"     { cmd_update }
    "help"       { cmd_help }
    "--help"     { cmd_help }
    "-h"         { cmd_help }
    default {
        if ($Cmd -match '^\d+$') {
            $n = Get-AccountByIndex ([int]$Cmd)
            if (-not $n) { fErr "No account at index $Cmd"; cmd_quick $true; exit 1 }
            Invoke-Switch $n
        } elseif (Test-Account $Cmd) {
            Invoke-Switch $Cmd
        } else {
            fErr "Unknown command or account: $Cmd"
            cmd_quick $true
            Write-Host "  ${D}Run ${CY}relay help${R}${D} for usage${R}"
            exit 1
        }
    }
}
