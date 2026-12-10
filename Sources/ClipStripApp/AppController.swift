import AppKit
import Carbon.HIToolbox
import ClipStripCore
import Foundation
import SwiftUI

public enum UpdateUIState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(UpdateManifest)
    case downloading
    case failed(String)
}

public enum SettingsTab: Int, Sendable {
    case general = 0
    case privacy = 1
    case tailscale = 2
    case updates = 3
}

@MainActor
@Observable
public final class AppController {
    public let database: ClipboardDatabase
    public let monitor: ClipboardMonitor
    public let pasteService: PasteService
    public let hotKeyManager = HotKeyManager()
    public let tailscaleServer: TailscaleHTTPServer

    public var settings: AppSettings
    public var clips: [ClipItem] = []
    public var pinboards: [Pinboard] = []
    public var selectedKind: ClipKind? = nil
    public var activePinboardID: UUID? = nil
    public var searchQuery: String = "" {
        didSet {
            scheduleReload()
        }
    }
    public var selectedIndex: Int = 0
    public var scrollResetToken: UUID = UUID()
    public var previewItem: ClipItem? = nil
    public var toastMessage: String? = nil

    public var tailscaleStatus: TailscaleStatusSnapshot = .unavailable
    public var tailscaleRunningAddress: String? = nil
    public var tailscaleError: String? = nil
    public var tailscaleToken: String
    public var tailscalePeerToken: String
    public var databaseStats = DatabaseStats(totalClips: 0, pinnedClips: 0, blobCount: 0)
    public var updateState: UpdateUIState = .idle
    public var selectedSettingsTab: SettingsTab = .general

    private var reloadTask: Task<Void, Never>?
    private var pruneTimer: Timer?
    private var toastTask: Task<Void, Never>?

    public var onTogglePanel: (() -> Void)?
    public var onHidePanel: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    public init() throws {
        let db = try ClipboardDatabase()
        self.database = db
        let loadedSettings = AppSettings.load()
        self.settings = loadedSettings
        self.tailscaleToken = TokenStore.loadOrCreateToken(in: db.baseDirectory)
        self.tailscalePeerToken = TokenStore.loadPeerToken(in: db.baseDirectory)

        self.pasteService = PasteService(database: db)
        self.monitor = ClipboardMonitor(database: db) { .default }
        self.pasteService.attachMonitor(self.monitor)

        let tokenURLDir = db.baseDirectory
        self.tailscaleServer = TailscaleHTTPServer(
            database: db,
            tokenProvider: { TokenStore.loadOrCreateToken(in: tokenURLDir) }
        )

        self.monitor.settingsProvider = { [weak self] in
            self?.settings ?? .default
        }
        self.tailscaleServer.onClipReceived = { [weak self] payload in
            await self?.handleIncomingTailscaleClip(payload)
        }
        self.monitor.onClipCaptured = { [weak self] _ in
            self?.refreshClipsAndStats()
        }

        self.hotKeyManager.onTrigger = { [weak self] in
            self?.onTogglePanel?()
        }
    }

    public func startServices() {
        monitor.start()
        applyHotKey()
        startHourlyPruneTimer()

        Task {
            _ = try? await database.pruneExpired(olderThanDays: settings.retentionDays)
            await loadInitialData()
            await refreshTailscaleStatus()
            if settings.tailscaleEnabled {
                await startTailscaleServerIfEnabled()
            }
            if settings.autoCheckUpdates {
                try? await Task.sleep(for: .seconds(5))
                await checkForUpdates(silent: true)
            }
        }
    }

    public func stopServices() {
        monitor.stop()
        hotKeyManager.unregister()
        pruneTimer?.invalidate()
        pruneTimer = nil
        tailscaleServer.stop()
    }

    public func loadInitialData() async {
        pinboards = (try? await database.fetchPinboards()) ?? []
        await reloadClipsNow()
        databaseStats = (try? await database.stats()) ?? databaseStats
    }

