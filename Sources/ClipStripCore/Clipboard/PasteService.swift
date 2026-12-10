import AppKit
import Carbon.HIToolbox
import Foundation

public enum PasteOutcome: Sendable, Equatable {
    case pastedDirectly
    case copiedOnly
    case copiedNeedsAccessibility
    case copiedSecureInputActive
}

/// Writes selected clips back to `NSPasteboard.general` with loop-prevention and clean ⌘V injection.
@MainActor
public final class PasteService {
    public nonisolated static let internalMarkerType = NSPasteboard.PasteboardType("com.clipstrip.internal-paste")

    private let database: ClipboardDatabase
    private weak var monitor: ClipboardMonitor?
    private(set) public var previousApplication: NSRunningApplication?

    public init(database: ClipboardDatabase, monitor: ClipboardMonitor? = nil) {
        self.database = database
        self.monitor = monitor
    }

    public func attachMonitor(_ monitor: ClipboardMonitor) {
        self.monitor = monitor
    }

    /// Captures the foreground app only if it is not ClipStrip itself.
    public func captureFrontmostApplicationIfExternal() {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        if front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApplication = front
        }
    }

    public static func isAccessibilityTrusted(promptIfNeeded: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: promptIfNeeded] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func writeToPasteboard(_ item: ClipItem, asPlainText: Bool) async {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .file:
            if asPlainText {
                pb.setString(item.filePaths.joined(separator: "\n"), forType: .string)
            } else {
                let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
                pb.writeObjects(urls)
                pb.setString(item.filePaths.joined(separator: "\n"), forType: .string)
            }

        case .image:
            if let blobName = item.blobFilename,
               let data = await database.loadBlobData(filename: blobName) {
                if blobName.hasSuffix(".jpg") {
                    pb.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg"))
                } else {
                    pb.setData(data, forType: .png)
                }
            }

        case .richText:
            if asPlainText {
                pb.setString(item.plainText ?? "", forType: .string)
            } else {
                if let rtf = item.rtfData {
                    pb.setData(rtf, forType: .rtf)
                }
                if let html = item.htmlText {
                    pb.setString(html, forType: .html)
                }
                if let plain = item.plainText {
                    pb.setString(plain, forType: .string)
                }
            }

        case .text, .link, .color:
            pb.setString(item.plainText ?? item.colorHex ?? "", forType: .string)
        }

        // Attach internal marker AFTER setting primary payload types so ClipboardMonitor ignores self-paste.
        pb.addTypes([Self.internalMarkerType], owner: nil)
        pb.setData(Data(), forType: Self.internalMarkerType)
        monitor?.markInternalWriteHandled()
    }

    public func paste(
        item: ClipItem,
        asPlainText: Bool,
        pasteDirectly: Bool,
        hidePanel: @escaping () -> Void
    ) async -> PasteOutcome {
        await writeToPasteboard(item, asPlainText: asPlainText)
        let targetApp = previousApplication
        hidePanel()

        guard pasteDirectly else {
            reactivateIfNeeded(targetApp)
            return .copiedOnly
        }

        guard Self.isAccessibilityTrusted(promptIfNeeded: false) else {
            reactivateIfNeeded(targetApp)
            return .copiedNeedsAccessibility
        }

        if IsSecureEventInputEnabled() {
            reactivateIfNeeded(targetApp)
            return .copiedSecureInputActive
        }

        await activateAndWait(targetApp)
        sendCleanCommandV()
        return .pastedDirectly
    }

    private func reactivateIfNeeded(_ app: NSRunningApplication?) {
        guard let app, !app.isTerminated else { return }
        app.activate()
    }

    private func activateAndWait(_ app: NSRunningApplication?) async {
        guard let app, !app.isTerminated else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
            return
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            final class WaitState: @unchecked Sendable {
                var resumed = false
                var observer: NSObjectProtocol?
            }
            let state = WaitState()

            let finish: @MainActor @Sendable () -> Void = {
                guard !state.resumed else { return }
                state.resumed = true
                if let observer = state.observer {
                    NSWorkspace.shared.notificationCenter.removeObserver(observer)
                    state.observer = nil
                }
                continuation.resume()
            }

            state.observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                if pid == app.processIdentifier {
                    Task { @MainActor in finish() }
                }
            }

            app.activate()

            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                finish()
            }
        }
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// Emits ⌘V via an isolated private event source with flags forced solely to `.maskCommand`.
    private func sendCleanCommandV() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let vKey = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
