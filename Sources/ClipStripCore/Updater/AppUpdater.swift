import CryptoKit
import Foundation

public struct UpdateManifest: Codable, Equatable, Sendable {
    public let version: String
    public let build: Int
    public let downloadURL: String
    public let sha256: String
    public let notes: String?
    public let publishedAt: String?

    public init(
        version: String,
        build: Int,
        downloadURL: String,
        sha256: String,
        notes: String? = nil,
        publishedAt: String? = nil
    ) {
        self.version = version
        self.build = build
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.notes = notes
        self.publishedAt = publishedAt
    }
}

public struct AppVersionInfo: Equatable, Sendable {
    public let version: String
    public let build: Int

    public init(version: String, build: Int) {
        self.version = version
        self.build = build
    }

    public static func current(bundle: Bundle = .main) -> AppVersionInfo {
        let ver = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.2"
        let buildStr = (bundle.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
        return AppVersionInfo(version: ver, build: Int(buildStr) ?? 2)
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: AppVersionInfo)
    case updateAvailable(manifest: UpdateManifest, current: AppVersionInfo)
}

public enum UpdateError: Error, LocalizedError, Equatable {
    case invalidManifestURL
    case insecureURL(String)
    case httpError(Int)
    case invalidDownloadURL
    case sha256Mismatch(expected: String, actual: String)
    case extractionFailed(String)
    case missingAppBundle
    case invalidBundleIdentifier(String?)
    case signatureVerificationFailed(String)
    case notRunningFromAppBundle
    case targetDirectoryNotWritable(String)
    case scriptLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidManifestURL:
            return "更新源地址无效"
        case .insecureURL(let url):
            return "为保证安全，仅允许 HTTPS（或本地/Tailscale 内网调试地址）：\(url)"
        case .httpError(let code):
            return "更新服务器返回 HTTP \(code)"
        case .invalidDownloadURL:
            return "安装包下载地址无效"
        case .sha256Mismatch:
            return "安装包 SHA256 校验失败，已中止更新"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .missingAppBundle:
            return "更新压缩包中未找到 ClipStrip.app"
        case .invalidBundleIdentifier(let actual):
            return "更新包 Bundle Identifier 不匹配（\(actual ?? "nil")）"
        case .signatureVerificationFailed(let detail):
            return "更新包代码签名校验失败：\(detail)"
        case .notRunningFromAppBundle:
            return "当前非 .app 正式包运行态，无法执行应用内替换"
        case .targetDirectoryNotWritable(let path):
            return "目标目录无写入权限：\(path)"
        case .scriptLaunchFailed(let detail):
            return "启动替换接力脚本失败：\(detail)"
        }
    }
}

/// Handles HTTPS update manifest checks, SHA256 + codesign verification, and atomic self-replacement.
public enum AppUpdater {
    public static let expectedBundleIdentifier = "com.clipstrip.app"
    public static let maxArchiveBytes = 100 * 1024 * 1024 // 100 MB safety cap

    /// Compares semantic dotted version strings numerically (e.g., "1.0.10" > "1.0.2").
    public static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftParts = lhs
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            .split(separator: ".")
            .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let rightParts = rhs
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            .split(separator: ".")
            .map { Int($0.prefix(while: \.isNumber)) ?? 0 }

        let maxCount = max(leftParts.count, rightParts.count)
        for i in 0..<maxCount {
            let l = i < leftParts.count ? leftParts[i] : 0
            let r = i < rightParts.count ? rightParts[i] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    public static func isNewer(manifest: UpdateManifest, than current: AppVersionInfo) -> Bool {
        let verCmp = compareSemanticVersions(manifest.version, current.version)
        if verCmp == .orderedDescending {
            return true
        }
        if verCmp == .orderedSame && manifest.build > current.build {
            return true
        }
        return false
    }

    /// Allows HTTPS universally; permits HTTP only for localhost or Tailscale CGNAT hosts.
    public static func validateTransportURL(_ urlString: String) throws -> URL {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            throw UpdateError.invalidManifestURL
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http" && (host == "127.0.0.1" || host == "localhost" || TailscaleDiscovery.isAllowedPeerHost(host)) {
            return url
        }
        throw UpdateError.insecureURL(trimmed)
    }

    public static func checkForUpdate(
        manifestURLString: String,
        current: AppVersionInfo = .current(),
        session: URLSession = .shared
    ) async throws -> UpdateCheckResult {
        let url = try validateTransportURL(manifestURLString)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("ClipStrip/\(current.version)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpError(-1)
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.httpError(http.statusCode)
        }

        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
        if isNewer(manifest: manifest, than: current) {
            return .updateAvailable(manifest: manifest, current: current)
        }
        return .upToDate(current: current)
    }

