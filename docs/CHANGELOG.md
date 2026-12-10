# ClipStrip 变更记录

## v1.0.2（2026-12-10，Build 2）
- **新增外网应用内自更新体系**：
  - 新增 `AppUpdater`（HTTPS 传输约束、语义化版本+Build 号比对、SHA256 校验、`ditto` 解压、`codesign` 验签、跨进程接力替换与失败回滚重启）。
  - 菜单栏新增「检查更新…」，设置页新增「应用内更新」页签（默认指向 `https://github.com/jasonmuxuan/clipstrip/releases/latest/download/manifest.json`，支持自定义镜像/NAS 更新源与启动自动检查开关）。
  - `AppSettings` 补齐向后兼容 `init(from decoder:)`，避免老版本升级丢配置。
- **构建与发布流水线升级**：
  - 新增 `.gitignore`，更新 `scripts/build_app.sh` 自动输出 `dist/ClipStrip.app`、`dist/ClipStrip.zip` 与带 SHA256 的 `dist/manifest.json`，并支持 `CLIPSTRIP_CODESIGN_IDENTITY` 固定证书签名。
  - 新增 `scripts/release_github.sh` 一键通过 `gh CLI` 发布 GitHub Releases 资产。
- **测试补强**：新增 `AppUpdaterTests`（4 项测试），全量 16 项单元测试通过，已更新部署 `/Applications/ClipStrip.app`。
- **GitHub 上线**：已在 `jasonmuxuan/clipstrip` 创建公开仓库并推送 `main`，发布 `v1.0.2` Release（实测外网 `releases/latest/download/manifest.json` 可正常拉取）。

## v1.0.1（2026-12-10）
- **Tailscale 双端密钥配对优化**：`TokenStore` 统一最小密钥长度为 `16` 位（`minimumTokenLength`），支持导入共享密钥与单独配置对端密钥（`tailscale_peer.token`，`0600` 权限）。
- **设置页表单排版修复**：修复 SwiftUI `Form(.grouped)` 中端口显示为 `9,477` 及标签错位问题，对齐对端地址、固定板与排除应用输入框。
- **简化 `/push` JSON 协议**：`TailscaleSyncPayload` 支持省略 `kind`（默认 `text`）与 `createdAt`（默认接收时间），便于 iOS 快捷指令直接调用。
- **测试补强**：新增 2 项单元测试（共 12 项全过），实测部署 `/Applications/ClipStrip.app` 并验证 Tailscale `/health` 接口返回 `ok`。

## v1.0.0（2026-12-09）
- 初始化基于原生 Swift 6 + SwiftUI + AppKit + SQLite3 的 **ClipStrip**（零第三方依赖）。
- 完成 Paste 风格底部滑出面板、按来源 App 着色卡片、ImageIO 缩略图管线、7 天滚动清理 + Pinboard 永久保留、隐私过滤、全局快捷键与可选 Tailscale 严绑监听服务。
- 初版 10 项单元测试通过，完成 `dist/ClipStrip.app` 打包与启动验证。
