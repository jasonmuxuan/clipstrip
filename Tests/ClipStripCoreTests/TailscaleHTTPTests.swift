@testable import ClipStripCore
import Foundation
import Testing

@Suite("Tailscale HTTP Parser & Auth Tests")
struct TailscaleHTTPTests {
    @Test("HTTPRequestParser handles fragmented TCP frames cleanly")
    func testFragmentedRequest() {
        var parser = HTTPRequestParser()
        let body = "{\"kind\":\"text\",\"plainText\":\"hello\"}"
        let chunk1 = Data("POST /push?mode=sync HTTP/1.1\r\nHost: 100.64.0.1\r\n".utf8)
        let chunk2 = Data("Content-Length: \(body.utf8.count)\r\n\r\n{\"kind\":\"text\"".utf8)
        let chunk3 = Data(",\"plainText\":\"hello\"}".utf8)

        #expect(parser.append(chunk1) == .incomplete)
        #expect(parser.append(chunk2) == .incomplete)

        let result = parser.append(chunk3)
        guard case .complete(let req) = result else {
            Issue.record("Expected complete request, got \(result)")
            return
        }
        #expect(req.method == "POST")
        #expect(req.path == "/push")
        #expect(req.queryItems["mode"] == "sync")
        #expect(String(data: req.body, encoding: .utf8) == body)
    }

    @Test("HTTPRequestParser rejects oversized payload and chunked encoding")
    func testHTTPSizeCapsAndChunkedRejection() {
        var oversized = HTTPRequestParser()
        let huge = Data("POST /push HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)
        #expect(oversized.append(huge) == .error(statusCode: 413, message: "Payload Too Large"))

        var chunked = HTTPRequestParser()
        let chunkedReq = Data("POST /push HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        #expect(chunked.append(chunkedReq) == .error(statusCode: 501, message: "Chunked Transfer-Encoding Not Supported"))

        var hugeHeader = HTTPRequestParser()
        let spamHeader = Data(repeating: 0x41, count: HTTPRequestParser.maxHeaderBytes + 64)
        #expect(hugeHeader.append(spamHeader) == .error(statusCode: 431, message: "Request Header Fields Too Large"))
    }

    @Test("Constant-time token comparison works reliably")
    func testConstantTimeEqual() {
        let token = TokenStore.generateRandomToken()
        #expect(token.count == 64)
        #expect(TokenStore.constantTimeEqual(token, token))
        #expect(!TokenStore.constantTimeEqual(token, token + "a"))
        #expect(!TokenStore.constantTimeEqual(token, String(repeating: "0", count: 64)))
        #expect(!TokenStore.constantTimeEqual("", ""))
    }

    @Test("TailscaleSyncPayload decodes minimal JSON omitting kind and createdAt")
    func testMinimalPayloadDecode() throws {
        let json = Data("{\"plainText\":\"hi from iphone\"}".utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(TailscaleSyncPayload.self, from: json)
        #expect(payload.kind == .text)
        #expect(payload.plainText == "hi from iphone")
    }

    @Test("TokenStore saves and loads local and peer tokens with 0600 permissions")
    func testTokenStorePersistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipstrip-token-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let custom = "shared-secret-token-1234567890"
        #expect(TokenStore.saveToken(custom, filename: "tailscale.token", in: dir))
        #expect(TokenStore.loadOrCreateToken(in: dir) == custom)

        #expect(TokenStore.saveToken("peer-token-9876543210", filename: "tailscale_peer.token", in: dir))
        #expect(TokenStore.loadPeerToken(in: dir) == "peer-token-9876543210")

        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("tailscale.token").path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }
}
