<div align="center">

<img src="docs/assets/icon.png" alt="Clashit 图标" width="112" height="112" />

# Clashit

**使用 Swift 6 与 SwiftUI 原生编写的 macOS Mihomo（Clash Meta）客户端。**

权限分离 TUN · 加密配置库 · 托管内核与自动回滚 · 实时流量监控

<p>
  <a href="README.md">English</a> ·
  <a href="README.zh-CN.md"><strong>简体中文</strong></a>
</p>

<p>
  <a href="https://github.com/alexmaze/clashit/actions/workflows/ci.yml"><img src="https://github.com/alexmaze/clashit/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/alexmaze/clashit/releases"><img src="https://img.shields.io/github/v/release/alexmaze/clashit?display_name=tag&color=205fb9" alt="Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" /></a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/overview-zh-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/overview-zh-light.png" />
  <img src="docs/assets/overview-zh-light.png" alt="Clashit 概览界面" width="860" />
</picture>

</div>

---

Clashit 是为 macOS 14+ 原生打造的 [Mihomo](https://github.com/MetaCubeX/mihomo) 客户端，采用 Swift 6、SwiftUI、AppKit 与 SystemConfiguration 构建。应用仅管理自己启动的 Mihomo 子进程，不影响本机单独运行的其他代理客户端或内核。

## 核心特性

- **外观与导航** — 内置 11 套主题，每套均支持浅色、深色和跟随系统。强调色随主题自动切换。策略组默认显示列表，也可切换为网格，重启后保留上次布局。支持 **简体中文与 English** 即时切换。
- **策略组导航** — 每次只显示一组节点。2～6 组且宽度足够时使用顶部标签，组数更多或标签放不下时改用侧栏。支持跨组搜索，清空搜索后回到原组。「总览」可查看各组当前选择并对匹配节点去重测速。
- **托管 Mihomo 内核与应用自更新** — 随包内置可离线启动的 Mihomo 内核（也可随时切换外部自定义路径）。运行期间默认每 24 小时检查官方正式版，自动核对 SHA-256 摘要与 CPU 架构并预检配置，支持立即重启应用或下次启动生效；新内核启动失败时自动回滚，也可手动回退上一可用版。应用本体内置更新器，支持检查 GitHub Releases 并校验 SHA-256、架构与严格代码签名。
- **权限分离的 TUN 智能接管** — 可选的 `ClashitTunnel` 辅助服务通过 `SMAppService` 注册，仅负责创建 `utun` 网卡、配置路由并通过 XPC 移交文件描述符，不接触任何订阅、YAML 或命令。默认绕过本机、私网、链路本地、运营商共享网段与组播地址，支持自定义 CIDR 排除项，关闭 TUN 时自动核对并恢复原有系统代理。
- **按订阅选择配置模式** — 保留完整配置，或提取节点复用个人模板。均衡模板提供十个策略组、离线基础规则和可独立开关的社区分类更新。[模板使用与回滚说明](docs/Rule-Templates.md)
- **加密配置库与安全审查** — 配置原文、用户修改、授权记录与验证证据以 **AES-GCM** 加密存储于 `library.sealed`，密钥保存在本机登录钥匙串。订阅更新（仅接受 HTTPS、≤ 8 MB）涉及生效配置的改动先进入待处理队列供审查；首次启动配置声明的本机 DNS 监听需要明确同意，通配绑定会展示收窄至回环的差异；手动切换时，内核启动成功即应用新配置。出口验证在后台进行，失败时保留所选配置，可在配置库复核或切回历史版本。
- **请求观测、流量历史与内置诊断** — 请求查看器支持关键字、协议、进程与策略组合筛选、批量断开及脱敏 CSV 导出；`traffic.sqlite3` 按进程/策略/域名保存近 30 天小时级汇总；支持节点并发测速、单节点 DNS/连接复核、HTTPS 出口实测验证，以及无需外网即可校验链路的 1.2 MB **回环实测**。
- **规则资源** — 在「Geo 数据库」和「规则集」之间切换，查看已保存或待审的配置版本。切换查看对象不会改变连接。GeoIP、GeoSite 和 ASN 文件支持下载、离线校验、本地导入和移至废纸篓。
- **规则集更新** — 运行中的普通配置可单独或批量更新远程规则集，失败项可重试。共享模板整组更新，应用新版后生效。停核后按版本显示最近采集的条数和更新时间。无法确认文件归属时，缓存大小显示为未知。
- **仅本次指定下载节点** — 确认更新时，可借用任一已应用配置中的独立节点或本地缓存完整的动态节点，覆盖本次下载出口。主内核停止时也可通过临时内核下载。节点失效时停止，可换节点重试剩余项。运行中的规则集和 Geo 库可选择立即重启或在下次正常启动同一配置版本时生效。Clashit 的 TUN 开启时，以及无法确认缓存归属或还原节点参数时，暂不支持指定节点。
- **深度 macOS 系统集成** — 支持登录时启动、启动自动开启内核并恢复上次接管方式、所有窗口关闭时隐藏 Dock 图标、自定义系统代理绕过列表，并能实时感知休眠唤醒和网络切换。

## 界面预览

<div align="center">
<table>
  <tr>
    <td align="center" width="46%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menu-zh-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/menu-zh-light.png" />
        <img src="docs/assets/menu-zh-light.png" alt="Clashit 菜单栏弹窗" width="380" />
      </picture>
      <br />
      <sub><strong>菜单栏弹窗</strong> — 实时速率曲线、内核启停、出站模式、系统代理与 TUN 快捷控制</sub>
    </td>
    <td align="center" width="54%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/settings-zh-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/settings-zh-light.png" />
        <img src="docs/assets/settings-zh-light.png" alt="Clashit 设置与主题" width="440" />
      </picture>
      <br />
      <sub><strong>设置页</strong> — 11 套主题及配套强调色、语言实时切换、开机启动、TUN 接管与内核/应用更新</sub>
    </td>
  </tr>
</table>
</div>

## 下载与安装

### 从 GitHub Releases 下载（Apple Silicon）

1. 前往 [GitHub Releases](https://github.com/alexmaze/clashit/releases) 下载最新版 `Clashit-v*-arm64.zip`（附 `SHA256SUMS.txt` 校验文件）。
2. 解压后将 **`Clashit.app`** 拖入 `/Applications`（应用程序）目录。
3. 从「应用程序」打开 Clashit。

> [!NOTE]
> **关于临时签名与 Intel Mac：**
> - 当前 GitHub Release 产物面向 **Apple Silicon（arm64）**，采用**临时签名（Ad-hoc）**构建，尚未经过 Apple Developer ID 签名与公证。首次打开时如遇 macOS 安全拦截，请前往 **系统设置 → 隐私与安全性** 点击「仍要打开」，或在访达中右键 `Clashit.app` 选择「打开」。
> - 覆盖更新临时签名版本后，系统可能会再次请求允许访问**登录钥匙串**，或要求在「登录项与扩展」中重新批准 **TUN 辅助服务**。
> - **Intel（x86_64）** Mac 请参考下方[从源码构建](#从源码构建)（构建脚本会自动下载并校验对应架构的 `amd64` Mihomo 内核）。

## 一分钟上手

1. **零外网回环实测（无需订阅）** — 打开概览页点击「回环实测」。内置直连配置会离线启动本机 Mihomo，通过 HTTP `CONNECT` 在两个回环端点间双向传输约 1.2 MB 数据并逐字节校验；不访问外网、不改动系统代理，测试完成后内核保持运行，可直接到「请求查看器」和「网络诊断」查看命中规则与耗时。
2. **添加配置文件** — 将可信的 UTF-8 YAML 文件拖入主窗口，或在「配置库」中点击「导入文件」或「添加订阅」。
3. **审查并启用** — 在「配置库 → 审查」确认原文摘要、预计生效字段及本机 DNS 授权，启用配置后点击右上角的「启动」。
4. **接管流量** — 可为终端或应用手动指定混合代理端口（默认 `127.0.0.1:7890`，被占用时自动回退至 `17890`），或按需开启「系统代理」或「TUN 智能接管」。
5. **识别进程（可选）** — 「设置 → 网络与内核 → 请求查看器 → 始终识别进程」默认关闭，内核按分流规则需要查找进程。开启后会尝试识别每条新连接的进程，增加一些 CPU 开销。已有连接不会补查。配置文件显式指定的 `find-process-mode` 优先。

关闭主窗口后，Clashit 会继续在菜单栏运行。退出应用时会恢复系统代理。

### 启用 TUN 智能接管

仅使用普通代理或系统代理无需注册 TUN 服务。若需开启 TUN：

1. 确认正在运行的是位于 `/Applications` 中的 `Clashit.app`。
2. 打开 **设置 → TUN 智能接管**，点击「注册辅助服务」。
3. 在 macOS **系统设置 → 通用 → 登录项与扩展** 中允许 **Clashit / ClashitTunnel** 在后台运行。
4. 回到 Clashit，待状态变为「已授权」后，即可从概览页或菜单栏开启 TUN。

## 安全与隐私边界

- **进程隔离**：仅管理自己启动的 Mihomo 子进程，不干扰外部运行的同类工具。
- **配置加密存储**：配置原文、自定义优先规则、授权状态与验证记录以 AES-GCM 加密保存在 `~/Library/Application Support/Clashit/library.sealed`，密钥存放于本机登录钥匙串；临时运行配置权限为 `0600` 并在就绪或失败后立即删除。
- **透明的流量统计**：`traffic.sqlite3` 仅保存近 30 个自然日的小时级汇总（进程名、策略名、域名、字节数），不记录单条请求路径、完整 URL、请求头或正文，未单独加密，可在流量页一键清空。
- **明确边界**：不包含 TLS MITM 解密、远程控制接口（控制端口仅监听回环并使用随机密钥）、自动读取外部相对路径文件或 Base64 节点列表转换。

更多模块架构、TUN XPC 安全边界、命令行验收与图标检查说明，请参阅 [docs/Architecture.md](docs/Architecture.md) 与 [SECURITY.md](SECURITY.md)。

## 从源码构建

需要 **macOS 14+** 与 **Swift 6** 工具链（Xcode 16+ 或匹配的 Command Line Tools）。首次构建由 SwiftPM 获取锁定版本的 [Yams](https://github.com/jpsim/Yams)，`Scripts/build.sh` 会按 [`Resources/Mihomo.lock.json`](Resources/Mihomo.lock.json) 下载并校验对应本机架构的 Mihomo 内核（也可提前将 `.gz` 放入 `.build/mihomo/` 或通过 `CLASHIT_KERNEL_CACHE` 指定缓存目录）。

```sh
swift test
Scripts/build.sh
open dist/Clashit.app
```

- 执行 `Scripts/build.sh debug` 可构建调试版本。
- 可通过 `CLASHIT_SIGN_IDENTITY` 指定钥匙串签名身份，通过 `CLASHIT_APP` 指定输出路径。
- 也可直接使用 Xcode 打开 `Package.swift`。贡献指南见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 致谢与开源协议

- **Clashit** 基于 [GNU General Public License v3.0](LICENSE) 开源。
- 内置的 **Mihomo** 内核由 [MetaCubeX](https://github.com/MetaCubeX/mihomo) 及贡献者开发，采用 [GPL-3.0 许可](Resources/Mihomo-LICENSE)。当前锁定版本为 `v1.19.36`（[对应源码包](https://github.com/MetaCubeX/mihomo/archive/refs/tags/v1.19.36.tar.gz) · [构建流程](https://github.com/MetaCubeX/mihomo/tree/v1.19.36/.github/workflows)）。
- **Yams** 由 [JP Simard](https://github.com/jpsim/Yams) 及贡献者开发，采用 MIT 许可。
