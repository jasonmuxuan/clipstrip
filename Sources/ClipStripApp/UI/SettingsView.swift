import AppKit
import Carbon.HIToolbox
import ClipStripCore
import SwiftUI

struct SettingsView: View {
    @Bindable var controller: AppController

    @State private var draftSettings: AppSettings
    @State private var newExcludedBundle: String = ""
    @State private var newPinboardName: String = ""
    @State private var portInput: String
    @State private var peerTokenInput: String
    @State private var isEditingLocalToken = false
    @State private var localTokenInput: String = ""
    @State private var tokenFeedback: String? = nil
    @State private var isAccessibilityTrusted = PasteService.isAccessibilityTrusted(promptIfNeeded: false)
    @State private var isRecordingHotkey = false

    init(controller: AppController) {
        self.controller = controller
        _draftSettings = State(initialValue: controller.settings)
        _portInput = State(initialValue: String(controller.settings.tailscalePort))
        _peerTokenInput = State(initialValue: controller.tailscalePeerToken)
    }

    var body: some View {
        TabView(selection: $controller.selectedSettingsTab) {
            generalTab
                .tag(SettingsTab.general)
                .tabItem { Label("通用与 7 天保留", systemImage: "clock.arrow.circlepath") }

            privacyTab
                .tag(SettingsTab.privacy)
                .tabItem { Label("隐私排除", systemImage: "hand.raised") }

            tailscaleTab
                .tag(SettingsTab.tailscale)
                .tabItem { Label("Tailscale 直连", systemImage: "network") }

            updatesTab
                .tag(SettingsTab.updates)
                .tabItem { Label("应用内更新", systemImage: "arrow.triangle.2.circlepath") }
        }
        .padding(18)
        .frame(width: 600, height: 530)
        .onChange(of: draftSettings) { _, newValue in
            controller.saveSettings(newValue)
        }
        .onAppear {
            isAccessibilityTrusted = PasteService.isAccessibilityTrusted(promptIfNeeded: false)
            Task { await controller.refreshTailscaleStatus() }
        }
    }

