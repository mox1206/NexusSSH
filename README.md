<div align="center">
  <img src="assets/icons/app_icon.png" alt="Nexus SSH Logo" width="96" height="96" />

  <h1>Nexus SSH</h1>

  <p>
    <strong>开源、跨五端、纯 Rust 内核的现代极简 SSH 终端客户端</strong>
    <br />
    极简深色美学 · 单连接多路复用（终端 / SFTP / 监控）· WebDAV 端到端加密同步 · 原生本机 MCP 审批网关
  </p>

  <p>
    <a href="https://github.com/mox1206/NexusSSH/releases/latest">
      <img src="https://img.shields.io/github/v/release/mox1206/NexusSSH?style=flat-square&color=2AD882&label=Release" alt="Latest Release" />
    </a>
    <a href="https://github.com/mox1206/NexusSSH/stargazers">
      <img src="https://img.shields.io/github/stars/mox1206/NexusSSH?style=flat-square&color=4CC2FF&label=Stars" alt="GitHub Stars" />
    </a>
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/mox1206/NexusSSH?style=flat-square&color=A78BFA&label=License" alt="MIT License" />
    </a>
    <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-1D222E?style=flat-square" alt="Platforms" />
    <img src="https://img.shields.io/badge/Stack-Flutter%20%2B%20Rust-1D222E?style=flat-square" alt="Flutter + Rust" />
  </p>

  <p>
    <a href="#-为什么选择-nexus-ssh">核心亮点</a> ·
    <a href="#-三合一按需会话抽屉">SFTP / 监控 / 片段</a> ·
    <a href="#-命令行启动与自动化cli">CLI 命令行</a> ·
    <a href="#-本机-mcp-服务与多层次安全">MCP &amp; 安全架构</a> ·
    <a href="#-下载与安装">下载安装</a> ·
    <a href="#-开发与源码构建">源码构建</a>
  </p>

  <br />

  <img src="docs/images/desktop-workspace.png" alt="Nexus SSH 桌面端工作区与实时状态监控实机界面" width="100%" />
  <br />
  <sub>桌面端工作区：极简侧栏 · 本地终端与远程 SSH 多标签 · 单连接多路复用实时状态监控</sub>
</div>

<br />

## ✨ 为什么选择 Nexus SSH？

很多 SSH 工具要么界面停留在十年前、要么跨端同步需要高昂订阅费、要么把无数按钮堆满屏幕。**Nexus SSH** 采用 **Flutter + 纯 Rust（`russh` + `russh-sftp`）** 构建，借鉴 Termius 清爽深色层级与移动端顺手交互，把所有进阶能力按需收纳在抽屉与弹层中——**主界面纯粹干净，打开即用，完全开源免费**。

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🖥️ 真正跨五端，一套习惯打通全设备</h3>
      完整支持 <strong>Windows / macOS / Linux / Android / iOS</strong>。桌面端支持精简侧栏、多会话标签页与托盘后台保活；移动端提供全屏沉浸式终端、底部浮动活动会话胶囊与立体触感扩展按键栏。
    </td>
    <td width="50%" valign="top">
      <h3>⚡ 纯 Rust 异步引擎 · 单连接多路复用</h3>
      基于 <code>russh</code> + <code>russh-sftp</code> 实现交互式 PTY 终端、SFTP 文件传输与服务器实时监控共享同一条加密 SSH 连接，<strong>不额外发起握手、不污染终端提示符与命令历史</strong>。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🧰 远程 SSH + 本地终端一体化</h3>
      桌面端内置本地终端：Windows 原生 ConPTY 自动发现 <strong>PowerShell 7 / Windows PowerShell / CMD / Git Bash / WSL</strong>；macOS / Linux 原生 POSIX PTY 支持 Zsh / Bash / Fish，与远程会话同屏多标签切换。
    </td>
    <td width="50%" valign="top">
      <h3>🤖 原生本机 MCP 服务（AI 时代运维）</h3>
      内置解耦的本机 Streamable HTTP MCP 服务，让 <strong>Claude / Cursor / Windsurf</strong> 等 AI 客户端在<strong>令牌隔离 + 按主机/本地终端三档权限（仅只读 / 高危弹窗 / 完全放行）+ 审计日志</strong>下安全协同排查线上问题。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>☁️ WebDAV 端到端加密云同步</h3>
      主机配置与命令片段库支持基于时间戳与删除墓碑的<strong>双向智能合并</strong>，兼容坚果云、Nextcloud、ownCloud、Alist/OpenList、群晖等，强制 <code>AES-256-GCM</code> 端到端加密，网盘零明文。
    </td>
    <td width="50%" valign="top">
      <h3>🔐 零妥协安全与凭据隔离</h3>
      凭据只写不回显 + Rust <code>zeroize</code> 内存零化 + 本地 <code>AES-256-GCM</code> 静态加密（DPAPI / Keychain / Secret Service）+ 跨平台生物识别应用锁 + <code>known_hosts</code> TOFU 可视化管理。
    </td>
  </tr>
