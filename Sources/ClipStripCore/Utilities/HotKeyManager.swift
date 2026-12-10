import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

public enum HotKeyStatus: Equatable, Sendable {
    case active(displayString: String)
    case failed(OSStatus, displayString: String)
    case unregistered
}

/// Manages global Carbon hotkey registration safely under Swift 6 concurrency.
@MainActor
public final class HotKeyManager {
    private static let signature: OSType = 0x4353_5452 // "CSTR"
    private static let hotKeyIDValue: UInt32 = 1

    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    private var lastTriggerTime: Date = .distantPast
    public private(set) var status: HotKeyStatus = .unregistered
    public var onTrigger: (() -> Void)?

    public init() {}

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    @discardableResult
    public func register(keyCode: UInt32, modifiers: UInt32) -> HotKeyStatus {
        unregister()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.handlePressed()
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &handler
        )

        let display = Self.formatShortcut(keyCode: keyCode, modifiers: modifiers)
        guard installStatus == noErr else {
            status = .failed(installStatus, displayString: display)
            return status
        }
        eventHandlerRef = handler

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        var ref: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard regStatus == noErr, let ref else {
            if let handler {
                RemoveEventHandler(handler)
                eventHandlerRef = nil
            }
            status = .failed(regStatus, displayString: display)
            return status
        }

        hotKeyRef = ref
        status = .active(displayString: display)
        return status
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        status = .unregistered
    }

    private func handlePressed() {
        let now = Date()
        guard now.timeIntervalSince(lastTriggerTime) >= 0.15 else { return }
        lastTriggerTime = now
        onTrigger?()
    }

    public static func formatShortcut(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts = ""
        if (modifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += keyName(for: keyCode)
        return parts
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    private static func keyName(for code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_Space: return "Space"
        case kVK_ANSI_Grave: return "`"
        default: return "#\(code)"
        }
    }
}

public enum LaunchAtLoginManager {
    public static var canRegisterAppBundle: Bool {
        let path = Bundle.main.bundleURL.path
        return Bundle.main.bundleURL.pathExtension == "app"
            && !path.contains("/.build/")
            && !path.hasPrefix("/tmp/")
            && !path.hasPrefix("/private/tmp/")
    }

    public static func setEnabled(_ enabled: Bool) -> Result<Void, Error> {
        guard canRegisterAppBundle else {
            return .failure(NSError(
                domain: "ClipStrip",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "仅在正式 .app 包中支持配置开机自启"]
            ))
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
