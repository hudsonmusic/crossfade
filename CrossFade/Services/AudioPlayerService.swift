import Accelerate
import AVFoundation
import Combine

/// Playback engine for the preview bar. Built on AVAudioEngine +
/// AVAudioPlayerNode (rather than the simpler AVAudioPlayer) specifically
/// so a tap can read real PCM buffers off the mixer for the live FFT
/// visualizer - AVAudioPlayer doesn't expose that. Public surface
/// (play/pause/seek/currentTime/duration) is kept the same as the old
/// AVAudioPlayer-based version so PreviewBar/WaveformView don't need to
/// change how they talk to this.
@MainActor
final class AudioPlayerService: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var loadError: String?
    /// Live magnitude levels (0...1) across `bandCount` log-spaced
    /// frequency bands, refreshed continuously while playing. Drives the
    /// visualizer in PreviewBar; stays at its last values when paused.
    @Published var levels: [Float] = Array(repeating: 0, count: AudioPlayerService.bandCount)

    nonisolated static let bandCount = 28
    nonisolated private static let fftLog2n: vDSP_Length = 11 // 2048-sample analysis window

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var audioFile: AVAudioFile?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var seekFrame: AVAudioFramePosition = 0
    private var timer: Timer?
    private let fftSetup: FFTSetup?

    init() {
        engine.attach(playerNode)
        fftSetup = vDSP_create_fftsetup(Self.fftLog2n, FFTRadix(kFFTRadix2))
    }

    deinit {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
    }

    func load(url: URL) {
        stop()
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            audioFile = file
            sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100
            totalFrames = file.length
            duration = Double(totalFrames) / sampleRate
            loadError = nil

            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            installTap(format: format)
            if !engine.isRunning {
                try engine.start()
            }
        } catch {
            audioFile = nil
            duration = 0
            loadError = error.localizedDescription
        }
    }

    func togglePlayPause() {
        guard audioFile != nil else { return }
        isPlaying ? pause() : play()
    }

    func seek(to time: TimeInterval) {
        guard audioFile != nil else { return }
        let wasPlaying = isPlaying
        playerNode.stop()
        seekFrame = AVAudioFramePosition(max(0, min(time, duration)) * sampleRate)
        currentTime = Double(seekFrame) / sampleRate
        if wasPlaying {
            scheduleSegment(from: seekFrame)
            playerNode.play()
            startTimer()
        }
    }

    func stop() {
        playerNode.stop()
        stopTimer()
        isPlaying = false
        currentTime = 0
        duration = 0
        seekFrame = 0
        totalFrames = 0
        audioFile = nil
        levels = Array(repeating: 0, count: Self.bandCount)
    }

    // MARK: - Playback

    private func play() {
        guard audioFile != nil else { return }
        if !playerNode.isPlaying {
            scheduleSegment(from: seekFrame)
        }
        playerNode.play()
        isPlaying = true
        startTimer()
    }

    private func pause() {
        seekFrame = currentFrame()
        playerNode.pause()
        isPlaying = false
        stopTimer()
    }

    private func scheduleSegment(from frame: AVAudioFramePosition) {
        guard let file = audioFile else { return }
        let remaining = AVAudioFrameCount(max(0, totalFrames - frame))
        guard remaining > 0 else { return }
        playerNode.scheduleSegment(file, startingFrame: frame, frameCount: remaining, at: nil) { [weak self] in
            Task { @MainActor [weak self] in self?.handleSegmentFinished() }
        }
    }

    private func handleSegmentFinished() {
        // scheduleSegment's completion handler also fires when a seek
        // stops the node early, so only treat this as "track ended" if
        // we're still meant to be playing and actually reached the end.
        guard isPlaying, currentFrame() >= totalFrames - 1 else { return }
        isPlaying = false
        stopTimer()
        seekFrame = totalFrames
        currentTime = duration
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard let lastRenderTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: lastRenderTime) else {
            return seekFrame
        }
        return seekFrame + playerTime.sampleTime
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    private func tick() {
        guard isPlaying else { return }
        let frame = currentFrame()
        currentTime = min(duration, Double(frame) / sampleRate)
        if frame >= totalFrames {
            handleSegmentFinished()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Live spectrum tap

    private func installTap(format: AVAudioFormat) {
        engine.mainMixerNode.removeTap(onBus: 0)
        let bufferSize: AVAudioFrameCount = 2048
        let setup = fftSetup
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { [weak self] buffer, _ in
            let bands = Self.computeBands(buffer: buffer, fftSetup: setup)
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.levels = bands
            }
        }
    }

    /// Runs on the audio render thread via the tap - pure math over the
    /// buffer's own copy of samples, no MainActor access here.
    nonisolated private static func computeBands(buffer: AVAudioPCMBuffer, fftSetup: FFTSetup?) -> [Float] {
        let n = 1 << Int(fftLog2n) // 2048
        guard let fftSetup, let channelData = buffer.floatChannelData else {
            return Array(repeating: 0, count: bandCount)
        }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return Array(repeating: 0, count: bandCount) }

        var samples = [Float](repeating: 0, count: n)
        let copyCount = min(frameCount, n)
        samples.withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.update(from: channelData[0], count: copyCount)
        }

        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        vDSP_vmul(samples, 1, window, 1, &samples, 1, vDSP_Length(n))

        var realp = [Float](repeating: 0, count: n / 2)
        var imagp = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)

        realp.withUnsafeMutableBufferPointer { realPtr in
            imagp.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                samples.withUnsafeBufferPointer { samplePtr in
                    samplePtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, fftLog2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }

        // Bucket into log-spaced bins (low end gets more resolution, like
        // an EQ display), each expressed in a rough dB range mapped to
        // 0...1 so quiet content still shows some movement.
        var bands = [Float](repeating: 0, count: bandCount)
        let usableBins = magnitudes.count
        for band in 0..<bandCount {
            let lowFrac = pow(Double(band) / Double(bandCount), 2.0)
            let highFrac = pow(Double(band + 1) / Double(bandCount), 2.0)
            let lowBin = max(1, Int(lowFrac * Double(usableBins)))
            let highBin = min(usableBins, max(lowBin + 1, Int(highFrac * Double(usableBins))))
            guard lowBin < highBin else { continue }
            var sum: Float = 0
            for i in lowBin..<highBin { sum += magnitudes[i] }
            let mean = sum / Float(highBin - lowBin)
            let magnitude = sqrt(max(mean, 0))
            let db = 20 * log10(max(magnitude, 0.0001))
            bands[band] = Float(max(0, min(1, (db + 60) / 60)))
        }
        return bands
    }
}
