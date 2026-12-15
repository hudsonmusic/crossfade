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
    /// Live spectrum for the visualizer. Deliberately NOT @Published:
    /// the visualizer reads it on its own display-synced timeline, so
    /// ~20 spectrum updates a second don't re-render the whole player.
    let meter = LevelMeter(count: AudioPlayerService.bandCount)

    nonisolated static let bandCount = 32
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
            let file = try AVAudioFile(forReading: AudioURL.readable(url))
            let format = file.processingFormat
            audioFile = file
            sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100
            totalFrames = file.length
            duration = Double(totalFrames) / sampleRate
            loadError = nil

            meter.precompute(url: url)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            installTap()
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
        lastSmoothTime = 0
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
        meter.reset()
    }

    /// Exact playhead right now, straight from the audio engine - for
    /// views that animate every display frame (the scrolling deck
    /// waveform), smoother than the 30 Hz `currentTime`.
    func timeNow() -> TimeInterval {
        guard audioFile != nil else { return 0 }
        guard isPlaying else { return currentTime }
        // The engine's render clock only advances once per audio buffer
        // (~11 ms) - coarser than a 120 Hz display, so reading it directly
        // made the scrolling waveform hold, then hop. Extrapolate from the
        // last render with the host clock for a continuous position, and
        // never step backwards.
        guard let render = playerNode.lastRenderTime, render.isHostTimeValid,
              let playerTime = playerNode.playerTime(forNodeTime: render) else {
            return min(duration, Double(currentFrame()) / sampleRate)
        }
        let renderSeconds = Double(seekFrame + playerTime.sampleTime) / sampleRate
        let sinceRender = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            - AVAudioTime.seconds(forHostTime: render.hostTime)
        var t = renderSeconds + max(0, min(0.05, sinceRender))
        if t < lastSmoothTime, lastSmoothTime - t < 0.05 { t = lastSmoothTime }
        lastSmoothTime = t
        return min(duration, t)
    }

    private var lastSmoothTime: TimeInterval = 0

    // MARK: - Playback

    private func play() {
        guard audioFile != nil else { return }
        if seekFrame >= totalFrames - 1 { seekFrame = 0 } // finished: start over
        // Always a fresh segment from exactly where we paused/seeked: the
        // node was stopped (not paused), so its clock restarts at 0 and
        // currentFrame() = seekFrame + time played since.
        scheduleSegment(from: seekFrame)
        playerNode.play()
        lastSmoothTime = 0
        isPlaying = true
        startTimer()
    }

    /// Pause = remember the exact frame, then stop the node. (Using the
    /// node's own pause() and then scheduling again on resume queued a
    /// second copy and double-counted the played time, so the playhead
    /// jumped ahead.)
    private func pause() {
        let frame = currentFrame()
        isPlaying = false   // before stop(): its completion callback must not read as "track ended"
        stopTimer()
        playerNode.stop()
        seekFrame = min(frame, totalFrames)
        currentTime = Double(seekFrame) / sampleRate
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
        let now = min(duration, Double(frame) / sampleRate)
        // Publish only when the displayed second changes: every publish
        // rebuilds everything observing the player. Smooth playheads read
        // timeNow() in their own TimelineView instead.
        if Int(now) != Int(currentTime) || now < currentTime { currentTime = now }
        if frame >= totalFrames {
            handleSegmentFinished()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Live spectrum tap

    /// The tap sits on the mixer's *output*, which runs at the output
    /// device's format - not the track's. Passing the track's format
    /// crashed (uncaught AVAudioEngine exception) whenever a track with a
    /// different sample rate or channel count was loaded while the engine
    /// was already running. nil = use the bus's own format, always valid.
    private func installTap() {
        engine.mainMixerNode.removeTap(onBus: 0)
        let bufferSize: AVAudioFrameCount = 2048
        let setup = fftSetup
        let meter = meter
        let analyzer = SpectrumAnalyzer(fftSetup: setup)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { buffer, _ in
            // macOS delivers tap buffers in ~100 ms chunks. One spectrum
            // per chunk made the visualizer feel sluggish, so analyze the
            // chunk every 512 samples (~12 ms) and let the meter play
            // those frames out in step with the audio.
            let sampleRate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 44100
            let spectra = analyzer.process(buffer)
            meter.push(spectra, interval: Double(SpectrumAnalyzer.hop) / sampleRate)
        }
    }

    /// Runs on the audio render thread via the tap - pure math over the
    /// buffer's own copy of samples, no MainActor access here.
    /// One spectrum from `n` contiguous mono samples (already windowed).
    nonisolated static func computeBands(windowed samples: [Float], sampleRate: Double, fftSetup: FFTSetup?) -> [Float] {
        let n = 1 << Int(fftLog2n) // 2048
        guard let fftSetup, samples.count == n else { return Array(repeating: -100, count: bandCount) }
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

        // Log-spaced bands from 30 Hz to 16 kHz (like an EQ display), in
        // dB relative to full scale. A +3 dB/octave tilt compensates for
        // music having far more energy in the lows, so hats and vocals
        // move the bars too, not just the kick. Gain/range is handled by
        // the visualizer's auto-level, not here.
        var bands = [Float](repeating: -100, count: bandCount)
        let binHz = sampleRate / Double(n)
        let usableBins = magnitudes.count
        let lowHz = 30.0, highHz = min(16000.0, sampleRate / 2)
        // zrip output is scaled by 2, and a Hann window halves amplitude.
        let ampScale = Float(4.0 / Double(n))
        for band in 0..<bandCount {
            let f0 = lowHz * pow(highHz / lowHz, Double(band) / Double(bandCount))
            let f1 = lowHz * pow(highHz / lowHz, Double(band + 1) / Double(bandCount))
            let lowBin = max(1, Int(f0 / binHz))
            let highBin = min(usableBins, max(lowBin + 1, Int(f1 / binHz)))
            guard lowBin < highBin else { continue }
            var peak: Float = 0
            magnitudes.withUnsafeBufferPointer {
                vDSP_maxv($0.baseAddress! + lowBin, 1, &peak, vDSP_Length(highBin - lowBin))
            }
            let amplitude = peak.squareRoot() * ampScale
            let center = (f0 * f1).squareRoot()
            bands[band] = 20 * log10(max(amplitude, 1e-6)) + Float(3 * log2(center / 1000))
        }
        return bands
    }
}

/// Latest spectrum (dB per band) handed from the audio thread to the
/// visualizer. Lock-protected; read every display frame.
nonisolated final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var current: [Float]
    /// Spectra waiting to be shown, each with the time it's due.
    private var queue: [(due: TimeInterval, values: [Float])] = []

    init(count: Int) { current = Array(repeating: -100, count: count) }

    /// A chunk's spectra, one every `interval` seconds starting now.
    func push(_ frames: [[Float]], interval: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        // A new chunk supersedes anything still queued from the last one.
        if let pending = queue.last?.values { current = pending }
        queue = frames.enumerated().map { (now + Double($0.offset) * interval, $0.element) }
    }

    func reset() {
        lock.lock(); queue = []; current = Array(repeating: -100, count: current.count); lock.unlock()
    }

    // MARK: Precomputed spectrum (exact sync)
    //
    // The live tap only receives audio ~100 ms after it's rendered, so a
    // tap-driven display trails the sound. Instead the whole track is
    // analyzed once in the background (well under a second; memory only,
    // ~4 MB for a 6-minute song) and the visualizer looks up the spectrum
    // at the exact playhead position. The tap fills in until it's ready.

    private var timeline: [[Float]] = []
    private var timelineHop: TimeInterval = 0
    private var generation = 0

    func precompute(url: URL) {
        lock.lock(); generation += 1; let gen = generation; timeline = []; lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let file = try? AVAudioFile(forReading: AudioURL.readable(url)),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else { return }
            let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))
            defer { if let setup { vDSP_destroy_fftsetup(setup) } }
            let analyzer = SpectrumAnalyzer(fftSetup: setup)
            var frames: [[Float]] = []
            frames.reserveCapacity(Int(file.length) / SpectrumAnalyzer.hop + 1)
            while true {
                // Stop early if another track was loaded meanwhile.
                if frames.count % 512 == 0, self?.isCurrent(gen) != true { return }
                buffer.frameLength = 0
                do { try file.read(into: buffer, frameCount: 16384) } catch { break }
                guard buffer.frameLength > 0 else { break }
                frames += analyzer.process(buffer)
            }
            let hop = Double(SpectrumAnalyzer.hop) / file.processingFormat.sampleRate
            self?.install(frames, hop: hop, generation: gen)
        }
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return gen == generation
    }

    private func install(_ frames: [[Float]], hop: TimeInterval, generation gen: Int) {
        lock.lock(); defer { lock.unlock() }
        guard gen == generation else { return }
        timeline = frames
        timelineHop = hop
    }

    /// Spectrum at a playback position, if the track has been analyzed.
    func spectrum(at time: TimeInterval) -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        guard !timeline.isEmpty, timelineHop > 0 else { return nil }
        // Spectrum k covers the window ending at (k+1) hops.
        let index = Int(time / timelineHop)
        return timeline[max(0, min(timeline.count - 1, index))]
    }

    /// The spectrum for this moment: the latest frame that's due.
    var snapshot: (values: [Float], stamp: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        while let first = queue.first, first.due <= now {
            current = first.values
            queue.removeFirst()
        }
        return (current, 0)
    }
}

