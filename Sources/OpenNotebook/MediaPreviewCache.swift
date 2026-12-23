import SwiftUI
import AppKit
import ImageIO
import PDFKit

/// Asynchronous, memory-bounded preview cache for raster images and vector PDF printouts.
/// Original bytes in NotebookDocument.media are never modified or rasterized on disk.
final class MediaPreviewCache: @unchecked Sendable {
    static let shared = MediaPreviewCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        c.totalCostLimit = 128 * 1024 * 1024 // 128 MB decoded pixel budget
        return c
    }()

    private struct SendableImage: @unchecked Sendable {
        let image: NSImage
    }

    private let lock = NSLock()
    private var inFlight: [String: Task<SendableImage?, Never>] = [:]

    static func pixelBucket(for targetPixels: CGFloat) -> Int {
        let clamped = max(256, min(4096, Int(ceil(targetPixels))))
        for bucket in [512, 1024, 1536, 2048, 3072, 4096] {
            if clamped <= bucket { return bucket }
        }
        return 4096
    }

    static func fingerprint(_ data: Data) -> UInt64 {
        // Fast O(1) FNV-1a sample across start, middle, and end so megabyte images
        // never incur linear hashing on the main thread.
        var hash: UInt64 = 14695981039346656037
        let count = data.count
        hash ^= UInt64(count)
        hash &*= 1099511628211
        guard count > 0 else { return hash }
        let sampleLen = 64
        let offsets: [Int]
        if count <= sampleLen * 3 {
            offsets = [0]
        } else {
            offsets = [0, (count - sampleLen) / 2, count - sampleLen]
        }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            if count <= sampleLen * 3 {
                for i in 0..<count {
                    hash ^= UInt64(base[i])
                    hash &*= 1099511628211
                }
            } else {
                for start in offsets {
                    let end = min(count, start + sampleLen)
                    for i in start..<end {
                        hash ^= UInt64(base[i])
                        hash &*= 1099511628211
                    }
                }
            }
        }
        return hash
    }

    static func cacheKey(mediaName: String, data: Data, maxPixelSize: Int) -> String {
        "\(mediaName)|\(data.count)|\(fingerprint(data))|\(maxPixelSize)"
    }

    /// Reads intrinsic image or PDF page dimensions without decoding the full bitmap.
    static func probeSize(data: Data, mediaName: String = "") -> CGSize? {
        if isPDF(data: data, mediaName: mediaName) {
            guard let provider = CGDataProvider(data: data as CFData),
                  let doc = CGPDFDocument(provider),
                  let page = doc.page(at: 1) else { return nil }
            var box = page.getBoxRect(.cropBox)
            if !box.width.isFinite || !box.height.isFinite || box.width <= 0 || box.height <= 0 {
                box = page.getBoxRect(.mediaBox)
            }
            var size = box.size
            if abs(page.rotationAngle) % 180 == 90 {
                size = CGSize(width: size.height, height: size.width)
            }
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            return size
        }

        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let rawWidth = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let rawHeight = props[kCGImagePropertyPixelHeight] as? CGFloat,
           rawWidth > 0, rawHeight > 0 {
            let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
            let swapped = orientation >= 5 && orientation <= 8
            return swapped ? CGSize(width: rawHeight, height: rawWidth) : CGSize(width: rawWidth, height: rawHeight)
        }

        if let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        return nil
    }

    static func isPDF(data: Data, mediaName: String) -> Bool {
        if mediaName.lowercased().hasSuffix(".pdf") { return true }
        let header = Data("%PDF-".utf8)
        return data.count >= header.count && data.prefix(64).range(of: header) != nil
    }

    func cachedPreview(mediaName: String, data: Data, maxPixelSize: Int) -> NSImage? {
        let bucket = Self.pixelBucket(for: CGFloat(maxPixelSize))
        let key = Self.cacheKey(mediaName: mediaName, data: data, maxPixelSize: bucket)
        return cache.object(forKey: key as NSString)
    }

    private func withInFlightLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func loadPreview(mediaName: String, data: Data, maxPixelSize: Int) async -> NSImage? {
        let bucket = Self.pixelBucket(for: CGFloat(maxPixelSize))
        let key = Self.cacheKey(mediaName: mediaName, data: data, maxPixelSize: bucket)
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }

        let task: Task<SendableImage?, Never> = withInFlightLock {
            if let existing = inFlight[key] {
                return existing
            }
            let created = Task.detached(priority: .userInitiated) { [weak self] () -> SendableImage? in
                let decoded = Self.decodePreview(mediaName: mediaName, data: data, maxPixelSize: bucket)
                if let self, let image = decoded {
                    let cost = Self.estimatedByteCost(image)
                    self.cache.setObject(image, forKey: key as NSString, cost: cost)
                }
                if let self {
                    self.withInFlightLock {
                        _ = self.inFlight.removeValue(forKey: key)
                    }
                }
                return decoded.map(SendableImage.init)
            }
            inFlight[key] = created
            return created
        }
        return await task.value?.image
    }

    func prewarm(mediaName: String, data: Data, displaySize: CGSize, backingScale: CGFloat = 2) async {
        let target = max(displaySize.width, displaySize.height) * max(1, backingScale)
        _ = await loadPreview(mediaName: mediaName, data: data, maxPixelSize: Int(ceil(target)))
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func estimatedByteCost(_ image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
        }
        let w = max(1, Int(ceil(image.size.width)))
        let h = max(1, Int(ceil(image.size.height)))
        return w * h * 4
    }

    private static func decodePreview(mediaName: String, data: Data, maxPixelSize: Int) -> NSImage? {
        if isPDF(data: data, mediaName: mediaName) {
            return renderPDFPreview(data: data, maxPixelSize: maxPixelSize)
        }
        return decodeRasterPreview(data: data, maxPixelSize: maxPixelSize)
    }

    private static func decodeRasterPreview(data: Data, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) {
            var effectiveMax = maxPixelSize
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let pw = props[kCGImagePropertyPixelWidth] as? CGFloat,
               let ph = props[kCGImagePropertyPixelHeight] as? CGFloat,
               pw > 0, ph > 0 {
                // Never upscale small images beyond their native pixel dimensions.
                effectiveMax = min(maxPixelSize, max(1, Int(ceil(max(pw, ph)))))
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: effectiveMax
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        return NSImage(data: data)
    }

    private static func renderPDFPreview(data: Data, maxPixelSize: Int) -> NSImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1) else {
            return NSImage(data: data)
        }
        var box = page.getBoxRect(.cropBox)
        if !box.width.isFinite || !box.height.isFinite || box.width <= 0 || box.height <= 0 {
            box = page.getBoxRect(.mediaBox)
        }
        var pageSize = box.size
        if abs(page.rotationAngle) % 180 == 90 {
            pageSize = CGSize(width: pageSize.height, height: pageSize.width)
        }
        guard pageSize.width.isFinite, pageSize.height.isFinite, pageSize.width > 0, pageSize.height > 0 else {
            return nil
        }
        let maxSide = max(pageSize.width, pageSize.height)
        let scale = min(CGFloat(maxPixelSize) / maxSide, 4.0)
        let pixelWidth = max(1, Int(ceil(pageSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(pageSize.height * scale)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        let targetRect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let transform = page.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)
        ctx.concatenate(transform)
        ctx.drawPDFPage(page)
        guard let cgImage = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: pageSize.width, height: pageSize.height))
    }
}

