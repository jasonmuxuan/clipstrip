@testable import ClipStripCore
import Foundation
import Testing

@Suite("ClipboardDatabase & 7-Day Retention Tests")
struct ClipboardDatabaseTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipstrip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("7-day retention prunes expired unpinned clips while preserving pinned items")
    func testSevenDayRetention() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try ClipboardDatabase(baseDirectory: dir)
        let now = Date()
        let eightDaysAgo = now.addingTimeInterval(-8 * 86_400)
        let sixDaysAgo = now.addingTimeInterval(-6 * 86_400)
        let thirtyDaysAgo = now.addingTimeInterval(-30 * 86_400)

        let expiredClip = ClipItem(
            kind: .text,
            contentHash: "hash-expired",
            plainText: "old clip 8 days",
            createdAt: eightDaysAgo
        )
        let recentClip = ClipItem(
            kind: .text,
            contentHash: "hash-recent",
            plainText: "recent clip 6 days",
            createdAt: sixDaysAgo
        )
        let pinnedOldClip = ClipItem(
            kind: .text,
            contentHash: "hash-pinned",
            plainText: "pinned forever",
            createdAt: thirtyDaysAgo,
            pinboardID: Pinboard.defaultPinboardID
        )

        try await db.saveClip(expiredClip)
        try await db.saveClip(recentClip)
        try await db.saveClip(pinnedOldClip)

        let deleted = try await db.pruneExpired(olderThanDays: 7, now: now, blobGraceSeconds: 0)
        #expect(deleted == 1)

        let remaining = try await db.fetchClips()
        #expect(remaining.count == 2)
        #expect(remaining.contains(where: { $0.id == recentClip.id }))
        #expect(remaining.contains(where: { $0.id == pinnedOldClip.id }))
        #expect(!remaining.contains(where: { $0.id == expiredClip.id }))
    }

    @Test("Duplicate unpinned content bumps timestamp instead of duplicating row")
    func testDeduplicationBumpsTimestamp() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try ClipboardDatabase(baseDirectory: dir)
        let t1 = Date().addingTimeInterval(-300)
        let t2 = Date()

        try await db.saveClip(ClipItem(
            kind: .text,
            contentHash: "same-hash",
            plainText: "hello world",
            sourceAppName: "Notes",
            createdAt: t1
        ))
        try await db.saveClip(ClipItem(
            kind: .text,
            contentHash: "same-hash",
            plainText: "hello world",
            sourceAppName: "Safari",
            createdAt: t2
        ))

        let all = try await db.fetchClips()
        #expect(all.count == 1)
        #expect(all.first?.sourceAppName == "Safari")
        #expect(abs((all.first?.createdAt.timeIntervalSince1970 ?? 0) - t2.timeIntervalSince1970) < 0.01)
    }

    @Test("Orphan blob cleanup respects grace period and deletes expired unreferenced blobs")
    func testOrphanBlobGraceCleanup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try ClipboardDatabase(baseDirectory: dir)
        let orphanBlob = try await db.storeBlob(Data("orphan-image-bytes".utf8), fileExtension: "png")
        let activeBlob = try await db.storeBlob(Data("active-image-bytes".utf8), fileExtension: "png")

        try await db.saveClip(ClipItem(
            kind: .image,
            contentHash: "img-active",
            blobFilename: activeBlob,
            byteSize: 18
        ))

        // Within 1-hour grace period, freshly written orphan must not be removed yet
        let removedWithGrace = try await db.cleanupOrphanBlobs(now: Date(), graceSeconds: 3600)
        #expect(removedWithGrace == 0)
        #expect(FileManager.default.fileExists(atPath: db.blobURL(for: orphanBlob).path))

        // After grace period passes, orphan is removed while active blob remains
        let removedAfterGrace = try await db.cleanupOrphanBlobs(
            now: Date().addingTimeInterval(4000),
            graceSeconds: 3600
        )
        #expect(removedAfterGrace == 1)
        #expect(!FileManager.default.fileExists(atPath: db.blobURL(for: orphanBlob).path))
        #expect(FileManager.default.fileExists(atPath: db.blobURL(for: activeBlob).path))
    }

    @Test("Search escapes SQL LIKE wildcards and restricts file permissions")
    func testSearchWildcardEscapeAndPermissions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try ClipboardDatabase(baseDirectory: dir)
        try await db.saveClip(ClipItem(kind: .text, contentHash: "h1", plainText: "100%_discount"))
        try await db.saveClip(ClipItem(kind: .text, contentHash: "h2", plainText: "100xdiscount"))

        let results = try await db.fetchClips(search: "100%_")
        #expect(results.count == 1)
        #expect(results.first?.plainText == "100%_discount")

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let dbAttrs = try FileManager.default.attributesOfItem(atPath: db.databaseURL.path)
        #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)
        #expect((dbAttrs[.posixPermissions] as? Int) == 0o600)
    }
}
