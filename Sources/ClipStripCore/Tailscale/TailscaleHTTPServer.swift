import Foundation
import Network

public struct ParsedHTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let queryItems: [String: String]
    public let headers: [String: String]
    public let body: Data
}

public enum HTTPParseResult: Equatable, Sendable {
    case incomplete
    case complete(ParsedHTTPRequest)
    case error(statusCode: Int, message: String)
}

/// Hardened streaming HTTP/1.1 parser with strict header/body caps and chunked rejection.
public struct HTTPRequestParser: Sendable {
    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 2 * 1024 * 1024

    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> HTTPParseResult {
        buffer.append(data)

        let delimiter = Data("\r\n\r\n".utf8)
        guard let headerRange = buffer.range(of: delimiter) else {
            if buffer.count > Self.maxHeaderBytes {
                return .error(statusCode: 431, message: "Request Header Fields Too Large")
            }
            return .incomplete
        }

        if headerRange.lowerBound > Self.maxHeaderBytes {
            return .error(statusCode: 431, message: "Request Header Fields Too Large")
        }

        let headerData = buffer[..<headerRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .error(statusCode: 400, message: "Invalid Header Encoding")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .error(statusCode: 400, message: "Missing Request Line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .error(statusCode: 400, message: "Malformed Request Line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .error(statusCode: 400, message: "Malformed Header")
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        if let transferEncoding = headers["transfer-encoding"],
           transferEncoding.lowercased().contains("chunked") {
            return .error(statusCode: 501, message: "Chunked Transfer-Encoding Not Supported")
        }

        let contentLength: Int
        if let lengthStr = headers["content-length"] {
            guard let parsed = Int(lengthStr), parsed >= 0 else {
                return .error(statusCode: 400, message: "Invalid Content-Length")
            }
            if parsed > Self.maxBodyBytes {
                return .error(statusCode: 413, message: "Payload Too Large")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = headerRange.upperBound
        let availableBodyBytes = buffer.count - bodyStart
        guard availableBodyBytes >= contentLength else {
            return .incomplete
        }

        let body = Data(buffer[bodyStart..<(bodyStart + contentLength)])
        let components = URLComponents(string: rawTarget)
        let path = components?.path ?? rawTarget
        var queryItems: [String: String] = [:]
        for q in components?.queryItems ?? [] {
            queryItems[q.name] = q.value ?? ""
        }

        return .complete(ParsedHTTPRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: body
        ))
    }
}

public struct TailscaleSyncPayload: Codable, Sendable, Equatable {
    public let kind: ClipKind
    public let plainText: String?
    public let colorHex: String?
    public let imageBase64: String?
    public let sourceDevice: String?
    public let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case kind, plainText, colorHex, imageBase64, sourceDevice, createdAt
    }

    public init(
        kind: ClipKind,
        plainText: String? = nil,
        colorHex: String? = nil,
        imageBase64: String? = nil,
        sourceDevice: String? = nil,
        createdAt: Date = Date()
    ) {
        self.kind = kind
        self.plainText = plainText
        self.colorHex = colorHex
        self.imageBase64 = imageBase64
        self.sourceDevice = sourceDevice
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decodeIfPresent(ClipKind.self, forKey: .kind) ?? .text
        self.plainText = try container.decodeIfPresent(String.self, forKey: .plainText)
        self.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        self.imageBase64 = try container.decodeIfPresent(String.self, forKey: .imageBase64)
        self.sourceDevice = try container.decodeIfPresent(String.self, forKey: .sourceDevice)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public enum TailscaleServerError: Error, LocalizedError {
    case tailscaleUnavailable(String)
    case listenerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .tailscaleUnavailable(let msg): return msg
        case .listenerFailed(let msg): return "监听启动失败: \(msg)"
        }
    }
}

/// HTTP/1.1 server strictly bound to the verified Tailscale NWInterface (`100.64.0.0/10` only).
public final class TailscaleHTTPServer: @unchecked Sendable {
    private let database: ClipboardDatabase
    private let tokenProvider: @Sendable () -> String
    public var onClipReceived: (@Sendable (TailscaleSyncPayload) async -> Void)?

    private let queue = DispatchQueue(label: "com.clipstrip.tailscale.server")
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var activeConnections: Set<ObjectIdentifier> = []
    private let maxConcurrentConnections = 16
    private var configuredPort: UInt16 = 9477
    private var currentInterfaceName: String?

    public private(set) var boundAddressDescription: String?

    public init(
        database: ClipboardDatabase,
        tokenProvider: @escaping @Sendable () -> String,
        onClipReceived: (@Sendable (TailscaleSyncPayload) async -> Void)? = nil
    ) {
        self.database = database
        self.tokenProvider = tokenProvider
        self.onClipReceived = onClipReceived
    }

    public func start(port: UInt16) async throws -> String {
        stop()
        configuredPort = port

        let status = await TailscaleDiscovery.probeStatus()
        guard status.isRunning,
              let localIP = status.localIPv4,
              let ifaceName = status.interfaceName else {
            throw TailscaleServerError.tailscaleUnavailable(status.statusMessage)
        }

        let nwInterface = try await resolveNWInterface(named: ifaceName)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw TailscaleServerError.listenerFailed("无效端口 \(port)")
        }

        let parameters = NWParameters.tcp
        parameters.requiredInterface = nwInterface
        parameters.prohibitExpensivePaths = false
        parameters.allowLocalEndpointReuse = true

        let newListener = try NWListener(using: parameters, on: nwPort)
        currentInterfaceName = ifaceName

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class StartState: @unchecked Sendable {
                var resumed = false
            }
            let state = StartState()
            newListener.stateUpdateHandler = { [weak self] listenerState in
                switch listenerState {
                case .ready:
                    if !state.resumed {
                        state.resumed = true
                        self?.boundAddressDescription = "http://\(localIP):\(port)"
                        continuation.resume()
                    }
                case .failed(let error):
                    if !state.resumed {
                        state.resumed = true
                        continuation.resume(throwing: TailscaleServerError.listenerFailed(error.localizedDescription))
                    } else {
                        self?.stop()
                    }
                case .cancelled:
                    if !state.resumed {
                        state.resumed = true
                        continuation.resume(throwing: TailscaleServerError.listenerFailed("监听已取消"))
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleIncomingConnection(conn)
            }
            newListener.start(queue: queue)
            self.listener = newListener
        }

        startPathWatch(expectedInterfaceName: ifaceName)
        return "http://\(localIP):\(port)"
    }

    public func stop() {
        queue.sync {
            pathMonitor?.cancel()
            pathMonitor = nil
            listener?.cancel()
            listener = nil
            currentInterfaceName = nil
            boundAddressDescription = nil
        }
    }

    private func resolveNWInterface(named targetName: String) async throws -> NWInterface {
        try await withCheckedThrowingContinuation { continuation in
            final class ResolveState: @unchecked Sendable {
                var resumed = false
            }
            let state = ResolveState()
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                guard !state.resumed else { return }
                if let iface = path.availableInterfaces.first(where: { $0.name == targetName }) {
                    state.resumed = true
                    monitor.cancel()
                    continuation.resume(returning: iface)
                }
            }
            monitor.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 2.0) {
                guard !state.resumed else { return }
                state.resumed = true
                monitor.cancel()
                continuation.resume(throwing: TailscaleServerError.tailscaleUnavailable(
                    "未能在 Network.framework 中匹配网卡 \(targetName)"
                ))
            }
        }
    }

