import Accelerate
import AVFoundation
import CryptoKit

/// Computes a downsampled peak-amplitude waveform from an audio file, for
/// drawing in WaveformView.
///
/// Speed (this used to cost 3-5 s per song switch): the per-bucket peak
/// is computed with vDSP (vectorized) instead of a per-sample Swift loop -
/// the loop was ~15x slower in Debug builds (3.8 s vs 0.26 s for a 6-min
/// MP3). Results are also kept on disk (~2 KB per song, keyed by path +
/// size + modification date), so a song you've opened before draws
/// instantly. Only the peaks are stored, never audio.
nonisolated enum WaveformExtractor {
    enum ExtractError: Error {
        case emptyFile
    }

    static let defaultBuckets = 600

    static func extractPeaks(url: URL, bucketCount: Int = defaultBuckets) async throws -> [Float] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    if let cached = WaveformDiskCache.load(url: url, bucketCount: bucketCount) {
                        continuation.resume(returning: cached)
                        return
                    }
                    let peaks = try extractPeaksBlocking(url: url, bucketCount: bucketCount)
                    WaveformDiskCache.store(peaks, url: url, bucketCount: bucketCount)
                    continuation.resume(returning: peaks)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Warms the disk cache for songs the user is likely to open next
    /// (neighbors in the list), at low priority.
    static func prefetch(_ urls: [URL]) {
        DispatchQueue.global(qos: .utility).async {
            for url in urls where WaveformDiskCache.load(url: url, bucketCount: defaultBuckets) == nil {
                if let peaks = try? extractPeaksBlocking(url: url, bucketCount: defaultBuckets) {
                    WaveformDiskCache.store(peaks, url: url, bucketCount: defaultBuckets)
                }
            }
        }
    }

    private static func extractPeaksBlocking(url: URL, bucketCount: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: AudioURL.readable(url))
        let format = file.processingFormat
        let totalFrames = Int(file.length)
        guard totalFrames > 0, format.channelCount > 0 else { throw ExtractError.emptyFile }

        let framesPerBucket = max(1, totalFrames / bucketCount)
        let chunkFrameCount: AVAudioFrameCount = 1 << 17
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrameCount) else {
            throw ExtractError.emptyFile
        }
        let channelCount = Int(format.channelCount)

        // Loudness (RMS) per slice rather than the raw peak: mastered
        // house/techno peaks near full scale almost everywhere, so a peak
        // waveform is a flat block - RMS shows breakdowns, builds and drops.
        var peaks: [Float] = []
        peaks.reserveCapacity(bucketCount)
        var sumOfSquares: Float = 0
        var remainingInBucket = framesPerBucket

        reading: while peaks.count < bucketCount {
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: chunkFrameCount)
            } catch {
                break // end of file (some decoders report EOF as an error)
            }
            let framesRead = Int(buffer.frameLength)
            guard framesRead > 0, let channelData = buffer.floatChannelData else { break }

            var offset = 0
            while offset < framesRead {
                let take = min(remainingInBucket, framesRead - offset)
                for ch in 0..<channelCount {
                    var channelSum: Float = 0
                    vDSP_svesq(channelData[ch] + offset, 1, &channelSum, vDSP_Length(take))
                    sumOfSquares += channelSum
                }
                offset += take
                remainingInBucket -= take
                if remainingInBucket == 0 {
                    peaks.append((sumOfSquares / Float(framesPerBucket * channelCount)).squareRoot())
                    sumOfSquares = 0
                    remainingInBucket = framesPerBucket
                    if peaks.count >= bucketCount { break reading }
                }
            }
        }
        let partial = framesPerBucket - remainingInBucket
        if partial > 0 && peaks.count < bucketCount {
            peaks.append((sumOfSquares / Float(partial * channelCount)).squareRoot())
        }
        return peaks
    }
}

/// Waveform peaks on disk: ~/Library/Application Support/Crossfade/waveforms.
nonisolated enum WaveformDiskCache {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Crossfade/waveforms", isDirectory: true)
    }

    private static func fileURL(for url: URL, bucketCount: Int) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date else { return nil }
        let identity = "rms1|\(url.path)|\(size)|\(modified.timeIntervalSince1970)|\(bucketCount)"
        let digest = Insecure.SHA1.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".peaks")
    }

    static func load(url: URL, bucketCount: Int) -> [Float]? {
        guard let file = fileURL(for: url, bucketCount: bucketCount),
              let data = try? Data(contentsOf: file),
              data.count == bucketCount * MemoryLayout<Float>.size || data.count % MemoryLayout<Float>.size == 0,
              !data.isEmpty else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    static func store(_ peaks: [Float], url: URL, bucketCount: Int) {
        guard !peaks.isEmpty, let file = fileURL(for: url, bucketCount: bucketCount) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = peaks.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: file, options: .atomic)
    }

    /// Bytes used by cached waveforms.
    static func size() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Some files lie about their format in the extension (e.g. an AAC/M4A
/// file named `.mp3` - Rekordbox sniffs and plays it fine). macOS's audio
/// readers trust the extension and refuse such files, so: look at the
/// first bytes, and if they disagree with the extension, open the file
/// through a temporary symlink with the right extension. Nothing on the
/// USB is touched or copied.
nonisolated enum AudioURL {
    private static let lock = NSLock()
    private static var cache: [URL: URL] = [:]

    static func readable(_ url: URL) -> URL {
        lock.lock(); if let hit = cache[url] { lock.unlock(); return hit }; lock.unlock()
        var result = url
        if let real = sniffedExtension(url), real != url.pathExtension.lowercased(),
           !(real == "aiff" && url.pathExtension.lowercased() == "aif") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crossfade-links", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let link = dir.appendingPathComponent("\(UUID().uuidString).\(real)")
            if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)) != nil {
                result = link
            }
        }
        lock.lock(); cache[url] = result; lock.unlock()
        return result
    }

    private static func sniffedExtension(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 12), data.count >= 12 else { return nil }
        let b = [UInt8](data)
        func ascii(_ r: Range<Int>) -> String { String(bytes: b[r], encoding: .ascii) ?? "" }
        if ascii(4..<8) == "ftyp" { return "m4a" }
        if ascii(0..<3) == "ID3" || (b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) { return "mp3" }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" { return "wav" }
        if ascii(0..<4) == "FORM" { return "aiff" }
        if ascii(0..<4) == "fLaC" { return "flac" }
        return nil
    }
}