@MainActor
struct MediaImageView: View {
    let mediaName: String
    let data: Data?
    let displaySize: CGSize
    var crop: ImageCrop? = nil
    var rotation: Int? = nil
    @KiyobumiState private var loadedImage: NSImage?
    @KiyobumiState private var loadedKey: String = ""

    private var targetBucket: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let longest = max(displaySize.width, displaySize.height) * max(1, scale)
        return MediaPreviewCache.pixelBucket(for: longest)
    }

    private var requestKey: String {
        guard let data else { return "missing|\(mediaName)" }
        return MediaPreviewCache.cacheKey(mediaName: mediaName, data: data, maxPixelSize: targetBucket)
    }

    var body: some View {
        let immediate: NSImage? = {
            if let data, let hit = MediaPreviewCache.shared.cachedPreview(mediaName: mediaName, data: data, maxPixelSize: targetBucket) {
                return hit
            }
            return loadedImage
        }()

        Group {
            if let image = immediate {
                renderedImage(image)
            } else if data != nil {
                ZStack {
                    Color.gray.opacity(0.08)
                    ProgressView().controlSize(.small)
                }
            } else {
                Text("Image preview unavailable").foregroundStyle(.secondary)
            }
        }
        .task(id: requestKey) {
            guard let data else {
                loadedImage = nil
                loadedKey = ""
                return
            }
            if let hit = MediaPreviewCache.shared.cachedPreview(mediaName: mediaName, data: data, maxPixelSize: targetBucket) {
                loadedImage = hit
                loadedKey = requestKey
                return
            }
            let decoded = await MediaPreviewCache.shared.loadPreview(mediaName: mediaName, data: data, maxPixelSize: targetBucket)
            if !Task.isCancelled {
                loadedImage = decoded
                loadedKey = requestKey
            }
        }
    }

    @ViewBuilder
    private func renderedImage(_ image: NSImage) -> some View {
        let angle = Angle.degrees(Double(rotation ?? 0))
        if let crop, !crop.isFullFrame, crop.isValid {
            GeometryReader { geo in
                let fullW = geo.size.width / max(0.01, crop.width)
                let fullH = geo.size.height / max(0.01, crop.height)
                Image(nsImage: image)
                    .resizable()
                    .frame(width: fullW, height: fullH)
                    .offset(x: -crop.x * fullW, y: -crop.y * fullH)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipped()
            }
            .rotationEffect(angle)
        } else {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .rotationEffect(angle)
        }
    }
}
