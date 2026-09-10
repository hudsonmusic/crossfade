import AVFoundation

/// Computes a downsampled peak-amplitude waveform from an audio file, for
/// drawing in WaveformView. Reads in bounded chunks (not the whole file at
/// once - a 5-8 minute track as float32 PCM would be tens of MB per track)
/// and runs off the main thread via a background queue + continuation,
/// same pattern as EngineBridge - Task.detached would risk starving
/// Swift concurrency's cooperative thread pool for this too.
enum WaveformExtractor {
    enum ExtractError: Error {
        case emptyFile
    }

    static func extractPeaks(url: URL, bucketCount: Int = 300) async throws -> [Float] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let peaks = try extractPeaksBlocking(url: url, bucketCount: bucketCount)
                    continuation.resume(returning: peaks)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func extractPeaksBlocking(url: URL, bucketCount: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let totalFrames = Int(file.length)
        guard totalFrames > 0, format.channelCount > 0 else { throw ExtractError.emptyFile }

        let samplesPerBucket = max(1, totalFrames / bucketCount)
        let chunkFrameCount: AVAudioFrameCount = 65536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrameCount) else {
            throw ExtractError.emptyFile
        }
        let channelCount = Int(format.channelCount)

        var peaks: [Float] = []
        peaks.reserveCapacity(bucketCount)
        var currentBucketPeak: Float = 0
        var samplesInCurrentBucket = 0

        while peaks.count < bucketCount {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunkFrameCount)
            let framesRead = Int(buffer.frameLength)
            if framesRead == 0 { break } // EOF

            guard let channelData = buffer.floatChannelData else { break }
            for i in 0..<framesRead {
                var sample: Float = 0
                for ch in 0..<channelCount {
                    sample = max(sample, abs(channelData[ch][i]))
                }
                currentBucketPeak = max(currentBucketPeak, sample)
                samplesInCurrentBucket += 1
                if samplesInCurrentBucket >= samplesPerBucket {
                    peaks.append(currentBucketPeak)
                    currentBucketPeak = 0
                    samplesInCurrentBucket = 0
                    if peaks.count >= bucketCount { break }
                }
            }
        }
        if samplesInCurrentBucket > 0 && peaks.count < bucketCount {
            peaks.append(currentBucketPeak)
        }
        return peaks
    }
}
