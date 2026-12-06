<p align="center"><img src="assets/banner.png" alt="relay" width="600"></p>

Claude Code 多帳號快速切換工具。

開發者：`relay` 是分組原始碼組合產物，請參閱[開發流程](docs/development.md)、[Rust core 進度](docs/development-rust-core.md)及[分階段 SRE](docs/reports/sre-stages.md)。Rust 目前是開發 opt-in，尚非正式套件預設 runtime。

## Codex CLI 帳號切換

`relay codex` 可切換 OpenAI Codex CLI 的登入，與 Claude 帳號完全分開。

```bash
relay codex save personal   # 把目前的 Codex 登入存成 personal
relay codex add work        # 執行 codex login 並存成 work
relay codex                 # 列出帳號並標示使用中的帳號
relay codex personal        # 依名稱切換（也可用編號）
```

另有 `relay codex refresh <name>`、`rename <old> <new>`、`remove <name>`。若目前的登入尚未存進 relay，切換會被拒絕以免遺失；切換後需重新啟動執行中的 Codex session。詳見 [README](README.md#codex-cli-accounts)。

## agy（Antigravity CLI）帳號切換

`relay agy` 可切換 Google Antigravity CLI（`agy`）的 Google 登入，與 Claude 帳號分開。目前僅支援 macOS（agy 把登入存在鑰匙圈）。

```bash
relay agy save personal   # 把目前的 agy 登入存成 personal
relay agy add work        # agy 會開瀏覽器登入；選 work 帳號後結束 agy
relay agy                 # 列出帳號並標示使用中的帳號
relay agy personal        # 依名稱切換（也可用編號）
```

切換前請先結束所有 agy session，執行中的 agy 可能把記憶體中的 token 寫回，蓋掉切換結果，所以 relay 會拒絕。若目前的登入尚未存進 relay，或無法讀取鑰匙圈（例如已鎖定），切換也會被拒絕。另有 `relay agy refresh <name>`、`rename <old> <new>`、`remove <name>`。詳見 [README](README.md#agy-antigravity-cli-accounts)。

## 安裝

```bash
git clone https://github.com/darkstar1227/relay.git
cd relay

# 給予執行權限
chmod +x relay

# 安裝（建立 symlink 到 /usr/local/bin）
./relay install
```

### 確認權限正確

```bash
# 確認腳本可執行
ls -l $(which relay)

# 資料目錄與憑證目錄需為僅限擁有者存取
ls -la ~/.claude-relay/
# 預期：drwx------

# 每個憑證檔案需為僅限擁有者讀寫
ls -la ~/.claude-relay/credentials/
# 預期：-rw-------  *.json
```

如果權限有誤，執行以下指令修正：

```bash
chmod 700 ~/.claude-relay ~/.claude-relay/credentials
chmod 600 ~/.claude-relay/credentials/*.json
```

## 使用

| 指令 | 說明 |
|------|------|
| `!relay` | 選單 + 5hr 用量 |
| `!relay 2` | 切到第 2 個帳號 |
| `!relay work` | 切到指定名稱 |
| `!relay status` | 目前帳號詳細用量 |

## 帳號管理

```bash
relay add <名稱>           # 新增帳號（需在 Terminal 執行，開瀏覽器登入）
relay save <名稱>          # 儲存目前登入狀態
relay rename <舊> <新>     # 重新命名帳號
relay list                 # 完整列表（含週用量）
relay remove <名稱>        # 刪除帳號
relay sessions             # Session 列表
relay uninstall            # 完全移除 relay 及帳號資料
```

## 原理

切換 macOS Keychain 內的 `Claude Code-credentials` OAuth 憑證。Sessions 存在 `~/.claude/projects/`，所有帳號共用，切換後 `claude -c` 直接繼續。

## 相容性

- macOS（使用 Keychain）
- 需要 `python3`、`claude` CLI

## 授權

MIT © [darkstar1227](https://github.com/darkstar1227)
