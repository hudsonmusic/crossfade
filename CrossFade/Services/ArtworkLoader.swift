import AppKit
import AVFoundation
import ImageIO

/// Album covers, read straight from where they are (the USB's Rekordbox
/// artwork folder, or tags inside the audio file) and kept in memory only -
/// nothing is written to disk. Images are downsampled while decoding, so a
/// long list of covers stays light.
nonisolated enum ArtworkLoader {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        return cache
    }()
    private static let missingLock = NSLock()
    nonisolated(unsafe) private static var missing: Set<String> = []
    private static let queue = DispatchQueue(label: "crossfade.artwork", qos: .utility, attributes: .concurrent)

    static func cached(_ key: String, pixels: Int) -> NSImage? {
        cache.object(forKey: "\(pixels)|\(key)" as NSString)
    }

    /// Rekordbox cover file (falls back from the 240 px "_m" version to the
    /// 80 px thumbnail).
    static func image(atPath path: String, pixels: Int) async -> NSImage? {
        if let hit = cached(path, pixels: pixels) { return hit }
        if isMissing(path) { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                var image = downsample(URL(fileURLWithPath: path), pixels: pixels)
                if image == nil, path.hasSuffix("_m.jpg") {
                    image = downsample(URL(fileURLWithPath: path.replacingOccurrences(of: "_m.jpg", with: ".jpg")), pixels: pixels)
                }
                store(image, key: path, pixels: pixels)
                continuation.resume(returning: image)
            }
        }
    }

    /// Cover embedded in the audio file's tags (ID3 / MP4 / FLAC).
    static func embedded(inAudioAt path: String, pixels: Int) async -> NSImage? {
        let key = "embedded|" + path
        if let hit = cached(key, pixels: pixels) { return hit }
        if isMissing(key) { return nil }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        var data: Data?
        if let items = try? await asset.load(.commonMetadata) {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork) {
                if let value = try? await item.load(.dataValue) { data = value; break }
            }
        }
        let image = data.flatMap { downsample(data: $0, pixels: pixels) }
        store(image, key: key, pixels: pixels)
        return image
    }

    private static func isMissing(_ key: String) -> Bool {
        missingLock.lock(); defer { missingLock.unlock() }
        return missing.contains(key)
    }

    private static func store(_ image: NSImage?, key: String, pixels: Int) {
        if let image {
            cache.setObject(image, forKey: "\(pixels)|\(key)" as NSString)
        } else {
            missingLock.lock(); missing.insert(key); missingLock.unlock()
        }
    }

    private static func downsample(_ url: URL, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, pixels: pixels)
    }

    private static func downsample(data: Data, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, pixels: pixels)
    }

    private static func thumbnail(_ source: CGImageSource, pixels: Int) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