</table>

---

## 🧩 三合一按需会话抽屉

默认隐藏、按需展开，让终端画布始终保持呼吸感；需要传文件、看负载、跑常用脚本时，一键唤出三合一抽屉（上方主图已展示「状态监控」，下图为「SFTP」与「命令片段」真实界面）：

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/desktop-sftp.png" alt="Nexus SSH 可视化 SFTP 文件管理" width="100%" />
      <br />
      <sub><strong>可视化 SFTP 文件管理</strong> · 流式分块传输与权限管理</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/desktop-snippets.png" alt="Nexus SSH 动态变量命令片段库" width="100%" />
      <br />
      <sub><strong>动态变量命令片段库</strong> · <code>{{变量:默认值}}</code> 模板一键执行</sub>
    </td>
  </tr>
</table>

- **📁 可视化 SFTP 文件管理器**：支持远程目录浏览、路径直跳、终端工作目录同步、**64 KiB 流式分块上传/下载实时进度条**、新建文件夹、重命名、递归删除，以及可视化 `rwx` + 八进制权限修改（`Chmod`）。
- **📊 轻量服务器状态监控（零 Agent）**：复用当前 SSH 连接独立采集，实时呈现主机名、内核与运行时长、CPU 使用率（双采样差值）与 LoadAvg、物理内存与 Swap、各磁盘挂载点空间以及网卡实时上下行速率（RX / TX）。
- **⚡ 动态变量命令片段库（Snippets）**：支持分类检索与 `{{变量名}}` / `{{变量名:默认值}}` 动态模板（执行前自动弹窗填写并实时预览）；活动终端内一键发送执行，未连终端时一键复制。
- **🧠 智能命令提示 & `sudo` 安全填入**：融合本机历史、远端 Shell 历史只读拉取（`~/.zsh_history` / `~/.bash_history`）、命令片段库与高频 Linux 词典，进入 `vim`/`top` 等全屏程序时自动隐身；检测到 `sudo` 密码提示时在底部浮出手动确认一键填入胶囊，绝不自动盲发密码。

---

## 🎨 极简工作区与多端交互打磨

<div align="center">
  <table>
    <tr>
      <td align="center">
        <img src="docs/images/mobile-hosts.png" alt="Nexus SSH 移动端主机库与活动会话胶囊" width="270" />
        <br />
        <sub><strong>移动端主机库</strong> · 分组筛选与底部浮动返回终端胶囊</sub>
      </td>
      <td align="center">
        <img src="docs/images/mobile-terminal.png" alt="Nexus SSH 移动端全屏终端与快捷扩展按键栏" width="270" />
        <br />
        <sub><strong>移动端沉浸式终端</strong> · 立体触感快捷扩展按键栏</sub>
      </td>
    </tr>
  </table>
