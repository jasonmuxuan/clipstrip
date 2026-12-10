import CryptoKit
import Foundation
import Security

/// Stores the Tailscale Bearer token with 0600 permissions and provides constant-time verification.
public enum TokenStore {
    public static let minimumTokenLength = 16

    public static func loadOrCreateToken(in directory: URL = ClipboardDatabase.defaultBaseDirectory()) -> String {
        let tokenURL = directory.appendingPathComponent("tailscale.token", isDirectory: false)
        if let existing = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= minimumTokenLength {
            return existing
        }

        let token = generateRandomToken()
        saveToken(token, filename: "tailscale.token", in: directory)
        return token
    }

    public static func regenerateToken(in directory: URL = ClipboardDatabase.defaultBaseDirectory()) -> String {
        let token = generateRandomToken()
        saveToken(token, filename: "tailscale.token", in: directory)
        return token
    }

    @discardableResult
    public static func saveToken(
        _ token: String,
        filename: String = "tailscale.token",
        in directory: URL = ClipboardDatabase.defaultBaseDirectory()
    ) -> Bool {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenURL = directory.appendingPathComponent(filename, isDirectory: false)
        if clean.isEmpty {
            try? FileManager.default.removeItem(at: tokenURL)
            return true
        }
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        do {
            try Data(clean.utf8).write(to: tokenURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: tokenURL.path)
            return true
        } catch {
            return false
        }
    }

    public static func loadPeerToken(in directory: URL = ClipboardDatabase.defaultBaseDirectory()) -> String {
        let tokenURL = directory.appendingPathComponent("tailscale_peer.token", isDirectory: false)
        return (try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
    }

    public static func generateRandomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison to avoid timing side-channels on Bearer tokens.
    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}