    public func refreshClipsAndStats() {
        scheduleReload()
        Task {
            databaseStats = (try? await database.stats()) ?? databaseStats
        }
    }

    public func resetPanelSessionState() {
        previewItem = nil
        searchQuery = ""
        selectedIndex = 0
        scrollResetToken = UUID()
        scheduleReload()
    }

    public func clearTransientCachesOnHide() {
        previewItem = nil
    }

    public func applyHotKey() {
        _ = hotKeyManager.register(
            keyCode: settings.hotKeyCode,
            modifiers: settings.hotKeyModifiers
        )
    }

    public func saveSettings(_ updated: AppSettings) {
        let hotKeyChanged = updated.hotKeyCode != settings.hotKeyCode || updated.hotKeyModifiers != settings.hotKeyModifiers
        let tailscaleChanged = updated.tailscaleEnabled != settings.tailscaleEnabled || updated.tailscalePort != settings.tailscalePort
        settings = updated
        settings.save()

        if hotKeyChanged {
            applyHotKey()
        }
        if tailscaleChanged {
            Task {
                if settings.tailscaleEnabled {
                    await startTailscaleServerIfEnabled()
                } else {
                    tailscaleServer.stop()
                    tailscaleRunningAddress = nil
                    tailscaleError = nil
                }
            }
        }
    }

    // MARK: - Selection & Actions

    public func selectFilter(kind: ClipKind?) {
        selectedKind = kind
        selectedIndex = 0
        scrollResetToken = UUID()
        scheduleReload()
    }

    public func selectPinboard(_ id: UUID?) {
        activePinboardID = id
        selectedIndex = 0
        scrollResetToken = UUID()
        scheduleReload()
    }

    public func moveSelection(delta: Int) {
        guard !clips.isEmpty else {
            selectedIndex = 0
            return
        }
        let next = max(0, min(clips.count - 1, selectedIndex + delta))
        selectedIndex = next
    }

    public func pasteSelected(asPlainText: Bool? = nil) {
        guard clips.indices.contains(selectedIndex) else { return }
        pasteClip(clips[selectedIndex], asPlainText: asPlainText)
    }

    public func pasteQuickIndex(_ oneBasedIndex: Int, asPlainText: Bool? = nil) {
        let idx = oneBasedIndex - 1
        guard clips.indices.contains(idx) else { return }
        pasteClip(clips[idx], asPlainText: asPlainText)
    }

    public func pasteClip(_ item: ClipItem, asPlainText: Bool? = nil) {
        let plain = asPlainText ?? settings.pasteAsPlainTextByDefault
        let direct = settings.pasteDirectlyIntoActiveApp
        Task {
            let outcome = await pasteService.paste(
                item: item,
                asPlainText: plain,
                pasteDirectly: direct
            ) { [weak self] in
                self?.onHidePanel?()
            }
            switch outcome {
            case .pastedDirectly:
                break
            case .copiedOnly:
                showToast("已复制到剪贴板，请按 ⌘V 粘贴")
            case .copiedNeedsAccessibility:
                showToast("已复制，授予辅助功能权限后可直接自动粘贴")
            case .copiedSecureInputActive:
                showToast("目标处于安全输入模式，已复制请手动 ⌘V")
            }
        }
    }

    public func togglePin(_ item: ClipItem) {
        let targetPinboard: UUID?
        if item.isPinned {
            targetPinboard = nil
        } else {
            targetPinboard = activePinboardID ?? pinboards.first?.id ?? Pinboard.defaultPinboardID
        }
        Task {
            try? await database.assignPinboard(clipID: item.id, pinboardID: targetPinboard)
            await reloadClipsNow()
            databaseStats = (try? await database.stats()) ?? databaseStats
        }
    }

