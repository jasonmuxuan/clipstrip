# ClipStrip — 项目记忆与跨会话交接入口（GEMINI.md）

> 最后更新：2026-12-10  
> 本文件记录已拍板决策、构建/系统框架真实踩坑根因、本机运行事实与当前交接状态（**严禁写入任何真实密钥或 Token 值**）。

---

## 1. 一句话定位

纯本地优先的原生 macOS **Paste 风格底部横向滑出剪贴板工具**（Swift 6 + SwiftUI + AppKit + 原生 C SQLite3，零第三方依赖），默认滚动保存最近 **7 天**历史（Pinboard 固定条目永久保留），并内置默认关闭、仅绑定 Tailscale `utun` 私网接口的可选跨设备推拉能力。

---

## 2. 已拍板硬约束（不可违背）

1. **零第三方依赖**：保持 `Package.swift` 仅依赖 macOS 14+ 系统框架（`SQLite3`、`AppKit`、`SwiftUI`、`Carbon`、`Network`、`CryptoKit`、`ImageIO`、`UniformTypeIdentifiers`、`ServiceManagement`），无需 CocoaPods 或完整 `Xcode.app` 即可在 CommandLineTools 下编译测试。
2. **默认 7 天保留策略**：`AppSettings.default.retentionDays == 7`；自动清理仅删除 `pinboard_id IS NULL` 的过期记录；孤立图片 Blob 清理保留 1 小时 `mtime` 宽限期（测试时显式传 `blobGraceSeconds: 0`）。
3. **隐私与本地文件权限底线**：数据目录 `~/Library/Application Support/ClipStrip/` 必须维持 `0700` 且排除 Time Machine 备份，SQLite 与 Token 文件维持 `0600`；自动忽略密码管理器标记及排除名单。
4. **Tailscale 安全红线**：默认关闭；开启时必须通过 `tailscale status --json` 与 `getifaddrs()` 双重锁定真实 `utun` 网卡并设置 `NWParameters.requiredInterface`，**严禁回退监听 `0.0.0.0`**；Token 比对必须恒定时间（`TokenStore.constantTimeEqual`）。
5. **零密钥入档**：所有文档与源码不得写入真实 `tailscale.token` 或 `tailscale_peer.token` 值。
6. **每次修改必同步文档（用户明确要求）**：今后每次修改代码、配置或重新打包后，**必须同步更新** [DEV_SPEC.md](DEV_SPEC.md)、本文件 [GEMINI.md](GEMINI.md) 与 [docs/CHANGELOG.md](docs/CHANGELOG.md)（涉及使用/接口变化时同步更新 [README.md](README.md)）。

---

## 3. 真实踩坑根因（本机实测与盲审实证）

1. **本机仅装 CommandLineTools（无 `Xcode.app`），缺失 `XCTest.framework`**
   - 仅可使用 Swift 6 自带 `Testing.framework`（`import Testing`、`@Test`、`#expect`），不可引入 `XCTest`；且 `Package.swift` 必须将纯逻辑拆为 library target `ClipStripCore`，测试仅链接 `ClipStripCore` 而不直接导入 `@main` executable `ClipStripApp`。
2. **Swift 6 严格并发编译边界**
   - `actor ClipboardDatabase.init` 的同步初始化体属于 nonisolated 上下文，建表与 `PRAGMA` 必须封装为 `static` 方法传入 `OpaquePointer?` 执行，全部文本/Blob 绑定必须用 `SQLITE_TRANSIENT`。
   - `OpaquePointer?` 不符合 `Sendable`，`deinit` 释放 `sqlite3*` 或 Carbon `EventHotKeyRef`/`EventHandlerRef` 时字段需标 `nonisolated(unsafe)`。
   - `NSImage` 在 Swift 6 中显式不可 `Sendable`，`ThumbnailCache.thumbnailAsync` 后台仅传递内部 `@unchecked Sendable` 的 `CGImage` 包装盒，回到 `@MainActor` 再构造 `NSImage`。
3. **`LSUIElement` 隐身应用缺失 Edit 菜单导致输入框快捷键全失效**
   - 无 Dock 图标应用默认无 `NSApp.mainMenu`，会导致搜索框与设置文本框内 `⌘A/⌘C/⌘V/⌘X/⌘Z` 报错音无响应；已在 [main.swift](Sources/ClipStripApp/main.swift) 启动时挂载隐藏 `Edit` 子菜单。