</div>

- **智能二合一指令栏**：同时承担主机检索与 `user@host` 快速直连；桌面端支持自动发现 `~/.ssh` 下私钥并生成快捷胶囊，实时校验密钥指纹与加密状态（支持 `Ed25519`、`ECDSA`、`RSA-SHA2-512/256` 及密码 / PAM `keyboard-interactive` 回退）。
- **`Aa` 终端外观面板**：内置 4 套精选配色主题（**Termius Midnight** / **Tokyo Night** / **Catppuccin Mocha** / **Clean Light**）与字号无级缩放。
- **桌面端顺手细节**：支持关闭窗口时退到系统托盘后台保活或直接退出；内置零学习成本「常规习惯」与「终端安全模式」两套快捷键预设，并支持自定义录制。
- **移动端顺手细节**：全屏沉浸式终端、底部浮动活动终端胶囊条、立体触感快捷扩展按键栏（`ESC`、`TAB`、粘滞 `CTRL`/`ALT`、方向键、常用符号）以及双击终端画布快速发送 `Tab`。

<details>
<summary>⌨️ <strong>展开查看桌面端默认快捷键速查（支持在设置中心自定义或一键切换终端安全模式）</strong></summary>

| 快捷键（常规预设） | 功能说明 | 终端安全模式 |
| :--- | :--- | :--- |
| `Ctrl + T` | 新建终端会话 | `Ctrl + Shift + T` |
| `Ctrl + W` | 关闭当前标签页 | `Ctrl + Shift + W` |
| `Ctrl + Tab` / `Ctrl + Shift + Tab` | 下一个 / 上一个标签页 | `Ctrl + Shift + PgDn` / `PgUp` |
| `Ctrl + 1 ~ 9` | 快速切换对应序号标签页 | `Ctrl + Shift + 1 ~ 9` |
| `Ctrl + K` | 聚焦「搜索 / 快速直连」指令栏 | `Ctrl + Shift + K` |
| `Ctrl + B` | 展开 / 收起左侧边栏 | `Ctrl + Shift + B` |
| `Ctrl + =` / `-` / `0` | 终端字号放大 / 缩小 / 重置 | `Ctrl + Shift + =` / `-` / `0` |
| `Ctrl + ,` | 打开设置中心 | `Ctrl + Shift + ,` |
| 智能 `Ctrl + C` / 右键 | 有选区时复制、无选区时发送中断；右键快捷粘贴 | 同左 |

</details>

---

## 💻 命令行启动与自动化（CLI）

桌面端支持通过命令行参数直接打开指定 SSH 主机或本地终端、定位初始目录并自动执行远端脚本或命令，适合与快捷方式、自动化脚本、构建工具或快捷键启动器联动。

- **冷启动 / 热启动一致**：应用未运行时自动冷启动；应用已在运行（含最小化到托盘）时会自动唤醒窗口并在新标签页打开目标会话，不会产生多开进程。
- **快捷命令 `nexus-ssh`**：Windows 发行包目录内置了 `nexus-ssh.cmd`（也可直接调用 `nexus_ssh.exe`），将 Nexus SSH 安装目录添加到系统或用户 `PATH` 后，即可在任意 PowerShell / CMD 中直接执行 `nexus-ssh ...`。

### 参数说明