    /// Downloads, verifies SHA256, extracts via `ditto`, checks bundle ID + codesign, and returns staged `.app`.
    public static func downloadAndVerify(
        manifest: UpdateManifest,
        session: URLSession = .shared
    ) async throws -> (stagedRoot: URL, appURL: URL) {
        let downloadURL: URL
        do {
            downloadURL = try validateTransportURL(manifest.downloadURL)
        } catch {
            throw UpdateError.invalidDownloadURL
        }

        let cleanExpectedSHA = manifest.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanExpectedSHA.count == 64, cleanExpectedSHA.allSatisfy(\.isHexDigit) else {
            throw UpdateError.sha256Mismatch(expected: manifest.sha256, actual: "invalid-format")
        }

        var req = URLRequest(url: downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("ClipStrip-Updater", forHTTPHeaderField: "User-Agent")

        let (tempDownloadURL, response) = try await session.download(for: req)
        defer { try? FileManager.default.removeItem(at: tempDownloadURL) }

        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpError(-1)
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.httpError(http.statusCode)
        }

        let stageDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipStripUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

        do {
            let zipURL = stageDir.appendingPathComponent("ClipStrip.zip")
            try FileManager.default.moveItem(at: tempDownloadURL, to: zipURL)

            let actualSHA = try computeSHA256Hex(fileURL: zipURL)
            guard actualSHA == cleanExpectedSHA else {
                throw UpdateError.sha256Mismatch(expected: cleanExpectedSHA, actual: actualSHA)
            }

            let extractDir = stageDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

            let dittoRes = try await runProcess(
                "/usr/bin/ditto",
                arguments: ["-xk", "--sequesterRsrc", zipURL.path, extractDir.path]
            )
            guard dittoRes.status == 0 else {
                throw UpdateError.extractionFailed(dittoRes.stderr)
            }

            guard let appURL = findAppBundle(in: extractDir) else {
                throw UpdateError.missingAppBundle
            }
            let bundleID = Bundle(url: appURL)?.bundleIdentifier
            guard bundleID == expectedBundleIdentifier else {
                throw UpdateError.invalidBundleIdentifier(bundleID)
            }

            let codesignRes = try await runProcess(
                "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", appURL.path]
            )
            guard codesignRes.status == 0 else {
                throw UpdateError.signatureVerificationFailed(codesignRes.stderr)
            }

            return (stageDir, appURL)
        } catch {
            try? FileManager.default.removeItem(at: stageDir)
            throw error
        }
    }

    public static func canSelfReplaceCurrentBundle(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let path = bundleURL.path
        return bundleURL.pathExtension == "app"
            && !path.contains("/.build/")
            && FileManager.default.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path)
    }

    /// Spawns a detached shell helper to atomically swap the running `.app` after exit and relaunch it.
    public static func scheduleReplacementAndRelaunch(
        stagedRoot: URL,
        newAppURL: URL,
        targetAppURL: URL = Bundle.main.bundleURL,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) throws {
        guard targetAppURL.pathExtension == "app", !targetAppURL.path.contains("/.build/") else {
            throw UpdateError.notRunningFromAppBundle
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdateError.targetDirectoryNotWritable(parentDir.path)
        }

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipstrip-apply-update-\(UUID().uuidString).sh")
        let script = """
        #!/bin/sh
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        STAGE_DIR="$4"
        BACKUP_APP="${TARGET_APP}.backup.$$"

        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
          sleep 0.1
          i=$((i+1))
        done

        xattr -dr com.apple.quarantine "$NEW_APP" 2>/dev/null || true

        if [ -e "$TARGET_APP" ]; then
          if ! mv "$TARGET_APP" "$BACKUP_APP"; then
            rm -rf "$STAGE_DIR"
            rm -f "$0"
            exit 1
          fi
        fi

        if mv "$NEW_APP" "$TARGET_APP"; then
          rm -rf "$BACKUP_APP"
          open -n "$TARGET_APP"
        else
          if [ -e "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          open -n "$TARGET_APP"
        fi

        rm -rf "$STAGE_DIR"
        rm -f "$0"
        """

        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path, String(currentPID), newAppURL.path, targetAppURL.path, stagedRoot.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            throw UpdateError.scriptLaunchFailed(error.localizedDescription)
        }
    }

    public static func computeSHA256Hex(fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        guard data.count <= maxArchiveBytes else {
            throw UpdateError.extractionFailed("安装包超过 100 MB 安全上限")
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("ClipStrip.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return children.first { $0.pathExtension == "app" }
    }

    private static func runProcess(_ path: String, arguments: [String]) async throws -> (status: Int32, stderr: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let errPipe = Pipe()
                process.standardOutput = FileHandle.nullDevice
                process.standardError = errPipe
                do {
                    try process.run()
                    process.waitUntilExit()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(returning: (process.terminationStatus, errStr))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