    private func startPathWatch(expectedInterfaceName: String) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let stillPresent = path.availableInterfaces.contains(where: { $0.name == expectedInterfaceName })
            if !stillPresent {
                self?.listener?.cancel()
                self?.listener = nil
                self?.boundAddressDescription = nil
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    private func handleIncomingConnection(_ conn: NWConnection) {
        if activeConnections.count >= maxConcurrentConnections {
            conn.cancel()
            return
        }
        if !isEndpointInTailscaleRange(conn.endpoint) {
            conn.cancel()
            return
        }

        final class ConnectionState: @unchecked Sendable {
            var parser = HTTPRequestParser()
            var completed = false
        }

        let connID = ObjectIdentifier(conn)
        activeConnections.insert(connID)
        let connState = ConnectionState()

        let cleanup: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.activeConnections.remove(connID)
            }
        }

        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                if let remote = conn.currentPath?.remoteEndpoint,
                   self?.isEndpointInTailscaleRange(remote) == false {
                    connState.completed = true
                    conn.cancel()
                    cleanup()
                }
            } else if case .failed = state {
                cleanup()
            } else if case .cancelled = state {
                cleanup()
            }
        }

        queue.asyncAfter(deadline: .now() + 5.0) {
            if !connState.completed {
                connState.completed = true
                conn.cancel()
                cleanup()
            }
        }

        @Sendable func receiveNext() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self, !connState.completed else { return }
                if let data, !data.isEmpty {
                    switch connState.parser.append(data) {
                    case .incomplete:
                        if isComplete {
                            connState.completed = true
                            self.sendResponse(conn: conn, status: 400, json: ["error": "Incomplete request"], cleanup: cleanup)
                        } else {
                            receiveNext()
                        }
                    case .error(let statusCode, let message):
                        connState.completed = true
                        self.sendResponse(conn: conn, status: statusCode, json: ["error": message], cleanup: cleanup)
                    case .complete(let request):
                        connState.completed = true
                        Task {
                            await self.routeRequest(request, conn: conn, cleanup: cleanup)
                        }
                    }
                } else if error != nil || isComplete {
                    connState.completed = true
                    conn.cancel()
                    cleanup()
                }
            }
        }

        conn.start(queue: queue)
        receiveNext()
    }

    private func isEndpointInTailscaleRange(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        let rawHost: String
        switch host {
        case .ipv4(let ipv4):
            rawHost = ipv4.debugDescription.components(separatedBy: "%").first ?? ipv4.debugDescription
        case .name(let name, _):
            rawHost = name
        default:
            return false
        }
        return TailscaleDiscovery.isTailscaleCGNATIPv4(rawHost)
    }

    private func routeRequest(
        _ request: ParsedHTTPRequest,
        conn: NWConnection,
        cleanup: @escaping @Sendable () -> Void
    ) async {
        let authHeader = request.headers["authorization"] ?? ""
        let prefix = "Bearer "
        let expectedToken = tokenProvider()

        if request.method == "GET" && request.path == "/health" {
            sendResponse(conn: conn, status: 200, json: ["status": "ok", "app": "ClipStrip"], cleanup: cleanup)
            return
        }

        guard authHeader.hasPrefix(prefix) else {
            sendResponse(conn: conn, status: 401, json: ["error": "Unauthorized"], cleanup: cleanup)
            return
        }
        let providedToken = String(authHeader.dropFirst(prefix.count))
        guard TokenStore.constantTimeEqual(providedToken, expectedToken) else {
            sendResponse(conn: conn, status: 401, json: ["error": "Invalid Token"], cleanup: cleanup)
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/clips"):
            let sinceEpoch = Double(request.queryItems["since"] ?? "") ?? 0
            let limit = min(100, max(1, Int(request.queryItems["limit"] ?? "25") ?? 25))
            let sinceDate = Date(timeIntervalSince1970: sinceEpoch)
            do {
                let items = try await database.fetchClipsModifiedSince(sinceDate, limit: limit)
                var payloads: [TailscaleSyncPayload] = []
                for item in items where item.kind != .file {
                    var imgB64: String?
                    if item.kind == .image, let blob = item.blobFilename,
                       let data = await database.loadBlobData(filename: blob),
                       data.count <= 1_024 * 1024 {
                        imgB64 = data.base64EncodedString()
                    }
                    payloads.append(TailscaleSyncPayload(
                        kind: item.kind,
                        plainText: item.plainText,
                        colorHex: item.colorHex,
                        imageBase64: imgB64,
                        sourceDevice: Host.current().localizedName,
                        createdAt: item.createdAt
                    ))
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let body = try encoder.encode(["clips": payloads])
                sendRawJSONResponse(conn: conn, status: 200, body: body, cleanup: cleanup)
            } catch {
                sendResponse(conn: conn, status: 500, json: ["error": "Database error"], cleanup: cleanup)
            }

        case ("POST", "/push"):
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let payload = try decoder.decode(TailscaleSyncPayload.self, from: request.body)
                guard payload.kind != .file else {
                    sendResponse(conn: conn, status: 400, json: ["error": "File type push unsupported"], cleanup: cleanup)
                    return
                }
                await onClipReceived?(payload)
                sendResponse(conn: conn, status: 200, json: ["status": "accepted"], cleanup: cleanup)
            } catch {
                sendResponse(conn: conn, status: 400, json: ["error": "Invalid JSON payload"], cleanup: cleanup)
            }

        default:
            sendResponse(conn: conn, status: 404, json: ["error": "Not Found"], cleanup: cleanup)
        }
    }

    private func sendResponse(
        conn: NWConnection,
        status: Int,
        json: [String: String],
        cleanup: @escaping @Sendable () -> Void
    ) {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        sendRawJSONResponse(conn: conn, status: status, body: data, cleanup: cleanup)
    }

    private func sendRawJSONResponse(
        conn: NWConnection,
        status: Int,
        body: Data,
        cleanup: @escaping @Sendable () -> Void
    ) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 413: reason = "Payload Too Large"
        case 431: reason = "Request Header Fields Too Large"
        case 501: reason = "Not Implemented"
        default: reason = "Internal Server Error"
        }

        let header = """
        HTTP/1.1 \(status) \(reason)\r
        Content-Type: application/json; charset=utf-8\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \r\n
        """
        var packet = Data(header.utf8)
        packet.append(body)

        conn.send(content: packet, completion: .contentProcessed { _ in
            conn.cancel()
            cleanup()
        })
    }
}