| 参数 | 别名 | 说明 |
| :--- | :--- | :--- |
| `--host <目标>` | `-H`, `--connect` | 指定目标 SSH 会话，按 **主机 ID → 精确名称 → `user@host[:port]` → 快速直连地址** 依次匹配（命中已保存主机时自动复用凭据与 ProxyJump 配置） |
| `--local` | `-L` | 打开本地终端会话（不传 `--host` 时生效） |
| `--shell <名称>` | `-s` | 指定本地终端 Shell（如 `pwsh`、`powershell`、`cmd`、`wsl`、`git-bash`、`zsh`、`bash`），自动隐含 `--local` |
| `--cwd <路径>` | `-d` | 指定初始工作目录（SSH 远程路径如 `/srv/app`、`~/deploy` 会在建连时静默切换，不回显 `cd` 命令；本地终端直接以该目录启动） |
| `--cmd <命令>` | `-c`, `--command` | 会话进入交互式 Shell 后自动发送并执行的命令或远端脚本路径 |
| `-- <命令与参数...>` | 位置参数 | 将 `--` 之后（或 `-H <目标>` 之后首个位置参数起）的所有参数作为要执行的命令/脚本，并按目标终端类型（POSIX / PowerShell / CMD）自动适配引号转义 |
| `--snippet <名称或ID>` | — | 直接执行片段库中已保存的无变量命令片段 |
| `--close-on-exit` | `--exit-on-done` | 命令/脚本执行完成后自动退出 Shell 并关闭当前标签页（默认**不关闭**，保留交互式 Shell 方便继续操作与查看输出） |
| `--open-local <目录>` | — | 快捷打开指定目录的本地终端（等同于 `--local --cwd <目录>`，用于文件管理器右键菜单集成） |

### 常用示例

```bash
# 1. 打开已保存的 SSH 主机并执行远端脚本（推荐用 -- 分隔脚本及参数）
nexus-ssh -H "Prod API" -- /test/myshell.sh
nexus-ssh -H "Prod API" -- /test/myshell.sh --env prod --verbose

# 2. 简洁写法：在 -H <主机> 后直接跟脚本与参数，或使用 -c 传入完整命令串
nexus-ssh -H "Prod API" /test/myshell.sh --env staging
nexus-ssh --host "Prod API" --cwd /srv/app -c "bash ./deploy.sh && tail -n 50 app.log"

# 3. 执行完脚本后自动退出并关闭该标签页
nexus-ssh -H "Prod API" --close-on-exit -- /test/myshell.sh

# 4. 打开指定主机并运行已保存的命令片段（Snippet）
nexus-ssh -H "Prod API" --snippet "重启服务"

# 5. 通过地址直连（若主机库已保存同 user@host:port 则自动复用其凭据）
nexus-ssh -H ubuntu@10.0.1.10:22 -- "tail -f /var/log/nginx/access.log"

# 6. 打开指定本地终端、目录并运行命令
nexus-ssh --local --shell pwsh --cwd D:\work -- "python app.py"
nexus-ssh --local --shell cmd --cwd D:\work --close-on-exit -- echo ok
```

> [!NOTE]
> - 命令会在交互式 Shell 就绪后以正常输入方式自动发送执行，完整加载 `~/.bashrc` / `~/.zshrc`、alias 与自定义环境，并记入命令历史方便按 `↑` 重跑。
> - 若启用了 **应用锁（App Lock）** 且当前处于锁屏状态，CLI 启动请求会被安全暂存，完成解锁后自动继续连接与执行。

---

## 🛡️ 本机 MCP 服务与多层次安全

### 🤖 本机 MCP 服务（面向 AI Agent 的受控终端桥梁）

在 **「设置 → MCP 服务」** 中，可为不同的 AI 客户端（如 Claude Code、Antigravity、Cursor 等）分别签发独立令牌，并按「客户端 × 主机 / 本地终端」精细配置白名单与权限级别：

