# migrate-bili-codex

[中文](#中文) | [English](#english)

一个用于把 **Codex → billion-context → CC Switch → Agent/API** 配置迁移到另一台设备的 PowerShell 脚本。CC Switch 可以转发任意 API 请求，OpenCode Go 只是当前示例上游。

A PowerShell migration script for the **Codex → billion-context → CC Switch → Agent/API** setup. CC Switch can forward arbitrary API requests; OpenCode Go is only one example upstream.

---

## 中文

### 这个仓库解决什么问题

当前配置把 `bili`（billion-context）放在 Codex 和 CC Switch 之间，让上下文压缩先发生，再交给 CC Switch 转发或做协议转换。脚本不会把上游限定为 OpenCode Go：

```text
Codex
  └─ http://127.0.0.1:8787/bili/http://127.0.0.1:15721/v1
       └─ bili / billion-context :8787
            └─ CC Switch :15721
                 └─ Agent / Model API（例如 OpenCode Go）
```

`migrate-bili-codex.ps1` 会在新设备上：

- 检查并可选安装 `billion-context`；
- 合并写入 bili 路由与压缩配置；
- 备份并修改 Codex 的 `[model_providers.custom]`；
- 注册当前用户的登录自启项；
- 启动 bili 并检查健康状态；
- 不读取、不复制、不输出任何 API Key。

### SHA-256 说明

**SHA-256 是摘要（hash），不是加密（encryption）。** 本仓库用 `SHA256SUMS` 校验分发文件是否被篡改，不会把密钥“加密”进仓库。API Key 仍应保存在 Codex、CC Switch 或操作系统的凭据存储中。

校验：

```powershell
pwsh -File ./migrate-bili-codex.ps1 -VerifyOnly
```

手动核对：

```powershell
Get-FileHash ./migrate-bili-codex.ps1 -Algorithm SHA256
Get-Content ./SHA256SUMS
```

### 环境要求

- PowerShell 7+
- Node.js 20+ 与 npm（需要安装或升级 bili 时）
- 已安装的 Codex
- 已安装并运行的 CC Switch
- 目标设备上 CC Switch 已能访问你的 Agent/模型 API（例如 OpenCode Go）

### 迁移步骤

1. 在新设备克隆仓库：

   ```powershell
   git clone git@github.com:LaysonShen/migrate-bili-codex.git
   cd migrate-bili-codex
   ```

2. 先校验文件完整性：

   ```powershell
   pwsh -File ./migrate-bili-codex.ps1 -VerifyOnly
   ```

3. 确认 CC Switch 已运行。默认端口为 `15721`；如果不同，使用 `-CCSwitchPort` 覆盖。

4. 执行迁移：

   ```powershell
   pwsh -File ./migrate-bili-codex.ps1
   ```

5. 重启 Codex，或新建一个线程，让新的 `base_url` 生效。

6. 查看 bili 状态：

   ```text
   http://127.0.0.1:8787/__bili/
   ```

### 常用参数

| 参数 | 默认值 | 说明 |
|---|---:|---|
| `-BiliPort` | `8787` | bili 本地端口 |
| `-CCSwitchPort` | `15721` | CC Switch 本地端口 |
| `-CCSwitchBaseUrl` | 空 | 直接指定 CC Switch 地址，优先于端口 |
| `-ModelContext` | `800000` | bili 用于压缩判断的保守窗口 |
| `-UpstreamProtocol` | `Auto` | `Auto`、`Responses`、`OpenAI`、`Anthropic`、`Google` |
| `-ModelOutput` | `32000` | 输出预留 |
| `-Models` | 空 | 可选的模型 ID；为空时只写路由级窗口配置 |
| `-CodexHome` | `~/.codex` | Codex 配置目录 |
| `-BiliConfigPath` | XDG 配置路径 | bili JSON 配置 |
| `-Startup` | `Auto` | `Auto`、`Windows`、`MacOS`、`Linux`、`None` |
| `-SkipInstall` | 关 | bili 缺失时直接报错，不安装 |
| `-NoStart` | 关 | 只写配置，不立即启动 |
| `-NoCodexEdit` | 关 | 不修改 Codex 配置 |
| `-VerifyOnly` | 关 | 只校验 SHA-256 |

示例：

```powershell
# CC Switch 使用 18080，模型窗口按 128K 保守处理
pwsh -File ./migrate-bili-codex.ps1 -CCSwitchPort 18080 -ModelContext 131072

# 只生成配置，不启动、不注册自启
pwsh -File ./migrate-bili-codex.ps1 -Startup None -NoStart

# 在 Codex 配置位于自定义目录时
pwsh -File ./migrate-bili-codex.ps1 -CodexHome D:\Agent\codex
```

### 开机自启

脚本按平台注册当前用户级别的自启项：

- **Windows**：计划任务 `BillionContextProxy`，用户登录时运行；
- **macOS**：`~/Library/LaunchAgents/io.github.laysonshen.migrate-bili-codex.plist`；
- **Linux**：`~/.config/systemd/user/billion-context-proxy.service`，使用 `systemctl --user`。

启动器会先检查 `http://127.0.0.1:8787/__bili/health`，已经运行时不重复启动。bili 进程退出后，监督循环会自动重启；短时间反复退出时采用 5–60 秒退避。日志写入 bili 配置目录下的 `supervisor.log`。该逻辑只处理进程退出；如果进程仍存活但事件循环卡死，仍需要重启 bili 或增加外部健康看门狗。

### 回滚

- Codex 配置备份：`config.toml.bak-YYYYMMDD-HHmmss`
- bili 配置备份：`billion-context.json.bak-YYYYMMDD-HHmmss`
- Windows 删除任务：

  ```powershell
  Unregister-ScheduledTask -TaskName BillionContextProxy -Confirm:$false
  ```

- Linux：

  ```bash
  systemctl --user disable --now billion-context-proxy.service
  ```

- macOS：

  ```bash
  launchctl bootout gui/$(id -u)/io.github.laysonshen.migrate-bili-codex
  ```

### 故障排查

- **Codex 提示连接失败**：确认 `http://127.0.0.1:8787/__bili/health` 可访问。
- **bili 正常但模型请求失败**：确认 CC Switch 的端口与 `-CCSwitchPort` 一致。
- **上下文仍很快耗尽**：降低 `-ModelContext`，或修改 bili 配置中的 `context`。
- **自启失败**：查看计划任务、LaunchAgent 或 systemd user service 的状态。
- **npm 权限错误**：修复 npm 全局目录权限，或手动安装后使用 `-SkipInstall`。

### 第三方项目与出处

本仓库不内嵌第三方源代码，但迁移流程会使用或连接以下项目。完整说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

- [billion-context](https://github.com/ranxianglei/billion-context) 与 [acp-kernel](https://github.com/ranxianglei/acp-kernel)
- [OpenAI Codex](https://github.com/openai/codex)
- [CC Switch](https://github.com/farion1231/cc-switch)
- [OpenCode](https://github.com/anomalyco/opencode)

### 许可证

本仓库使用 MIT License，见 [LICENSE](LICENSE)。

---

## English

### What this repository does

This setup places `bili` (billion-context) between Codex and CC Switch so context compression happens before CC Switch forwards or translates the request. The upstream is not limited to OpenCode Go:

```text
Codex
  └─ http://127.0.0.1:8787/bili/http://127.0.0.1:15721/v1
       └─ bili / billion-context :8787
            └─ CC Switch :15721
                 └─ Agent / Model API (e.g. OpenCode Go)
```

`migrate-bili-codex.ps1` performs these steps on a new device:

- detects and optionally installs `billion-context`;
- merges the CC Switch route and compression settings into the bili config;
- backs up and updates Codex's `[model_providers.custom]`;
- registers a per-user login startup entry;
- starts bili and verifies its health endpoint;
- never reads, copies, prints, or stores API keys.

### About SHA-256

**SHA-256 is a digest, not encryption.** This repository uses `SHA256SUMS` to detect tampering or accidental corruption. It does not encrypt credentials into the repository. Keep API keys in Codex, CC Switch, or the operating system's credential store.

Verify the distribution:

```powershell
pwsh -File ./migrate-bili-codex.ps1 -VerifyOnly
```

Or manually:

```powershell
Get-FileHash ./migrate-bili-codex.ps1 -Algorithm SHA256
Get-Content ./SHA256SUMS
```

### Requirements

- PowerShell 7+
- Node.js 20+ and npm when bili must be installed or upgraded
- Codex installed
- CC Switch installed and running
- CC Switch can already reach your Agent/model API on the target device (OpenCode Go in the example)

### Migration

1. Clone the repository on the new device:

   ```powershell
   git clone git@github.com:LaysonShen/migrate-bili-codex.git
   cd migrate-bili-codex
   ```

2. Verify file integrity:

   ```powershell
   pwsh -File ./migrate-bili-codex.ps1 -VerifyOnly
   ```

3. Make sure CC Switch is running. The default port is `15721`; override it with `-CCSwitchPort` if needed.

4. Run the migration:

   ```powershell
   pwsh -File ./migrate-bili-codex.ps1
   ```

5. Restart Codex or open a new thread so the new `base_url` is loaded.

6. Inspect bili:

   ```text
   http://127.0.0.1:8787/__bili/
   ```

### Common parameters

| Parameter | Default | Purpose |
|---|---:|---|
| `-BiliPort` | `8787` | Local bili port |
| `-CCSwitchPort` | `15721` | Local CC Switch port |
| `-CCSwitchBaseUrl` | empty | Full CC Switch origin; overrides the port |
| `-ModelContext` | `800000` | Conservative context window used for compression decisions |
| `-UpstreamProtocol` | `Auto` | `Auto`, `Responses`, `OpenAI`, `Anthropic`, or `Google` |
| `-ModelOutput` | `32000` | Output headroom |
| `-Models` | empty | Optional model ids; when empty only the route-level window is written |
| `-CodexHome` | `~/.codex` | Codex configuration directory |
| `-BiliConfigPath` | XDG config path | bili JSON configuration |
| `-Startup` | `Auto` | `Auto`, `Windows`, `MacOS`, `Linux`, or `None` |
| `-SkipInstall` | off | Fail instead of installing bili |
| `-NoStart` | off | Configure without starting bili |
| `-NoCodexEdit` | off | Do not edit Codex configuration |
| `-VerifyOnly` | off | Verify SHA-256 only |

Examples:

```powershell
# CC Switch on 18080, conservative 128K model window
pwsh -File ./migrate-bili-codex.ps1 -CCSwitchPort 18080 -ModelContext 131072

# Configure only; do not start or register startup
pwsh -File ./migrate-bili-codex.ps1 -Startup None -NoStart

# Custom Codex home
pwsh -File ./migrate-bili-codex.ps1 -CodexHome D:\Agent\codex
```

### Login startup

The script registers a per-user startup entry:

- **Windows**: scheduled task `BillionContextProxy` at user logon;
- **macOS**: `~/Library/LaunchAgents/io.github.laysonshen.migrate-bili-codex.plist`;
- **Linux**: `~/.config/systemd/user/billion-context-proxy.service` via `systemctl --user`.

The launcher checks `http://127.0.0.1:8787/__bili/health` first and does not start a duplicate instance. If bili exits, a supervisor loop restarts it with 5–60 second backoff after repeated short runs. Its log is `supervisor.log` in the bili config directory. This only handles process exit; a live but event-loop-stalled process still needs a restart or an external health watchdog.

### Rollback

- Codex backup: `config.toml.bak-YYYYMMDD-HHmmss`
- bili backup: `billion-context.json.bak-YYYYMMDD-HHmmss`
- Windows:

  ```powershell
  Unregister-ScheduledTask -TaskName BillionContextProxy -Confirm:$false
  ```

- Linux:

  ```bash
  systemctl --user disable --now billion-context-proxy.service
  ```

- macOS:

  ```bash
  launchctl bootout gui/$(id -u)/io.github.laysonshen.migrate-bili-codex
  ```

### Troubleshooting

- **Codex cannot connect**: verify `http://127.0.0.1:8787/__bili/health`.
- **bili is healthy but model calls fail**: make sure `-CCSwitchPort` matches CC Switch.
- **Context still fills quickly**: lower `-ModelContext` or edit the model `context` in the bili config.
- **Startup does not run**: inspect the scheduled task, LaunchAgent, or systemd user service.
- **npm permission error**: fix the global npm prefix permissions, install bili manually, then use `-SkipInstall`.

### Third-party projects and attribution

No third-party source code is vendored here. The migration workflow uses or connects to the projects below. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for details.

- [billion-context](https://github.com/ranxianglei/billion-context) and [acp-kernel](https://github.com/ranxianglei/acp-kernel)
- [OpenAI Codex](https://github.com/openai/codex)
- [CC Switch](https://github.com/farion1231/cc-switch)
- [OpenCode](https://github.com/anomalyco/opencode)

### License

This repository is released under the MIT License. See [LICENSE](LICENSE).