    public func deleteClip(_ item: ClipItem) {
        Task {
            try? await database.deleteClip(id: item.id, blobGraceSeconds: 0)
            if previewItem?.id == item.id {
                previewItem = nil
            }
            await reloadClipsNow()
            databaseStats = (try? await database.stats()) ?? databaseStats
        }
    }

    public func deleteSelectedClip() {
        guard clips.indices.contains(selectedIndex) else { return }
        deleteClip(clips[selectedIndex])
    }

    public func pruneExpiredNow() {
        Task {
            let removed = (try? await database.pruneExpired(
                olderThanDays: settings.retentionDays,
                blobGraceSeconds: 0
            )) ?? 0
            await reloadClipsNow()
            databaseStats = (try? await database.stats()) ?? databaseStats
            showToast("已清理 \(removed) 条超过 \(settings.retentionDays) 天的记录")
        }
    }

    public func clearUnpinnedHistory() {
        Task {
            let removed = (try? await database.clearUnpinnedHistory(blobGraceSeconds: 0)) ?? 0
            await reloadClipsNow()
            databaseStats = (try? await database.stats()) ?? databaseStats
            showToast("已清空 \(removed) 条非固定历史")
        }
    }

    public func createPinboard(name: String, colorHex: String = "#3B82F6") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let board = Pinboard(name: trimmed, colorHex: colorHex, sortOrder: pinboards.count)
        Task {
            try? await database.upsertPinboard(board)
            pinboards = (try? await database.fetchPinboards()) ?? pinboards
        }
    }

    // MARK: - Tailscale Sync

    public func refreshTailscaleStatus() async {
        tailscaleStatus = await TailscaleDiscovery.probeStatus()
    }

    public func startTailscaleServerIfEnabled() async {
        guard settings.tailscaleEnabled else { return }
        tailscaleError = nil
        do {
            let addr = try await tailscaleServer.start(port: settings.tailscalePort)
            tailscaleRunningAddress = addr
        } catch {
            tailscaleRunningAddress = nil
            tailscaleError = error.localizedDescription
        }
    }

    public func regenerateTailscaleToken() {
        tailscaleToken = TokenStore.regenerateToken(in: database.baseDirectory)
        showToast("已重新生成 Tailscale 密钥")
    }

    public func updateLocalTailscaleToken(_ rawToken: String) -> Bool {
        let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= TokenStore.minimumTokenLength else { return false }
        if TokenStore.saveToken(clean, filename: "tailscale.token", in: database.baseDirectory) {
            tailscaleToken = clean
            showToast("已更新本机 Tailscale 密钥")
            return true
        }
        return false
    }

    public func updatePeerTailscaleToken(_ rawToken: String) {
        let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = TokenStore.saveToken(clean, filename: "tailscale_peer.token", in: database.baseDirectory)
        tailscalePeerToken = clean
    }

    private var effectivePeerToken: String {
        let peer = tailscalePeerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return peer.isEmpty ? tailscaleToken : peer
    }

    public func sendToTailscalePeer(_ item: ClipItem) {
        let peer = settings.tailscalePeerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !peer.isEmpty else {
            showToast("请先在设置中填写或选择对端 Tailscale 设备")
            return
        }
        let port = settings.tailscalePort
        let token = effectivePeerToken
        Task {
            do {
                try await TailscaleSyncClient.pushClip(
                    item,
                    database: database,
                    peerHost: peer,
                    port: port,
                    token: token
                )
                showToast("已通过 Tailscale 发送到 \(peer)")
            } catch {
                showToast("Tailscale 发送失败: \(error.localizedDescription)")
            }
        }
    }

    public func pullFromTailscalePeer() {
        let peer = settings.tailscalePeerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !peer.isEmpty else {
            showToast("请先填写或选择对端 Tailscale 设备")
            return
        }
        let port = settings.tailscalePort
        let token = effectivePeerToken
        Task {
            do {
                let payloads = try await TailscaleSyncClient.pullRecentClips(
                    peerHost: peer,
                    port: port,
                    token: token
                )
                for p in payloads {
                    await handleIncomingTailscaleClip(p, writeToPasteboard: false)
                }
                showToast("已拉取 \(payloads.count) 条对端记录")
            } catch {
                showToast("拉取失败: \(error.localizedDescription)")
            }
        }
    }

    private func handleIncomingTailscaleClip(_ payload: TailscaleSyncPayload, writeToPasteboard: Bool = true) async {
        let appLabel = payload.sourceDevice.map { "Tailscale · \($0)" } ?? "Tailscale"
        var saved: ClipItem?
        if payload.kind == .image,
           let b64 = payload.imageBase64,
           let data = Data(base64Encoded: b64),
           data.count <= settings.maxBlobBytes,
           let blob = try? await database.storeBlob(data, fileExtension: "png") {
            let hash = ClipboardMonitor.sha256Hex(data)
            let item = ClipItem(
                kind: .image,
                contentHash: hash,
                blobFilename: blob,
                byteSize: data.count,
                sourceAppName: appLabel,
                sourceBundleID: "com.tailscale.ipn.macos",
                createdAt: payload.createdAt
            )
            saved = try? await database.saveClip(item)
        } else if let text = payload.plainText, !text.isEmpty {
            let hash = ClipboardMonitor.sha256Hex(Data(("text:" + text).utf8))
            let item = ClipItem(
                kind: payload.kind,
                contentHash: hash,
                plainText: text,
                colorHex: payload.colorHex,
                byteSize: text.utf8.count,
                sourceAppName: appLabel,
                sourceBundleID: "com.tailscale.ipn.macos",
                createdAt: payload.createdAt
            )
            saved = try? await database.saveClip(item)
        }

        if writeToPasteboard, let saved {
            await pasteService.writeToPasteboard(saved, asPlainText: false)
        }
        await reloadClipsNow()
        databaseStats = (try? await database.stats()) ?? databaseStats
    }

    // MARK: - In-App Self Update

    public func checkForUpdates(silent: Bool = false) async {
        if !silent {
            updateState = .checking
        }
        do {
            let result = try await AppUpdater.checkForUpdate(manifestURLString: settings.updateManifestURL)
            switch result {
            case .upToDate:
                if !silent {
                    updateState = .upToDate
                }
            case .updateAvailable(let manifest, _):
                updateState = .available(manifest)
                if silent {
                    showToast("发现 ClipStrip 新版本 v\(manifest.version)，可在设置中一键更新")
                }
            }
        } catch {
            if !silent {
                updateState = .failed(error.localizedDescription)
            }
        }
    }

    public func installUpdate(_ manifest: UpdateManifest) {
        updateState = .downloading
        Task {
            do {
                let staged = try await AppUpdater.downloadAndVerify(manifest: manifest)
                try AppUpdater.scheduleReplacementAndRelaunch(
                    stagedRoot: staged.stagedRoot,
                    newAppURL: staged.appURL
                )
                NSApp.terminate(nil)
            } catch {
                updateState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Private Helpers

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            await reloadClipsNow()
        }
    }

    private func reloadClipsNow() async {
        let fetched = (try? await database.fetchClips(
            search: searchQuery,
            kind: selectedKind,
            pinboardID: activePinboardID,
            limit: 150
        )) ?? []
        clips = fetched
        if clips.isEmpty {
            selectedIndex = 0
        } else if selectedIndex >= clips.count {
            selectedIndex = clips.count - 1
        }
    }

    private func startHourlyPruneTimer() {
        pruneTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.database.pruneExpired(olderThanDays: self.settings.retentionDays)
                self.databaseStats = (try? await self.database.stats()) ?? self.databaseStats
                await self.reloadClipsNow()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
    }

    public func showToast(_ text: String) {
        toastTask?.cancel()
        toastMessage = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}