- **客户端粒度隔离与白名单免扰**：每个客户端独立持有加密持久化的主机白名单（修改主机地址/端口/用户名后自动暂停授权）。白名单主机直接建连无需弹窗；未加入白名单的主机默认不可见，开启临时申请后需弹窗确认且仅本次会话有效。
- **按目标独立三档权限（仅只读 / 高危弹窗 / 完全放行）**：不同客户端对同一台主机或本地终端可设不同档位——敏感/生产机可设为「仅只读」彻底禁用命令执行、终端输入与文件写入；开发机默认「高危弹窗」（常规操作与文件写入直接放行，仅高危命令或终端输入冲突时弹窗）；测试机可设为「完全放行」。
- **统一前台终端执行与人机协同**：所有 SSH 与本地终端命令均在前台终端同步执行并自动截取增量输出；遇到 `sudo` 密码或交互确认会自动感知等待，你可随时直接接管输入。若检测到终端有未提交草稿，右下角非阻塞浮窗会自动暂停，支持「清空输入并执行」或等你执行完自己命令后点「我已处理，继续执行」。锁屏、更换令牌或停止服务自动回收临时会话，所有调用均保留可展开详情的内存审计日志。

### 🔐 六重安全防线

| 安全维度 | 实现机制 |
| :--- | :--- |
| **凭据只写不回显 & 内存零化** | 已保存的服务器密码、私钥、口令与 WebDAV 密钥绝不跨 FFI 回传至 UI 层明文展示；底层 Rust 使用 `zeroize` 及时擦除敏感内存。更换主机目标后需重新确认凭据。 |
| **本地敏感数据静态加密** | 落盘全部采用 `AES-256-GCM` 密文存储；Windows 依托 DPAPI、macOS/iOS 依托 Keychain、Linux 依托 Secret Service（需 `libsecret-1-dev`）保护主密钥。 |
| **跨平台应用锁 & 生物识别** | 主密码使用 `PBKDF2-HMAC-SHA256`（200,000 轮 + 随机盐）；支持 Windows Hello、Touch ID、Face ID、Android 生物识别、超时自动锁屏及多任务切换隐私遮罩。 |
| **`known_hosts` TOFU 管理** | 首次连接弹出 `SHA256` 公钥指纹确认框，密钥变更时醒目告警；安全中心内置可视化检索与移除管理界面。 |
| **高危操作与剪贴板防护** | 执行 `rm -rf`、`mkfs`、`dd of=/dev/...`、`shutdown`/`reboot`、`DROP TABLE` 等破坏性命令片段前弹出红色二次确认；支持敏感剪贴板 30 秒自动清空。 |
| **WebDAV E2EE & 签名更新** | WebDAV 强制 HTTPS（仅本机回环允许 HTTP）与 `AES-256-GCM` 端到端加密，带强 ETag 冲突重试保护；应用内自动更新内置 **Ed25519 公钥验签**，杜绝篡改包。 |

---

## 🏗️ 系统架构

```mermaid
flowchart LR
    subgraph UI["Flutter 跨五端 UI (Windows / macOS / Linux / Android / iOS)"]
        WS["极简工作区 & xterm3 终端"]
        DR["三合一抽屉 (SFTP / 监控 / 片段)"]
        LOCK["应用锁 · 生物识别 · 隐私遮罩"]
    end

    subgraph CORE["Rust 异步核心 (Dart FFI · 零明文回传 · zeroize)"]
        MUX["russh 单连接多路复用引擎"]
        PTY["本地终端 (ConPTY / POSIX PTY)"]
        VAULT["AES-256-GCM 静态加密 & TOFU"]
        SYNC["WebDAV E2EE 双向智能合并"]
    end

    subgraph MCP["本机 Streamable HTTP MCP 网关"]
        GATE["令牌隔离 · 客户端×主机三档权限 · 审计日志"]
    end

    WS <--> MUX
    WS <--> PTY
    DR <--> MUX
    LOCK --> VAULT
    MUX <-->|"单条加密 SSH 通道<br/>(PTY + SFTP + Monitor)"| REMOTE[("远程 Linux / Unix 服务器")]
    SYNC <-->|"HTTPS · AES-256-GCM 密文"| DAV[("坚果云 / Nextcloud / Alist / 群晖")]
    AI["AI 客户端 (Claude / Cursor)"] <--> GATE
    GATE <--> WS
```

---

## 📥 下载与安装

