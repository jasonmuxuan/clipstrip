@testable import ClipStripCore
import CryptoKit
import Foundation
import Testing

@Suite("AppUpdater & Settings Migration Tests")
struct AppUpdaterTests {
    @Test("Semantic version and build comparisons handle multi-digit versions")
    func testVersionAndBuildComparison() {
        #expect(AppUpdater.compareSemanticVersions("1.0.10", "1.0.2") == .orderedDescending)
        #expect(AppUpdater.compareSemanticVersions("v1.1.0", "1.0.9") == .orderedDescending)
        #expect(AppUpdater.compareSemanticVersions("1.0.2", "1.0.2") == .orderedSame)

        let current = AppVersionInfo(version: "1.0.2", build: 2)
        let sameVerHigherBuild = UpdateManifest(
            version: "1.0.2",
            build: 3,
            downloadURL: "https://github.com/jasonmuxuan/clipstrip/releases/download/v1.0.2/ClipStrip.zip",
            sha256: String(repeating: "a", count: 64)
        )
        let olderVer = UpdateManifest(
            version: "1.0.1",
            build: 99,
            downloadURL: "https://github.com/jasonmuxuan/clipstrip/releases/download/v1.0.1/ClipStrip.zip",
            sha256: String(repeating: "a", count: 64)
        )
        let newerVer = UpdateManifest(
            version: "1.0.10",
            build: 1,
            downloadURL: "https://github.com/jasonmuxuan/clipstrip/releases/download/v1.0.10/ClipStrip.zip",
            sha256: String(repeating: "a", count: 64)
        )

        #expect(AppUpdater.isNewer(manifest: sameVerHigherBuild, than: current))
        #expect(!AppUpdater.isNewer(manifest: olderVer, than: current))
        #expect(AppUpdater.isNewer(manifest: newerVer, than: current))
    }

    @Test("Transport URL validation enforces HTTPS for public hosts")
    func testTransportValidation() throws {
        let httpsURL = try AppUpdater.validateTransportURL("https://github.com/jasonmuxuan/clipstrip/releases/latest/download/manifest.json")
        #expect(httpsURL.scheme == "https")

        let tailscaleURL = try AppUpdater.validateTransportURL("http://100.64.0.10:9477/update/manifest.json")
        #expect(tailscaleURL.host == "100.64.0.10")

        #expect(throws: UpdateError.self) {
            try AppUpdater.validateTransportURL("http://example.com/manifest.json")
        }
        #expect(throws: UpdateError.self) {
            try AppUpdater.validateTransportURL("file:///tmp/manifest.json")
        }
    }

    @Test("Legacy AppSettings JSON without update fields preserves user preferences")
    func testLegacySettingsDecoding() throws {
        let legacyJSON = """
        {
          "retentionDays": 14,
          "maxBlobBytes": 10485760,
          "pasteDirectlyIntoActiveApp": false,
          "pasteAsPlainTextByDefault": true,
          "launchAtLogin": false,
          "hotKeyCode": 9,
          "hotKeyModifiers": 768,
          "excludedBundleIDs": ["com.1password.1password"],
          "ignoreRemoteClipboard": true,
          "tailscaleEnabled": true,
          "tailscalePort": 9477,
          "tailscalePeerAddress": "100.64.1.2"
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.retentionDays == 14)
        #expect(decoded.tailscaleEnabled == true)
        #expect(decoded.tailscalePeerAddress == "100.64.1.2")
        #expect(decoded.updateManifestURL == AppSettings.defaultUpdateManifestURL)
        #expect(decoded.autoCheckUpdates == true)
    }

    @Test("computeSHA256Hex computes exact SHA256 digest")
    func testSHA256FileDigest() throws {
        let payload = Data("clipstrip-update-payload".utf8)
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("clipstrip-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try payload.write(to: fileURL)

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let digest = try AppUpdater.computeSHA256Hex(fileURL: fileURL)
        #expect(digest == expected)
    }
}
