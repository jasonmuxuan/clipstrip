@testable import ClipStripCore
import Testing

@Suite("Color, Privacy Filter, and Tailscale Range Tests")
struct ColorAndFilterTests {
    @Test("ColorParser handles hex and rgb formats")
    func testColorParser() {
        let hex3 = ColorParser.parse("#abc")
        #expect(hex3?.canonicalHex == "#AABBCC")

        let hex6 = ColorParser.parse("  #1e293b ")
        #expect(hex6?.canonicalHex == "#1E293B")

        let rgb = ColorParser.parse("rgb(255, 0, 128)")
        #expect(rgb?.canonicalHex == "#FF0080")

        #expect(ColorParser.parse("hello #123") == nil)
        #expect(ColorParser.parse("#12345") == nil)
    }

    @Test("Privacy filter blocks concealed pasteboards, internal paste marker, and excluded apps")
    func testPrivacyFilter() {
        #expect(ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypeStrings: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            sourceBundleID: "com.apple.Notes",
            excludedBundleIDs: AppSettings.defaultExcludedBundleIDs,
            ignoreRemoteClipboard: false
        ))

        #expect(ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypeStrings: ["public.utf8-plain-text", PasteService.internalMarkerType.rawValue],
            sourceBundleID: "com.apple.Safari",
            excludedBundleIDs: [],
            ignoreRemoteClipboard: false
        ))

        #expect(ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypeStrings: ["public.utf8-plain-text"],
            sourceBundleID: "com.1password.1password",
            excludedBundleIDs: AppSettings.defaultExcludedBundleIDs,
            ignoreRemoteClipboard: false
        ))

        #expect(!ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypeStrings: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Safari",
            excludedBundleIDs: AppSettings.defaultExcludedBundleIDs,
            ignoreRemoteClipboard: false
        ))
    }

    @Test("Tailscale CGNAT 100.64.0.0/10 validation boundaries")
    func testTailscaleCGNATBoundaries() {
        #expect(TailscaleDiscovery.isTailscaleCGNATIPv4("100.64.0.1"))
        #expect(TailscaleDiscovery.isTailscaleCGNATIPv4("100.127.255.254"))
        #expect(!TailscaleDiscovery.isTailscaleCGNATIPv4("100.63.255.254"))
        #expect(!TailscaleDiscovery.isTailscaleCGNATIPv4("100.128.0.1"))
        #expect(!TailscaleDiscovery.isTailscaleCGNATIPv4("192.168.1.10"))

        #expect(TailscaleDiscovery.isAllowedPeerHost("mac-mini.tailf32998.ts.net"))
        #expect(!TailscaleDiscovery.isAllowedPeerHost("evil.example.com"))
    }
}
