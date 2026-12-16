import AVFoundation
import Combine
import Foundation

/// "Hear Mix": plays a transition the way it would sound in the set - a
/// couple of phrases of the outgoing track, the incoming one coming in at
/// the planned mix point, time-stretched to the outgoing BPM (pitch kept,
/// like key lock) so the beats line up, then a few bars of the new track
/// on its own. Its own little two-deck engine, separate from the main
/// player; files stream from where they live, nothing is copied.
@MainActor
final class TransitionPlayer: ObservableObject {
    static let shared = TransitionPlayer()

    @Published private(set) var isActive = false
    /// The incoming track of the mix being played.
    @Published private(set) var incomingId: String?
    @Published private(set) var outgoingTitle = ""
    @Published private(set) var incomingTitle = ""
    /// Seconds into the preview (whole seconds) and its length.
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var length: Double = 0
    /// When the incoming track's first beat lands, in preview seconds.
    @Published private(set) var dropAt: Double = 0
    /// e.g. "B stretched −2.4% to 124 BPM · no phrase data, mix point estimated"
    @Published private(set) var detail = ""
    @Published private(set) var error: String?

    private let engine = AVAudioEngine()
    private let deckA = AVAudioPlayerNode()
    private let deckB = AVAudioPlayerNode()
    private let pitchA = AVAudioUnitTimePitch()
    private let pitchB = AVAudioUnitTimePitch()
    private var timer: Timer?
    private var startHost: UInt64 = 0
    /// Volume plan, in preview seconds.
    private var bIn = 0.0, bFull = 0.0, aFadeStart = 0.0, aGone = 0.0

    private init() {
        for node in [deckA, deckB] as [AVAudioNode] { engine.attach(node) }
        engine.attach(pitchA)
        engine.attach(pitchB)
    }

    /// Plays the mix from `a` into `b`. Pauses the main player first.
    func preview(from a: Track, to b: Track, minBlendBars: Int) {
        stop()
        error = nil
        NotificationCenter.default.post(name: .transitionPreviewStarted, object: nil)

        guard !a.filePath.isEmpty, !b.filePath.isEmpty,
              let fileA = try? AVAudioFile(forReading: AudioURL.readable(URL(fileURLWithPath: a.filePath))),
              let fileB = try? AVAudioFile(forReading: AudioURL.readable(URL(fileURLWithPath: b.filePath))) else {
            error = "Can't open both files - is the USB plugged in?"
            return
        }

        let bpmA = a.bpm ?? 124
        // Stretch B to A's tempo when it's a sane amount (like a pitch
        // fader); otherwise play it as is.
        var rate = 1.0
        if let bpmB = b.bpm, bpmB > 0 {
            let r = bpmA / bpmB
            if abs(r - 1) <= 0.12 { rate = r }
        }

        let mix = SetTimeline.mixPoint(from: a, to: b, minBlendBars: minBlendBars)
        let bar = 240 / max(60, bpmA)
        let srA = fileA.processingFormat.sampleRate, srB = fileB.processingFormat.sampleRate
        let durA = Double(fileA.length) / srA
        let mixOut = min(mix.time, durA)

        // Two phrases (16 bars) of A on its own before B comes in.
        let aStart = max(0, mixOut - 16 * bar)
        // B's first beat lands on A's beat at the mix point.
        let leadB = SetTimeline.leadIn(b)
        var bNodeStart = (mixOut - aStart) - leadB / rate
        var bFileOffset = 0.0
        if bNodeStart < 0 { bFileOffset = -bNodeStart * rate; bNodeStart = 0 }
        let drop = mixOut - aStart

        let aEnd = min(durA, a.phrases?.last?.end ?? durA)
        let aEndT = aEnd - aStart
        let overlap = max(4 * bar, aEndT - drop)
        let total = min(aEndT + 8 * bar, drop + overlap + 8 * bar)

        // House-style blend: B rises over the first ~40% of the overlap,
        // A holds then fades out over the last ~40%.
        bIn = drop - min(2 * bar, drop)
        bFull = drop + overlap * 0.4
        aFadeStart = drop + overlap * 0.6
        aGone = drop + overlap

        engine.stop()
        engine.disconnectNodeOutput(deckA)
        engine.disconnectNodeOutput(deckB)
        engine.disconnectNodeOutput(pitchA)
        engine.disconnectNodeOutput(pitchB)
        engine.connect(deckA, to: pitchA, format: fileA.processingFormat)
        engine.connect(pitchA, to: engine.mainMixerNode, format: fileA.processingFormat)
        engine.connect(deckB, to: pitchB, format: fileB.processingFormat)
        engine.connect(pitchB, to: engine.mainMixerNode, format: fileB.processingFormat)
        pitchA.rate = 1
        pitchB.rate = Float(rate)

        let aFrame = AVAudioFramePosition(aStart * srA)
        let bFrame = AVAudioFramePosition(bFileOffset * srB)
        guard aFrame < fileA.length, bFrame < fileB.length else {
            error = "Mix point is past the end of the track."
            return
        }
        deckA.scheduleSegment(fileA, startingFrame: aFrame, frameCount: AVAudioFrameCount(fileA.length - aFrame), at: nil)
        deckB.scheduleSegment(fileB, startingFrame: bFrame, frameCount: AVAudioFrameCount(fileB.length - bFrame), at: nil)
        deckA.volume = 1
        deckB.volume = 0

        do {
            engine.prepare()
            try engine.start()
        } catch {
            self.error = "Couldn't start audio: \(error.localizedDescription)"
            return
        }

        // Both decks on the same clock, a moment from now.
        let now = mach_absolute_time()
        startHost = now + AVAudioTime.hostTime(forSeconds: 0.2)
        deckA.play(at: AVAudioTime(hostTime: startHost))
        deckB.play(at: AVAudioTime(hostTime: startHost + AVAudioTime.hostTime(forSeconds: bNodeStart)))

        isActive = true
        incomingId = b.id
        outgoingTitle = a.title
        incomingTitle = b.title
        elapsed = 0
        length = total
        dropAt = drop
        var notes: [String] = []
        if rate != 1 {
            notes.append(String(format: "%@ %+.1f%% to %.0f BPM", b.title, (rate - 1) * 100, bpmA))
        } else if let bpmB = b.bpm, abs(bpmB - bpmA) >= 0.5 {
            notes.append("BPMs too far apart to beatmatch")
        }
        if mix.estimated { notes.append("no phrase data - mix point estimated") }
        detail = notes.joined(separator: " · ")

        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        deckA.stop()
        deckB.stop()
        if engine.isRunning { engine.stop() }
        isActive = false
        incomingId = nil
    }

    private func tick() {
        let t = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: startHost)
        guard t < length else { stop(); return }
        let vb = ramp(t, from: bIn, to: bFull)
        let va = 1 - ramp(t, from: aFadeStart, to: aGone)
        // Gentle fade-out over the last bar of the preview.
        let tail = 1 - ramp(t, from: length - 2, to: length)
        deckA.volume = Float(va * tail)
        deckB.volume = Float(vb * tail)
        let whole = max(0, t.rounded(.down))
        if whole != elapsed { elapsed = whole }
    }

    /// 0 before `a`, 1 after `b`, a smooth S-curve in between.
    private func ramp(_ t: Double, from a: Double, to b: Double) -> Double {
        guard b > a else { return t >= b ? 1 : 0 }
        let x = min(1, max(0, (t - a) / (b - a)))
        return x * x * (3 - 2 * x)
    }
}

extension Notification.Name {
    /// The transition preview started: the main player should pause.
    static let transitionPreviewStarted = Notification.Name("transitionPreviewStarted")
}