4. **SwiftUI `Form(.grouped)` 的 `TextField` 标题陷阱**
   - macOS `Form(.grouped)` 中 `TextField("9477", value: ..., format: .number)` 会把 `"9477"` 渲染成额外行标题并格式化出千分位逗号 `9,477`；所有表单输入须使用 `LabeledContent` + `TextField("", text: ..., prompt: Text(...)).labelsHidden()`。
5. **Tailscale 接口误绑 Clash/Surge Fake-IP 风险**
   - 本机若开代理软件，`utun` 上也可能出现 `100.64.0.0/10` 地址；因此不能仅扫 IP 段，必须以 `tailscale status --json` 返回的 `Self.TailscaleIPs` 与 `getifaddrs()` 精确反查到的 `utunX` 为准（例如 `100.64.x.x · utun2`）。
6. **`TokenStore` 最小长度一致性陷阱**
   - `v1.0.0` 中 UI 允许导入 `>= 16` 位密钥而 `loadOrCreateToken` 校验 `>= 32` 位，会导致重启后误覆盖用户导入的 16~31 位密钥；`v1.0.1` 已统一收口为 `TokenStore.minimumTokenLength = 16`。
7. **Ad-hoc 重签导致 TCC 辅助功能权限失效**
   - 每次执行 `codesign --force --deep --sign -` 都会变更 CDHash，导致旧授权处于系统设置看似勾选实则 `AXIsProcessTrusted() == false` 的状态；重装或自更新后如自动粘贴失效，需执行 `tccutil reset Accessibility com.clipstrip.app` 并重新勾选（或打包时传入 `CLIPSTRIP_CODESIGN_IDENTITY` 使用固定本地自签/Developer ID 证书）。
8. **配置结构升级必须向后兼容老 `UserDefaults`**
   - 为 `AppSettings` 新增字段（如 `updateManifestURL`、`autoCheckUpdates`）时，必须手写 `init(from decoder:)` 并对所有字段使用 `decodeIfPresent`，否则会造成升级后既有用户配置整份重置回 `.default`。
9. **外网更新需走 `ditto` + 跨进程脚本接力**
   - `unzip` 可能损坏 macOS `.app` 软链与权限，必须用 `ditto -xk --sequesterRsrc`；运行中进程不可直接覆盖自身 Bundle，需通过 `/tmp` 接力脚本等旧 PID 退出后原子替换（带 `.backup` 回滚）再 `open -n` 重启。

---

## 4. 本机环境与当前状态（2026-12-10 核实）

- **项目仓库**：远端 `https://github.com/jasonmuxuan/clipstrip.git`（分支 `main`）
- **当前版本与产物**：`v1.0.2`（Build `2`），本地产物位于 `dist/ClipStrip.app`、`dist/ClipStrip.zip`、`dist/manifest.json`；已发布 GitHub Release `https://github.com/jasonmuxuan/clipstrip/releases/tag/v1.0.2`（已实测 `releases/latest/download/manifest.json` 在线可拉取）。
- **已部署运行包**：`/Applications/ClipStrip.app`（`CFBundleIdentifier = com.clipstrip.app`，ad-hoc 签名校验通过，已在运行）
- **数据存储路径**：`~/Library/Application Support/ClipStrip/`（`clipstrip.sqlite` `0600`、`blobs/`、`tailscale.token`、`tailscale_peer.token`）
- **工具链与账号事实**：Apple Swift 6.1.2 / `arm64-apple-macosx15.0` SDK（CommandLineTools）；`gh` CLI 与内置浏览器均已登录 `jasonmuxuan`；Tailscale CLI `/usr/local/bin/tailscale`（`utun` 接口实测通过）
- **自动化验证状态**：`swift test` 4 个套件共 **16 项测试全部通过**（新增语义版本号对比、HTTPS 传输校验、老版本 `AppSettings` 兼容迁移与 SHA256 文件摘要校验）。
- **待按需实测项**（人工交互验证）：
  - 后续发 `v1.0.3` 时在设置的「应用内更新」点击「检查更新 → 下载并重启」实测一次跨版本原地热替换；
  - 桌面端按 `⌘⇧V` 唤起面板、授予辅助功能后自动 `⌘V` 粘贴，以及跨机 Tailscale 联调。
