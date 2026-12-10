import Carbon.HIToolbox
import Foundation

/// User preferences persisted in UserDefaults (excluding sensitive Tailscale auth tokens).
public struct AppSettings: Codable, Equatable, Sendable {
    public var retentionDays: Int
    public var maxBlobBytes: Int
    public var pasteDirectlyIntoActiveApp: Bool
    public var pasteAsPlainTextByDefault: Bool
    public var launchAtLogin: Bool
    public var hotKeyCode: UInt32
    public var hotKeyModifiers: UInt32
    public var excludedBundleIDs: [String]
    public var ignoreRemoteClipboard: Bool
    public var tailscaleEnabled: Bool
    public var tailscalePort: UInt16
    public var tailscalePeerAddress: String
    public var updateManifestURL: String
    public var autoCheckUpdates: Bool

    public static let defaultUpdateManifestURL = "https://github.com/jasonmuxuan/clipstrip/releases/latest/download/manifest.json"

    public static let defaultExcludedBundleIDs: [String] = [
        "com.agilebits.onepassword7",
        "com.1password.1password",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.lastpass.LastPass",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane"
    ]

    public static let `default` = AppSettings(
        retentionDays: 7,
        maxBlobBytes: 20 * 1024 * 1024, // 20 MB cap per image/rich blob
        pasteDirectlyIntoActiveApp: true,
        pasteAsPlainTextByDefault: false,
        launchAtLogin: false,
        hotKeyCode: UInt32(kVK_ANSI_V),
        hotKeyModifiers: UInt32(cmdKey | shiftKey),
        excludedBundleIDs: defaultExcludedBundleIDs,
        ignoreRemoteClipboard: false,
        tailscaleEnabled: false,
        tailscalePort: 9477,
        tailscalePeerAddress: "",
        updateManifestURL: defaultUpdateManifestURL,
        autoCheckUpdates: true
    )

    public init(
        retentionDays: Int = 7,
        maxBlobBytes: Int = 20 * 1024 * 1024,
        pasteDirectlyIntoActiveApp: Bool = true,
        pasteAsPlainTextByDefault: Bool = false,
        launchAtLogin: Bool = false,
        hotKeyCode: UInt32 = UInt32(kVK_ANSI_V),
        hotKeyModifiers: UInt32 = UInt32(cmdKey | shiftKey),
        excludedBundleIDs: [String] = AppSettings.defaultExcludedBundleIDs,
        ignoreRemoteClipboard: Bool = false,
        tailscaleEnabled: Bool = false,
        tailscalePort: UInt16 = 9477,
        tailscalePeerAddress: String = "",
        updateManifestURL: String = AppSettings.defaultUpdateManifestURL,
        autoCheckUpdates: Bool = true
    ) {
        self.retentionDays = max(1, retentionDays)
        self.maxBlobBytes = max(1024 * 1024, maxBlobBytes)
        self.pasteDirectlyIntoActiveApp = pasteDirectlyIntoActiveApp
        self.pasteAsPlainTextByDefault = pasteAsPlainTextByDefault
        self.launchAtLogin = launchAtLogin
        self.hotKeyCode = hotKeyCode
        self.hotKeyModifiers = hotKeyModifiers
        self.excludedBundleIDs = excludedBundleIDs
        self.ignoreRemoteClipboard = ignoreRemoteClipboard
        self.tailscaleEnabled = tailscaleEnabled
        self.tailscalePort = tailscalePort
        self.tailscalePeerAddress = tailscalePeerAddress
        self.updateManifestURL = updateManifestURL
        self.autoCheckUpdates = autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.default
        self.retentionDays = max(1, try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? d.retentionDays)
        self.maxBlobBytes = max(1024 * 1024, try c.decodeIfPresent(Int.self, forKey: .maxBlobBytes) ?? d.maxBlobBytes)
        self.pasteDirectlyIntoActiveApp = try c.decodeIfPresent(Bool.self, forKey: .pasteDirectlyIntoActiveApp) ?? d.pasteDirectlyIntoActiveApp
        self.pasteAsPlainTextByDefault = try c.decodeIfPresent(Bool.self, forKey: .pasteAsPlainTextByDefault) ?? d.pasteAsPlainTextByDefault
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        self.hotKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyCode) ?? d.hotKeyCode
        self.hotKeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .hotKeyModifiers) ?? d.hotKeyModifiers
        self.excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? d.excludedBundleIDs
        self.ignoreRemoteClipboard = try c.decodeIfPresent(Bool.self, forKey: .ignoreRemoteClipboard) ?? d.ignoreRemoteClipboard
        self.tailscaleEnabled = try c.decodeIfPresent(Bool.self, forKey: .tailscaleEnabled) ?? d.tailscaleEnabled
        self.tailscalePort = try c.decodeIfPresent(UInt16.self, forKey: .tailscalePort) ?? d.tailscalePort
        self.tailscalePeerAddress = try c.decodeIfPresent(String.self, forKey: .tailscalePeerAddress) ?? d.tailscalePeerAddress
        self.updateManifestURL = try c.decodeIfPresent(String.self, forKey: .updateManifestURL) ?? d.updateManifestURL
        self.autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? d.autoCheckUpdates
    }

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: "ClipStrip.AppSettings"),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: "ClipStrip.AppSettings")
        }
    }
}