前往 [**GitHub Releases**](https://github.com/mox1206/NexusSSH/releases/latest) 下载对应平台的预编译安装包（支持应用内自动检查更新与 Ed25519 签名校验）：

| 平台 | 发行包格式 | 说明 |
| :--- | :--- | :--- |
| **Windows (x64)** | `nexus_ssh-*-windows-x64.zip` | 免安装便携版，解压即用，内置应用内自动替换更新与 ConPTY 支持 |
| **macOS (Universal)** | `nexus_ssh-*-macos-universal.zip` | 原生支持 Apple Silicon (`arm64`) 与 Intel (`x86_64`) |
| **Linux (x64)** | `nexus_ssh-*-linux-x64.tar.gz` | 需系统提供可用的 Secret Service（如 `gnome-keyring` / `libsecret`）以保护主密钥 |
| **Android** | `nexus_ssh-*-android-*.apk` | 提供按 ABI 拆分的精简安装包（`arm64-v8a` / `armeabi-v7a` / `x86_64`） |
| **iOS** | 源码编译 | 克隆仓库后通过 Xcode + Flutter 签名构建 |

> [!TIP]
> 本地主密钥绑定当前系统安全存储（如 Windows DPAPI / Keychain），直接拷贝应用目录无法在新设备解密。迁移设备前，请在「设置 → WebDAV 同步」中开启端到端加密备份。

---

## 🛠️ 开发与源码构建

### 环境要求

- **Flutter**：`3.47.7`（Dart `3.13.5`）
- **Rust**：稳定版工具链（`cargo` / `rustc`）
- **Linux 额外依赖**：`libsecret-1-dev` 及可用的 Secret Service

### 常用命令

```bash
# 1. 运行 Rust 单元测试、SSH2 / SFTP / TOFU 回环测试与 WebDAV 加密同步测试
cargo test --manifest-path rust/Cargo.toml

# 2. 静态代码检查与 Flutter 组件测试
flutter analyze
flutter test

# 3. Windows 桌面端运行 / Release 打包
flutter run -d windows
flutter build windows --release

# 4. Android 分 ABI Release 打包
flutter build apk --release --split-per-abi
```

> [!NOTE]
> 请按顺序执行 `cargo test` → `flutter analyze` → `flutter test`，避免并行执行导致 `rust/target` 下的 `.cargo-lock` 争用。

<details>
<summary>🔑 <strong>更新签名与自建发布配置（维护者指南）</strong></summary>

GitHub Releases 的 `latest.json` 同时包含签名与原始字段。客户端内置 Ed25519 公钥用于验证 `signedPayload`，仅信任验签通过后的版本、平台与文件摘要；未配置公钥、缺签或签名无效时自动更新会停止。

- 在受控环境生成一对专用 Ed25519 密钥并安全备份（不入库）：
  - 将原始 32 字节私钥种子的标准 Base64 值写入 GitHub Actions Secret：`NEXUS_UPDATE_SIGNING_KEY`
  - 将原始 32 字节公钥的标准 Base64 值写入仓库变量：`NEXUS_UPDATE_PUBLIC_KEY`（签名脚本不接受 PEM 文本）
- 日常本地构建若需启用自动更新校验，请追加编译参数：
  ```bash
  flutter build windows --release --dart-define=NEXUS_UPDATE_PUBLIC_KEY=<公钥的Base64值>
  ```
- 首次启用签名校验请从可信渠道获取安装包；更换签名密钥前需先发布可验证的过渡版本，避免旧客户端失去升级路径。

</details>

---

## 🤝 参与贡献与开源协议

欢迎提交 [Issue](https://github.com/mox1206/NexusSSH/issues) 反馈 Bug 或提出新想法，也欢迎直接发起 Pull Request！如果 **Nexus SSH** 帮到了你，欢迎点一颗 **Star ⭐** 支持项目持续迭代。

本项目基于 [MIT License](LICENSE) 开源。