/// Turns tap buffers into a steady stream of spectra, one every `hop`
/// samples. Keeps the last `n` samples of the previous buffer so every
/// analysis window is full (no dip at the start of each chunk). Tap
/// callbacks are serial, so no locking is needed.
nonisolated final class SpectrumAnalyzer: @unchecked Sendable {
    static let hop = 512
    private let n = 2048
    private let fftSetup: FFTSetup?
    private let window: [Float]
    private var history: [Float]

    init(fftSetup: FFTSetup?) {
        self.fftSetup = fftSetup
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = w
        history = [Float](repeating: 0, count: n)
    }

    func process(_ buffer: AVAudioPCMBuffer) -> [[Float]] {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return [] }
        let sampleRate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 44100
        let channels = Int(buffer.format.channelCount)

        // Mono mix of this chunk, appended to the tail of the last one.
        var mono = [Float](repeating: 0, count: frames)
        mono.withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.update(from: data[0], count: frames)
            if channels > 1 {
                vDSP_vadd(dst.baseAddress!, 1, data[1], 1, dst.baseAddress!, 1, vDSP_Length(frames))
                var half: Float = 0.5
                vDSP_vsmul(dst.baseAddress!, 1, &half, dst.baseAddress!, 1, vDSP_Length(frames))
            }
        }
        let all = history + mono
        var spectra: [[Float]] = []
        var end = n + Self.hop
        while end <= all.count {
            var windowed = [Float](repeating: 0, count: n)
            all.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress! + (end - n), 1, window, 1, &windowed, 1, vDSP_Length(n))
            }
            spectra.append(AudioPlayerService.computeBands(windowed: windowed, sampleRate: sampleRate, fftSetup: fftSetup))
            end += Self.hop
        }
        // Keep exactly the samples not yet consumed plus a full window.
        history = Array(all[(end - Self.hop - n)...])
        return spectra
    }
}