    private var generalTab: some View {
        Form {
            Section("历史保留周期") {
                Picker("自动保留最近记录", selection: $draftSettings.retentionDays) {
                    Text("1 天").tag(1)
                    Text("3 天").tag(3)
                    Text("7 天（推荐默认）").tag(7)
                    Text("14 天").tag(14)
                    Text("30 天").tag(30)
                }

                HStack {
                    Text("当前共 \(controller.databaseStats.totalClips) 条记录（固定 \(controller.databaseStats.pinnedClips) 条，图片缓存 \(controller.databaseStats.blobCount) 个）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("立即清理过期") {
                        controller.pruneExpiredNow()
                    }
                    Button("清空非固定", role: .destructive) {
                        controller.clearUnpinnedHistory()
                    }
                }
            }

            Section("快捷键与粘贴行为") {
                HStack {
                    Text("全局唤起快捷键")
                    Spacer()
                    HotkeyCaptureButton(
                        keyCode: $draftSettings.hotKeyCode,
                        modifiers: $draftSettings.hotKeyModifiers,
                        isRecording: $isRecordingHotkey
                    )
                    hotKeyStatusBadge
                }

                Toggle("选中后直接自动粘贴到当前应用 (⌘V)", isOn: $draftSettings.pasteDirectlyIntoActiveApp)
                Toggle("默认以纯文本格式粘贴", isOn: $draftSettings.pasteAsPlainTextByDefault)

                HStack {
                    Label(
                        isAccessibilityTrusted ? "辅助功能权限已授予" : "未授予辅助功能权限（将仅复制，需手动 ⌘V）",
                        systemImage: isAccessibilityTrusted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(isAccessibilityTrusted ? .green : .orange)
                    .font(.caption)

                    Spacer()

                    Button("检查/申请权限") {
                        isAccessibilityTrusted = PasteService.isAccessibilityTrusted(promptIfNeeded: true)
                    }
                    .controlSize(.small)
                }

                if LaunchAtLoginManager.canRegisterAppBundle {
                    Toggle("登录 Mac 时自动启动", isOn: Binding(
                        get: { draftSettings.launchAtLogin },
                        set: { newVal in
                            draftSettings.launchAtLogin = newVal
                            _ = LaunchAtLoginManager.setEnabled(newVal)
                        }
                    ))
                }
            }

            Section("Pinboard 固定板") {
                HStack {
                    TextField("", text: $newPinboardName, prompt: Text("新建固定板名称（如：常用代码 / 账号）"))
                        .labelsHidden()
                    Button("添加") {
                        controller.createPinboard(name: newPinboardName)
                        newPinboardName = ""
                    }
                    .disabled(newPinboardName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var privacyTab: some View {
        Form {
            Section("自动保护策略") {
                Text("ClipStrip 默认自动忽略密码管理器标记（ConcealedType / TransientType / 1Password 标记），本地数据库权限锁定为 0600 并排除 Time Machine 备份。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("忽略通用剪贴板远程设备条目", isOn: $draftSettings.ignoreRemoteClipboard)
            }

            Section("排除应用 Bundle ID") {
                HStack {
                    TextField("", text: $newExcludedBundle, prompt: Text("输入 Bundle ID，例如 com.apple.Terminal"))
                        .labelsHidden()
                    Button("添加") {
                        let clean = newExcludedBundle.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty, !draftSettings.excludedBundleIDs.contains(clean) {
                            draftSettings.excludedBundleIDs.append(clean)
                        }
                        newExcludedBundle = ""
                    }
                }

                List {
                    ForEach(draftSettings.excludedBundleIDs, id: \.self) { bundleID in
                        HStack {
                            Text(bundleID)
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            Button(role: .destructive) {
                                draftSettings.excludedBundleIDs.removeAll { $0 == bundleID }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 180)
            }
        }
        .formStyle(.grouped)
    }

    private var tailscaleTab: some View {
        Form {
            Section("Tailscale 私网直连（默认关闭）") {
                Toggle("启用本机 Tailscale 监听服务", isOn: $draftSettings.tailscaleEnabled)

                HStack {
                    Text("Tailscale 状态")
                    Spacer()
                    Text(controller.tailscaleStatus.statusMessage)
                        .font(.caption)
                        .foregroundStyle(controller.tailscaleStatus.isRunning ? .green : .secondary)
                    Button("刷新") {
                        Task {
                            await controller.refreshTailscaleStatus()
                            if draftSettings.tailscaleEnabled {
                                await controller.startTailscaleServerIfEnabled()
                            }
                        }
                    }
                    .controlSize(.small)
                }

                if let runningAddr = controller.tailscaleRunningAddress {
                    LabeledContent("已严格绑定到 Tailscale 接口") {
                        Text(runningAddr)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if let err = controller.tailscaleError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                LabeledContent("监听端口") {
                    TextField("", text: $portInput, prompt: Text("9477"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 88)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: portInput) { _, raw in
                            let digits = raw.filter(\.isNumber)
                            if digits != raw {
                                portInput = digits
                                return
                            }
                            if let parsed = UInt16(digits), parsed >= 1024 {
                                draftSettings.tailscalePort = parsed
                            }
                        }
                }
            }

            Section("对端设备与 Bearer 鉴权密钥") {
                LabeledContent("对端地址") {
                    HStack(spacing: 8) {
                        TextField("", text: $draftSettings.tailscalePeerAddress, prompt: Text("100.x.y.z 或 *.ts.net"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)

                        if !controller.tailscaleStatus.peers.isEmpty {
                            Menu("选择设备") {
                                ForEach(controller.tailscaleStatus.peers) { peer in
                                    Button("\(peer.hostName) (\(peer.ipv4))\(peer.isOnline ? " · 在线" : " · 离线")") {
                                        draftSettings.tailscalePeerAddress = peer.ipv4
                                    }
                                }
                            }
                            .fixedSize()
                        }
                    }
                }

                LabeledContent("本机密钥") {
                    HStack(spacing: 6) {
                        Text(String(controller.tailscaleToken.prefix(10)) + "••••••••" + String(controller.tailscaleToken.suffix(6)))
                            .font(.system(.caption, design: .monospaced))
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(controller.tailscaleToken, forType: .string)
                            NSPasteboard.general.addTypes([PasteService.internalMarkerType], owner: nil)
                            NSPasteboard.general.setData(Data(), forType: PasteService.internalMarkerType)
                            controller.monitor.markInternalWriteHandled()
                            tokenFeedback = "已复制本机密钥"
                        }
                        .controlSize(.small)

                        Button(isEditingLocalToken ? "取消" : "导入") {
                            isEditingLocalToken.toggle()
                            localTokenInput = ""
                            tokenFeedback = nil
                        }
                        .controlSize(.small)

                        Button("重置") {
                            controller.regenerateTailscaleToken()
                            tokenFeedback = "已生成新密钥"
                        }
                        .controlSize(.small)
                    }
                }

                if isEditingLocalToken {
                    HStack(spacing: 8) {
                        TextField("", text: $localTokenInput, prompt: Text("粘贴共享密钥（至少 16 位）"))
                            .labelsHidden()
                            .font(.system(.caption, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                        Button("保存本机密钥") {
                            if controller.updateLocalTailscaleToken(localTokenInput) {
                                isEditingLocalToken = false
                                localTokenInput = ""
                                tokenFeedback = "本机密钥已更新"
                            } else {
                                tokenFeedback = "密钥至少需要 16 位字符"
                            }
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent("对端密钥（可选）") {
                    SecureField("", text: $peerTokenInput, prompt: Text("留空则默认使用本机密钥"))
                        .labelsHidden()
                        .font(.system(.caption, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: peerTokenInput) { _, newValue in
                            controller.updatePeerTailscaleToken(newValue)
                        }
                }

                HStack {
                    if let tokenFeedback {
                        Text(tokenFeedback)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即从对端拉取最近剪贴板") {
                        controller.pullFromTailscalePeer()
                    }
                    .disabled(draftSettings.tailscalePeerAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var updatesTab: some View {
        let current = AppVersionInfo.current()
        return Form {
            Section("当前版本与自动检查") {
                LabeledContent("当前版本") {
                    Text("v\(current.version) (Build \(current.build))")
                        .font(.system(.body, design: .monospaced))
                }
                Toggle("启动后后台自动检查更新", isOn: $draftSettings.autoCheckUpdates)
            }

            Section("外网 / 镜像更新源 (manifest.json)") {
                LabeledContent("更新清单地址") {
                    TextField("", text: $draftSettings.updateManifestURL, prompt: Text(AppSettings.defaultUpdateManifestURL))
                        .labelsHidden()
                        .font(.system(.caption, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Button("恢复默认 GitHub Releases") {
                        draftSettings.updateManifestURL = AppSettings.defaultUpdateManifestURL
                    }
                    .controlSize(.small)
                    Spacer()
                    Button("立即检查更新") {
                        Task { await controller.checkForUpdates(silent: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.updateState == .checking || controller.updateState == .downloading)
                }
            }

            Section("更新状态") {
                updateStatusContent
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var updateStatusContent: some View {
        switch controller.updateState {
        case .idle:
            Text("点击「立即检查更新」从配置的 HTTPS 清单地址拉取最新版本。")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查远程更新清单…")
                    .font(.caption)
            }

        case .upToDate:
            Label("当前已是最新版本", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout)

        case .available(let manifest):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("发现新版本 v\(manifest.version) (Build \(manifest.build))", systemImage: "sparkles")
                        .font(.headline)
                        .foregroundStyle(.blue)
                    Spacer()
                    Button("立即下载并重启更新") {
                        controller.installUpdate(manifest)
                    }
                    .buttonStyle(.borderedProminent)
                }

                if let notes = manifest.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                if !AppUpdater.canSelfReplaceCurrentBundle() {
                    Text("当前运行在构建目录或只读目录中，请先将 ClipStrip.app 放入 /Applications。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

        case .downloading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在下载安装包、校验 SHA256 与代码签名，校验通过后将自动重启…")
                    .font(.caption)
            }

        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
        }
    }

    @ViewBuilder
    private var hotKeyStatusBadge: some View {
        switch controller.hotKeyManager.status {
        case .active(let label):
            Text("生效中: \(label)")
                .font(.caption2)
                .foregroundStyle(.green)
        case .failed(let code, _):
            Text("冲突/失败 (\(code))")
                .font(.caption2)
                .foregroundStyle(.red)
        case .unregistered:
            Text("未注册")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct HotkeyCaptureButton: View {
    @Binding var keyCode: UInt32
    @Binding var modifiers: UInt32
    @Binding var isRecording: Bool
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "请按下新组合键…" : HotKeyManager.formatShortcut(keyCode: keyCode, modifiers: modifiers)) {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        }
        .buttonStyle(.bordered)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape {
                stopRecording()
                return nil
            }
            let carbonMods = HotKeyManager.carbonModifiers(from: event.modifierFlags)
            guard carbonMods != 0 else { return nil }
            keyCode = UInt32(event.keyCode)
            modifiers = carbonMods
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
