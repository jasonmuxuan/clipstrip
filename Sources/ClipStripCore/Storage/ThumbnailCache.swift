import AppKit
import Foundation
import ImageIO

/// Memory-bounded thumbnail cache backed by ImageIO so card scrolling never decodes full 4K blobs.
public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()

    public init(countLimit: Int = 120, totalCostLimit: Int = 48 * 1024 * 1024) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    public func thumbnail(for fileURL: URL, maxPixelSize: Int = 480) -> NSImage? {
        let key = "\(fileURL.lastPathComponent)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let cgImage = createThumbnailCGImage(for: fileURL, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = cgImage.bytesPerRow * cgImage.height
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    @MainActor
    public func thumbnailAsync(for fileURL: URL, maxPixelSize: Int = 480) async -> NSImage? {
        let key = "\(fileURL.lastPathComponent)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let box: SendableCGImageBox? = await Task.detached(priority: .userInitiated) {
            guard let cgImage = self.createThumbnailCGImage(for: fileURL, maxPixelSize: maxPixelSize) else {
                return nil
            }
            return SendableCGImageBox(cgImage: cgImage)
        }.value
        guard let cgImage = box?.cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = cgImage.bytesPerRow * cgImage.height
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    private func createThumbnailCGImage(for fileURL: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public func clear() {
        cache.removeAllObjects()
    }
}

private final class SendableCGImageBox: @unchecked Sendable {
    let cgImage: CGImage
    init(cgImage: CGImage) { self.cgImage = cgImage }
}
