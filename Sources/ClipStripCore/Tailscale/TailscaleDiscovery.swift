import Darwin
import Foundation

public struct TailscalePeer: Identifiable, Equatable, Sendable {
    public let id: String
    public let hostName: String
    public let dnsName: String
    public let ipv4: String
    public let os: String
    public let isOnline: Bool
}

public struct TailscaleStatusSnapshot: Equatable, Sendable {
    public let isRunning: Bool
    public let localIPv4: String?
    public let interfaceName: String?
    public let selfDNSName: String?
    public let peers: [TailscalePeer]
    public let statusMessage: String

    public static let unavailable = TailscaleStatusSnapshot(
        isRunning: false,
        localIPv4: nil,
        interfaceName: nil,
        selfDNSName: nil,
        peers: [],
        statusMessage: "未检测到运行中的 Tailscale"
    )
}

/// Discovers Tailscale local CGNAT IPv4, matched utun interface, and online peers.
public enum TailscaleDiscovery {
    private static let cliCandidates = [
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    ]

    /// Returns true if the IPv4 string lies within Tailscale CGNAT range 100.64.0.0/10.
    public static func isTailscaleCGNATIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return false }
        let addr = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
        let network: UInt32 = (100 << 24) | (64 << 16) // 100.64.0.0
        let mask: UInt32 = 0xFFC0_0000 // /10
        return (addr & mask) == network
    }

    public static func isAllowedPeerHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isTailscaleCGNATIPv4(trimmed) {
            return true
        }
        return trimmed.hasSuffix(".ts.net") || trimmed.hasSuffix(".ts.net.")
    }

    public static func findCLIPath() -> String? {
        cliCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func probeStatus(timeoutSeconds: TimeInterval = 2.0) async -> TailscaleStatusSnapshot {
        guard let cliPath = findCLIPath() else {
            return TailscaleStatusSnapshot(
                isRunning: false,
                localIPv4: nil,
                interfaceName: nil,
                selfDNSName: nil,
                peers: [],
                statusMessage: "未安装 Tailscale CLI"
            )
        }

        let jsonData = await runCLIWithTimeout(
            executablePath: cliPath,
            arguments: ["status", "--json"],
            timeout: timeoutSeconds
        )

        guard let jsonData,
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return .unavailable
        }

        let backendState = root["BackendState"] as? String ?? ""
        guard backendState == "Running" else {
            return TailscaleStatusSnapshot(
                isRunning: false,
                localIPv4: nil,
                interfaceName: nil,
                selfDNSName: nil,
                peers: [],
                statusMessage: "Tailscale 状态: \(backendState.isEmpty ? "未连接" : backendState)"
            )
        }

        let selfNode = root["Self"] as? [String: Any]
        let selfIPs = (selfNode?["TailscaleIPs"] as? [String]) ?? []
        let localIP = selfIPs.first(where: { isTailscaleCGNATIPv4($0) })
        let dnsName = (selfNode?["DNSName"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "."))

        // Cross-check exact utun interface bound to this Tailscale IPv4 to avoid Clash/Surge Fake-IP utuns.
        let matchedIface = localIP.flatMap { interfaceName(forIPv4: $0) }

        var peers: [TailscalePeer] = []
        if let peerMap = root["Peer"] as? [String: [String: Any]] {
            for (key, info) in peerMap {
                let ips = (info["TailscaleIPs"] as? [String]) ?? []
                guard let ipv4 = ips.first(where: { isTailscaleCGNATIPv4($0) }) else { continue }
                let hostName = (info["HostName"] as? String) ?? ipv4
                let peerDNS = ((info["DNSName"] as? String) ?? "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let os = (info["OS"] as? String) ?? ""
                let online = (info["Online"] as? Bool) ?? false
                peers.append(TailscalePeer(
                    id: key,
                    hostName: hostName,
                    dnsName: peerDNS,
                    ipv4: ipv4,
                    os: os,
                    isOnline: online
                ))
            }
        }
        peers.sort {
            if $0.isOnline != $1.isOnline { return $0.isOnline && !$1.isOnline }
            return $0.hostName.localizedCaseInsensitiveCompare($1.hostName) == .orderedAscending
        }

        guard let localIP, let matchedIface else {
            return TailscaleStatusSnapshot(
                isRunning: false,
                localIPv4: localIP,
                interfaceName: nil,
                selfDNSName: dnsName,
                peers: peers,
                statusMessage: "未找到对应 Tailscale 虚拟网卡"
            )
        }

        return TailscaleStatusSnapshot(
            isRunning: true,
            localIPv4: localIP,
            interfaceName: matchedIface,
            selfDNSName: dnsName,
            peers: peers,
            statusMessage: "已就绪 (\(localIP) · \(matchedIface))"
        )
    }

    public static func interfaceName(forIPv4 targetIP: String) -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if rc == 0 {
                let ipBytes = hostBuffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:))
                let ip = String(decoding: ipBytes, as: UTF8.self)
                if ip == targetIP {
                    return String(cString: current.pointee.ifa_name)
                }
            }
        }
        return nil
    }

    private static func runCLIWithTimeout(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval
    ) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let outPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }

                let deadline = Date().addingTimeInterval(timeout)
                while process.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if process.isRunning {
                    process.terminate()
                    continuation.resume(returning: nil)
                    return
                }

                guard process.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: data)
            }
        }
    }
}
