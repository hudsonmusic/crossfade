import Accelerate
import AVFoundation
import CryptoKit

/// Rekordbox-style "3 band" waveform: loudness of the lows (kick/bass),
/// mids (vocals, synths) and highs (hats, percussion) over time, at
/// `rate` slices per second - fine enough for the zoomed, scrolling deck
/// view. One decode of the file (streamed off the USB, never copied),
/// filtered with vDSP biquads; the result (~0.5 MB per song) is cached in
/// Application Support/Crossfade/waveforms so a song opened before draws
/// instantly.
nonisolated struct BandWaveform: Sendable {
    static let rate = 150.0 // slices per second

    var low: [Float]
    var mid: [Float]
    var high: [Float]
    /// One shared scale for all bands (98th percentile of the loudest
    /// band), like Rekordbox: bass naturally draws biggest, hats smallest,
    /// so the colors nest instead of each band filling the height.
    var scale: Float = 1

    var count: Int { low.count }
    var duration: Double { Double(count) / Self.rate }

    init(low: [Float], mid: [Float], high: [Float]) {
        self.low = low
        self.mid = mid
        self.high = high
        scale = max(Self.p98(low), Self.p98(mid), Self.p98(high))
    }

    /// Each band over slices [from, to) - peak for the zoomed view,
    /// average for the overview (smoother shape) - scaled 0...1 with a
    /// gentle curve so quiet detail stays visible.
    func column(from: Int, to: Int, average: Bool = false) -> (Float, Float, Float)? {
        let a = max(0, from), b = min(count, max(to, from + 1))
        guard a < b else { return nil }
        var l: Float = 0, m: Float = 0, h: Float = 0
        let n = vDSP_Length(b - a)
        if average {
            low.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + a, 1, &l, n) }
            mid.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + a, 1, &m, n) }
            high.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + a, 1, &h, n) }
        } else {
            low.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + a, 1, &l, n) }
            mid.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + a, 1, &m, n) }
            high.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + a, 1, &h, n) }
        }
        func shape(_ v: Float) -> Float { pow(min(1, v / scale), 0.75) }
        return (shape(l), shape(m), shape(h))
    }

    private static func p98(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 1 }
        let step = max(1, values.count / 4000) // sample, no need to sort 50k values
        let sorted = stride(from: 0, to: values.count, by: step).map { values[$0] }.sorted()
        return max(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.98))], 1e-4)
    }

    // MARK: - Loading

    static func load(url: URL) async throws -> BandWaveform {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    if let cached = BandCache.load(url: url) {
                        continuation.resume(returning: cached)
                        return
                    }
                    let waveform = try extract(url: url)
                    BandCache.store(waveform, url: url)
                    continuation.resume(returning: waveform)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func prefetch(_ urls: [URL]) {
        DispatchQueue.global(qos: .utility).async {
            for url in urls where !BandCache.exists(url: url) {
                if let waveform = try? extract(url: url) { BandCache.store(waveform, url: url) }
            }
        }
    }

    private static func extract(url: URL) throws -> BandWaveform {
        let file = try AVAudioFile(forReading: AudioURL.readable(url))
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let sampleRate = format.sampleRate
        guard file.length > 0, channels > 0, sampleRate > 0 else { throw WaveformExtractor.ExtractError.emptyFile }

        // Crossovers like a DJ mixer's EQ: lows < 200 Hz, highs > 2.5 kHz.
        var lowFilter = makeBiquad([lowPass(200, sampleRate), lowPass(200, sampleRate)])
        var midFilter = makeBiquad([highPass(200, sampleRate), lowPass(2500, sampleRate)])
        var highFilter = makeBiquad([highPass(2500, sampleRate), highPass(2500, sampleRate)])

        let perSlice = max(1, Int(sampleRate / rate))
        let estimated = Int(Double(file.length) / Double(perSlice)) + 2
        var low: [Float] = [], mid: [Float] = [], high: [Float] = []
        low.reserveCapacity(estimated); mid.reserveCapacity(estimated); high.reserveCapacity(estimated)

        let chunk: AVAudioFrameCount = AVAudioFrameCount(perSlice * 512)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw WaveformExtractor.ExtractError.emptyFile
        }
        var mono = [Float](repeating: 0, count: Int(chunk))
        var carry: [Float] = [] // leftover samples that didn't fill a slice

        while true {
            buffer.frameLength = 0
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }

            // Mix to mono.
            mono.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: data[0], count: frames)
                for ch in 1..<max(1, channels) {
                    vDSP_vadd(dst.baseAddress!, 1, data[ch], 1, dst.baseAddress!, 1, vDSP_Length(frames))
                }
                if channels > 1 {
                    var scale = 1 / Float(channels)
                    vDSP_vsmul(dst.baseAddress!, 1, &scale, dst.baseAddress!, 1, vDSP_Length(frames))
                }
            }
            var samples = carry + mono[0..<frames]
            let usable = (samples.count / perSlice) * perSlice
            carry = Array(samples[usable...])
            samples.removeLast(samples.count - usable)
            guard usable > 0 else { continue }

            let lowOut = lowFilter.apply(input: samples)
            let midOut = midFilter.apply(input: samples)
            let highOut = highFilter.apply(input: samples)
            appendRMS(lowOut, perSlice, into: &low)
            appendRMS(midOut, perSlice, into: &mid)
            appendRMS(highOut, perSlice, into: &high)
        }
        guard !low.isEmpty else { throw WaveformExtractor.ExtractError.emptyFile }
        return BandWaveform(low: low, mid: mid, high: high)
    }

    private static func appendRMS(_ signal: [Float], _ perSlice: Int, into out: inout [Float]) {
        signal.withUnsafeBufferPointer { ptr in
            var offset = 0
            while offset + perSlice <= ptr.count {
                var sum: Float = 0
                vDSP_svesq(ptr.baseAddress! + offset, 1, &sum, vDSP_Length(perSlice))
                out.append((sum / Float(perSlice)).squareRoot())
                offset += perSlice
            }
        }
    }

    // RBJ cookbook biquads, as [b0, b1, b2, a1, a2] normalized by a0.
    private static func lowPass(_ f: Double, _ sr: Double) -> [Double] {
        let w = 2 * Double.pi * f / sr, alpha = sin(w) / (2 * 0.7071), c = cos(w)
        let a0 = 1 + alpha
        return [(1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0]
    }

    private static func highPass(_ f: Double, _ sr: Double) -> [Double] {
        let w = 2 * Double.pi * f / sr, alpha = sin(w) / (2 * 0.7071), c = cos(w)
        let a0 = 1 + alpha
        return [(1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0]
    }

    private static func makeBiquad(_ sections: [[Double]]) -> vDSP.Biquad<Float> {
        vDSP.Biquad(coefficients: sections.flatMap { $0 }, channelCount: 1,
                    sectionCount: vDSP_Length(sections.count), ofType: Float.self)!
    }
}

/// Band waveforms on disk, next to the overview peaks.
nonisolated enum BandCache {
    private static func fileURL(for url: URL) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date else { return nil }
        let identity = "bands1|\(url.path)|\(size)|\(modified.timeIntervalSince1970)"
        let digest = Insecure.SHA1.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return WaveformDiskCache.directory.appendingPathComponent(digest + ".bands2")
    }

    static func exists(url: URL) -> Bool {
        fileURL(for: url).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Stored as 16-bit values (half the size; plenty for drawing):
    /// [count, low..., mid..., high...].
    // Format: [count: UInt32][scale: Float32][3*count UInt16, value = u/65535*scale].
    // (16-bit, like before, but portable: Float16 doesn't exist on Intel Macs.)
    static func load(url: URL) -> BandWaveform? {
        guard let file = fileURL(for: url), let data = try? Data(contentsOf: file),
              data.count >= 8 else { return nil }
        return data.withUnsafeBytes { raw -> BandWaveform? in
            let count = Int(raw.loadUnaligned(as: UInt32.self))
            let scale = raw.loadUnaligned(fromByteOffset: 4, as: Float32.self)
            guard raw.count - 8 == count * 3 * 2, scale.isFinite else { return nil }
            var values = [Float](repeating: 0, count: count * 3)
            let factor = scale / 65535
            for i in 0..<values.count {
                values[i] = Float(raw.loadUnaligned(fromByteOffset: 8 + i * 2, as: UInt16.self)) * factor
            }
            return BandWaveform(low: Array(values[0..<count]),
                                mid: Array(values[count..<2 * count]),
                                high: Array(values[2 * count..<3 * count]))
        }
    }

    static func store(_ waveform: BandWaveform, url: URL) {
        guard let file = fileURL(for: url) else { return }
        try? FileManager.default.createDirectory(at: WaveformDiskCache.directory, withIntermediateDirectories: true)
        let all = waveform.low + waveform.mid + waveform.high
        var scale = Float32(max(all.max() ?? 0, .leastNormalMagnitude))
        var data = Data(capacity: 8 + all.count * 2)
        var count = UInt32(waveform.count)
        data.append(Data(bytes: &count, count: 4))
        data.append(Data(bytes: &scale, count: 4))
        let quantized = all.map { UInt16(max(0, min(65535, ($0 / scale * 65535).rounded()))) }
        quantized.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        try? data.write(to: file, options: .atomic)
    }
}
