import Foundation

public enum TailscaleClientError: Error, LocalizedError {
    case invalidPeerHost
    case invalidResponse(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidPeerHost:
            return "对端地址必须是 Tailscale 100.64.0.0/10 IP 或 *.ts.net 域名"
        case .invalidResponse(let code):
            return "对端返回异常状态码: HTTP \(code)"
        }
    }
}

public enum TailscaleSyncClient {
    public static func pushClip(
        _ item: ClipItem,
        database: ClipboardDatabase,
        peerHost: String,
        port: UInt16,
        token: String
    ) async throws {
        let cleanHost = peerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TailscaleDiscovery.isAllowedPeerHost(cleanHost) else {
            throw TailscaleClientError.invalidPeerHost
        }
        guard let url = URL(string: "http://\(cleanHost):\(port)/push") else {
            throw TailscaleClientError.invalidPeerHost
        }

        var imageB64: String?
        if item.kind == .image, let blob = item.blobFilename,
           let data = await database.loadBlobData(filename: blob),
           data.count <= 1_500_000 {
            imageB64 = data.base64EncodedString()
        }

        let payload = TailscaleSyncPayload(
            kind: item.kind,
            plainText: item.plainText,
            colorHex: item.colorHex,
            imageBase64: imageB64,
            sourceDevice: Host.current().localizedName,
            createdAt: item.createdAt
        )

        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        req.httpBody = try encoder.encode(payload)

        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw TailscaleClientError.invalidResponse(-1)
        }
        guard (200...299).contains(http.statusCode) else {
            throw TailscaleClientError.invalidResponse(http.statusCode)
        }
    }

    public static func pullRecentClips(
        peerHost: String,
        port: UInt16,
        token: String,
        since: Date = Date().addingTimeInterval(-3600)
    ) async throws -> [TailscaleSyncPayload] {
        let cleanHost = peerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TailscaleDiscovery.isAllowedPeerHost(cleanHost) else {
            throw TailscaleClientError.invalidPeerHost
        }
        let sinceEpoch = Int(since.timeIntervalSince1970)
        guard let url = URL(string: "http://\(cleanHost):\(port)/clips?since=\(sinceEpoch)&limit=30") else {
            throw TailscaleClientError.invalidPeerHost
        }

        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw TailscaleClientError.invalidResponse(-1)
        }
        guard (200...299).contains(http.statusCode) else {
            throw TailscaleClientError.invalidResponse(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([String: [TailscaleSyncPayload]].self, from: data)
        return decoded["clips"] ?? []
    }
}
