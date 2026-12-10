import CryptoKit
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case blobWriteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite 打开失败: \(msg)"
        case .prepareFailed(let msg): return "SQLite 语句准备失败: \(msg)"
        case .stepFailed(let msg): return "SQLite 执行失败: \(msg)"
        case .blobWriteFailed(let msg): return "Blob 写入失败: \(msg)"
        }
    }
}

public struct DatabaseStats: Sendable, Equatable {
    public let totalClips: Int
    public let pinnedClips: Int
    public let blobCount: Int

    public init(totalClips: Int, pinnedClips: Int, blobCount: Int) {
        self.totalClips = totalClips
        self.pinnedClips = pinnedClips
        self.blobCount = blobCount
    }
}

/// Serialized local SQLite3 + SHA256 blob storage with 7-day rolling retention.
public actor ClipboardDatabase {
    public nonisolated let baseDirectory: URL
    public nonisolated let databaseURL: URL
    public nonisolated let blobsDirectory: URL

    nonisolated(unsafe) private var db: OpaquePointer?

    public static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("ClipStrip", isDirectory: true)
    }

    public init(baseDirectory: URL = ClipboardDatabase.defaultBaseDirectory()) throws {
        self.baseDirectory = baseDirectory
        self.databaseURL = baseDirectory.appendingPathComponent("clipstrip.sqlite", isDirectory: false)
        self.blobsDirectory = baseDirectory.appendingPathComponent("blobs", isDirectory: true)

        try Self.prepareSecureDirectory(at: baseDirectory, excludeFromBackup: true)
        try Self.prepareSecureDirectory(at: blobsDirectory, excludeFromBackup: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(msg)
        }

        Self.restrictPermissions(at: databaseURL, mode: 0o600)
        do {
            try Self.execute("PRAGMA journal_mode = WAL;", on: handle)
            try Self.execute("PRAGMA synchronous = NORMAL;", on: handle)
            try Self.execute("PRAGMA busy_timeout = 5000;", on: handle)
            try Self.execute("PRAGMA foreign_keys = ON;", on: handle)
            Self.restrictSidecarPermissions(databaseURL: databaseURL)

            try Self.migrateSchema(on: handle)
            try Self.seedDefaultPinboardIfNeeded(on: handle)
        } catch {
            if let handle { sqlite3_close(handle) }
            throw error
        }
        self.db = handle
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    // MARK: - Schema & Security

    private static func prepareSecureDirectory(at url: URL, excludeFromBackup: Bool) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: url.path)
        }

        if excludeFromBackup {
            var mutableURL = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
        }
    }

    private static func restrictPermissions(at url: URL, mode: Int16) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: mode)],
            ofItemAtPath: url.path
        )
    }

    private static func restrictSidecarPermissions(databaseURL: URL) {
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: sidecar.path) {
                restrictPermissions(at: sidecar, mode: 0o600)
            }
        }
    }

    private static func migrateSchema(on db: OpaquePointer?) throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS pinboards (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            color_hex TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS clips (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            plain_text TEXT,
            rtf_data BLOB,
            html_text TEXT,
            file_paths_json TEXT NOT NULL DEFAULT '[]',
            color_hex TEXT,
            blob_filename TEXT,
            image_width INTEGER,
            image_height INTEGER,
            byte_size INTEGER NOT NULL DEFAULT 0,
            source_app_name TEXT,
            source_bundle_id TEXT,
            created_at REAL NOT NULL,
            pinboard_id TEXT REFERENCES pinboards(id) ON DELETE SET NULL,
            custom_title TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_clips_created_at ON clips(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_hash_pin ON clips(content_hash, pinboard_id);
        CREATE INDEX IF NOT EXISTS idx_clips_kind ON clips(kind);
        CREATE INDEX IF NOT EXISTS idx_clips_blob ON clips(blob_filename);
        """, on: db)
    }

    private static func seedDefaultPinboardIfNeeded(on db: OpaquePointer?) throws {
        let stmt = try prepare("SELECT COUNT(*) FROM pinboards;", on: db)
        defer { sqlite3_finalize(stmt) }
        let count = (sqlite3_step(stmt) == SQLITE_ROW) ? Int(sqlite3_column_int64(stmt, 0)) : 0
        if count == 0 {
            let insertSQL = """
            INSERT INTO pinboards (id, name, color_hex, sort_order, created_at)
            VALUES (?, ?, ?, ?, ?);
            """
            let ins = try prepare(insertSQL, on: db)
            defer { sqlite3_finalize(ins) }
            sqlite3_bind_text(ins, 1, Pinboard.defaultPinboardID.uuidString, -1, sqliteTransient)
            sqlite3_bind_text(ins, 2, "常用固定", -1, sqliteTransient)
            sqlite3_bind_text(ins, 3, "#F59E0B", -1, sqliteTransient)
            sqlite3_bind_int(ins, 4, 0)
            sqlite3_bind_double(ins, 5, Date().timeIntervalSince1970)
            try stepDone(ins, on: db)
        }
    }

    // MARK: - Blob Management

    /// Stores raw image/binary payload under SHA256 content-addressed filename.
    public func storeBlob(_ data: Data, fileExtension: String = "png") throws -> String {
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let safeExt = fileExtension.filter { $0.isLetter || $0.isNumber }
        let filename = "\(hex).\(safeExt.isEmpty ? "bin" : safeExt)"
        let targetURL = blobsDirectory.appendingPathComponent(filename, isDirectory: false)

        if !FileManager.default.fileExists(atPath: targetURL.path) {
            do {
                try data.write(to: targetURL, options: .atomic)
                Self.restrictPermissions(at: targetURL, mode: 0o600)
            } catch {
                throw DatabaseError.blobWriteFailed(error.localizedDescription)
            }
        }
        return filename
    }

    public nonisolated func blobURL(for filename: String) -> URL {
        let cleanName = URL(fileURLWithPath: filename).lastPathComponent
        return blobsDirectory.appendingPathComponent(cleanName, isDirectory: false)
    }

    public func loadBlobData(filename: String) -> Data? {
        let url = blobURL(for: filename)
        return try? Data(contentsOf: url)
    }

    // MARK: - Clips CRUD & Retention

    /// Inserts a clip, or bumps an existing unpinned duplicate's timestamp to the top.
    @discardableResult
    public func saveClip(_ item: ClipItem) throws -> ClipItem {
        if item.pinboardID == nil,
           let existingID = try findUnpinnedClipID(contentHash: item.contentHash) {
            let sql = """
            UPDATE clips
            SET created_at = ?, source_app_name = COALESCE(?, source_app_name), source_bundle_id = COALESCE(?, source_bundle_id)
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, item.createdAt.timeIntervalSince1970)
            bindOptionalText(stmt, index: 2, value: item.sourceAppName)
            bindOptionalText(stmt, index: 3, value: item.sourceBundleID)
            sqlite3_bind_text(stmt, 4, existingID.uuidString, -1, sqliteTransient)
            try stepDone(stmt)
            if let updated = try fetchClip(id: existingID) {
                return updated
            }
        }

        let sql = """
        INSERT INTO clips (
            id, kind, content_hash, plain_text, rtf_data, html_text,
            file_paths_json, color_hex, blob_filename, image_width, image_height,
            byte_size, source_app_name, source_bundle_id, created_at, pinboard_id, custom_title
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        let fileJSON = (try? String(data: JSONEncoder().encode(item.filePaths), encoding: .utf8)) ?? "[]"

        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, item.kind.rawValue, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 3, item.contentHash, -1, sqliteTransient)
        bindOptionalText(stmt, index: 4, value: item.plainText)
        bindOptionalBlob(stmt, index: 5, value: item.rtfData)
        bindOptionalText(stmt, index: 6, value: item.htmlText)
        sqlite3_bind_text(stmt, 7, fileJSON, -1, sqliteTransient)
        bindOptionalText(stmt, index: 8, value: item.colorHex)
        bindOptionalText(stmt, index: 9, value: item.blobFilename)
        bindOptionalInt(stmt, index: 10, value: item.imageWidth)
        bindOptionalInt(stmt, index: 11, value: item.imageHeight)
        sqlite3_bind_int64(stmt, 12, Int64(item.byteSize))
        bindOptionalText(stmt, index: 13, value: item.sourceAppName)
        bindOptionalText(stmt, index: 14, value: item.sourceBundleID)
        sqlite3_bind_double(stmt, 15, item.createdAt.timeIntervalSince1970)
        bindOptionalText(stmt, index: 16, value: item.pinboardID?.uuidString)
        bindOptionalText(stmt, index: 17, value: item.customTitle)

        try stepDone(stmt)
        return item
    }

    public func fetchClips(
        search: String = "",
        kind: ClipKind? = nil,
        pinboardID: UUID? = nil,
        onlyPinned: Bool = false,
        limit: Int = 200
    ) throws -> [ClipItem] {
        var clauses: [String] = []
        var bindings: [BindValue] = []

        if let kind {
            clauses.append("kind = ?")
            bindings.append(.text(kind.rawValue))
        }
        if let pinboardID {
            clauses.append("pinboard_id = ?")
            bindings.append(.text(pinboardID.uuidString))
        } else if onlyPinned {
            clauses.append("pinboard_id IS NOT NULL")
        }

        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let escaped = escapeLikePattern(trimmed)
            let pattern = "%\(escaped)%"
            clauses.append("(plain_text LIKE ? ESCAPE '\\' OR file_paths_json LIKE ? ESCAPE '\\' OR source_app_name LIKE ? ESCAPE '\\' OR custom_title LIKE ? ESCAPE '\\' OR color_hex LIKE ? ESCAPE '\\')")
            for _ in 0..<5 {
                bindings.append(.text(pattern))
            }
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, kind, content_hash, plain_text, rtf_data, html_text,
               file_paths_json, color_hex, blob_filename, image_width, image_height,
               byte_size, source_app_name, source_bundle_id, created_at, pinboard_id, custom_title
        FROM clips
        \(whereSQL)
        ORDER BY created_at DESC
        LIMIT ?;
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        for value in bindings {
            switch value {
            case .text(let s):
                sqlite3_bind_text(stmt, idx, s, -1, sqliteTransient)
            }
            idx += 1
        }
        sqlite3_bind_int64(stmt, idx, Int64(max(1, limit)))

        var items: [ClipItem] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let item = decodeClipRow(stmt) {
                    items.append(item)
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return items
    }

    public func fetchClipsModifiedSince(_ since: Date, limit: Int = 50) throws -> [ClipItem] {
        let sql = """
        SELECT id, kind, content_hash, plain_text, rtf_data, html_text,
               file_paths_json, color_hex, blob_filename, image_width, image_height,
               byte_size, source_app_name, source_bundle_id, created_at, pinboard_id, custom_title
        FROM clips
        WHERE created_at > ?
        ORDER BY created_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, Int64(max(1, limit)))

        var items: [ClipItem] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let item = decodeClipRow(stmt) {
                    items.append(item)
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return items
    }

    public func fetchClip(id: UUID) throws -> ClipItem? {
        let sql = """
        SELECT id, kind, content_hash, plain_text, rtf_data, html_text,
               file_paths_json, color_hex, blob_filename, image_width, image_height,
               byte_size, source_app_name, source_bundle_id, created_at, pinboard_id, custom_title
        FROM clips WHERE id = ? LIMIT 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeClipRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func assignPinboard(clipID: UUID, pinboardID: UUID?) throws {
        let sql = "UPDATE clips SET pinboard_id = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, index: 1, value: pinboardID?.uuidString)
        sqlite3_bind_text(stmt, 2, clipID.uuidString, -1, sqliteTransient)
        try stepDone(stmt)
    }

    public func deleteClip(id: UUID, blobGraceSeconds: TimeInterval = 3600) throws {
        let sql = "DELETE FROM clips WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
        try stepDone(stmt)
        _ = try cleanupOrphanBlobs(now: Date(), graceSeconds: blobGraceSeconds)
    }

    public func clearUnpinnedHistory(blobGraceSeconds: TimeInterval = 0) throws -> Int {
        let sql = "DELETE FROM clips WHERE pinboard_id IS NULL;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        try stepDone(stmt)
        let deleted = Int(sqlite3_changes(db))
        _ = try cleanupOrphanBlobs(now: Date(), graceSeconds: blobGraceSeconds)
        return deleted
    }

    /// Removes unpinned history older than `olderThanDays` (default 7 days) and reclaims orphaned blobs.
    @discardableResult
    public func pruneExpired(
        olderThanDays: Int = 7,
        now: Date = Date(),
        blobGraceSeconds: TimeInterval = 3600
    ) throws -> Int {
        let cutoff = now.timeIntervalSince1970 - TimeInterval(max(1, olderThanDays)) * 86_400
        let sql = "DELETE FROM clips WHERE pinboard_id IS NULL AND created_at < ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        try stepDone(stmt)
        let deleted = Int(sqlite3_changes(db))
        _ = try cleanupOrphanBlobs(now: now, graceSeconds: blobGraceSeconds)
        return deleted
    }

    /// Deletes files in `blobs/` that are unreferenced in SQLite and older than `graceSeconds`.
    public func cleanupOrphanBlobs(now: Date = Date(), graceSeconds: TimeInterval = 3600) throws -> Int {
        let referenced = try fetchReferencedBlobNames()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: blobsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removed = 0
        for fileURL in files {
            let name = fileURL.lastPathComponent
            if referenced.contains(name) {
                continue
            }
            if graceSeconds > 0,
               let attrs = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]),
               let mtime = attrs.contentModificationDate,
               now.timeIntervalSince(mtime) < graceSeconds {
                continue
            }
            if (try? fm.removeItem(at: fileURL)) != nil {
                removed += 1
            }
        }
        return removed
    }

    public func stats() throws -> DatabaseStats {
        let total = try queryInt("SELECT COUNT(*) FROM clips;")
        let pinned = try queryInt("SELECT COUNT(*) FROM clips WHERE pinboard_id IS NOT NULL;")
        let blobCount = (try? FileManager.default.contentsOfDirectory(atPath: blobsDirectory.path).count) ?? 0
        return DatabaseStats(totalClips: total, pinnedClips: pinned, blobCount: blobCount)
    }

    // MARK: - Pinboards CRUD

    public func fetchPinboards() throws -> [Pinboard] {
        let sql = "SELECT id, name, color_hex, sort_order, created_at FROM pinboards ORDER BY sort_order ASC, created_at ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var boards: [Pinboard] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let idStr = columnText(stmt, 0),
                   let id = UUID(uuidString: idStr),
                   let name = columnText(stmt, 1),
                   let color = columnText(stmt, 2) {
                    let order = Int(sqlite3_column_int(stmt, 3))
                    let created = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                    boards.append(Pinboard(id: id, name: name, colorHex: color, sortOrder: order, createdAt: created))
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return boards
    }

    public func upsertPinboard(_ board: Pinboard) throws {
        let sql = """
        INSERT INTO pinboards (id, name, color_hex, sort_order, created_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET name = excluded.name, color_hex = excluded.color_hex, sort_order = excluded.sort_order;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, board.id.uuidString, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, board.name, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 3, board.colorHex, -1, sqliteTransient)
        sqlite3_bind_int(stmt, 4, Int32(board.sortOrder))
        sqlite3_bind_double(stmt, 5, board.createdAt.timeIntervalSince1970)
        try stepDone(stmt)
    }

    public func deletePinboard(id: UUID) throws {
        let sql = "DELETE FROM pinboards WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransient)
        try stepDone(stmt)
    }

    // MARK: - Private SQLite Helpers

    private enum BindValue {
        case text(String)
    }

    private func findUnpinnedClipID(contentHash: String) throws -> UUID? {
        let sql = "SELECT id FROM clips WHERE content_hash = ? AND pinboard_id IS NULL LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, contentHash, -1, sqliteTransient)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW, let str = columnText(stmt, 0) {
            return UUID(uuidString: str)
        }
        return nil
    }

    private func fetchReferencedBlobNames() throws -> Set<String> {
        let sql = "SELECT DISTINCT blob_filename FROM clips WHERE blob_filename IS NOT NULL;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var set: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnText(stmt, 0) {
                set.insert(name)
            }
        }
        return set
    }

    private func decodeClipRow(_ stmt: OpaquePointer?) -> ClipItem? {
        guard let idStr = columnText(stmt, 0),
              let id = UUID(uuidString: idStr),
              let kindStr = columnText(stmt, 1),
              let kind = ClipKind(rawValue: kindStr),
              let hash = columnText(stmt, 2) else {
            return nil
        }
        let plainText = columnText(stmt, 3)
        let rtfData = columnBlob(stmt, 4)
        let htmlText = columnText(stmt, 5)
        let pathsJSON = columnText(stmt, 6) ?? "[]"
        let filePaths = (try? JSONDecoder().decode([String].self, from: Data(pathsJSON.utf8))) ?? []
        let colorHex = columnText(stmt, 7)
        let blobFilename = columnText(stmt, 8)
        let imageWidth = columnOptionalInt(stmt, 9)
        let imageHeight = columnOptionalInt(stmt, 10)
        let byteSize = Int(sqlite3_column_int64(stmt, 11))
        let sourceAppName = columnText(stmt, 12)
        let sourceBundleID = columnText(stmt, 13)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        let pinboardID = columnText(stmt, 15).flatMap { UUID(uuidString: $0) }
        let customTitle = columnText(stmt, 16)

        return ClipItem(
            id: id,
            kind: kind,
            contentHash: hash,
            plainText: plainText,
            rtfData: rtfData,
            htmlText: htmlText,
            filePaths: filePaths,
            colorHex: colorHex,
            blobFilename: blobFilename,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            byteSize: byteSize,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            createdAt: createdAt,
            pinboardID: pinboardID,
            customTitle: customTitle
        )
    }

    private static func execute(_ sql: String, on db: OpaquePointer?) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage(on: db)
            if let errMsg { sqlite3_free(errMsg) }
            throw DatabaseError.stepFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        try Self.prepare(sql, on: db)
    }

    private static func prepare(_ sql: String, on db: OpaquePointer?) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw DatabaseError.prepareFailed(lastErrorMessage(on: db))
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer?) throws {
        try Self.stepDone(stmt, on: db)
    }

    private static func stepDone(_ stmt: OpaquePointer?, on db: OpaquePointer?) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE {
            throw DatabaseError.stepFailed(lastErrorMessage(on: db))
        }
    }

    private func queryInt(_ sql: String) throws -> Int {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return 0
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func lastErrorMessage() -> String {
        Self.lastErrorMessage(on: db)
    }

    private static func lastErrorMessage(on db: OpaquePointer?) -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalBlob(_ stmt: OpaquePointer?, index: Int32, value: Data?) {
        if let value, !value.isEmpty {
            _ = value.withUnsafeBytes { ptr in
                sqlite3_bind_blob(stmt, index, ptr.baseAddress, Int32(value.count), sqliteTransient)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer?, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: ptr, count: count)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(stmt, index))
    }

    private func escapeLikePattern(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
