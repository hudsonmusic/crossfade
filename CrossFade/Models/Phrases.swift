import Foundation

/// One phrase from Rekordbox's phrase analysis (see engine/phrases.py).
struct Phrase: Codable, Hashable {
    /// Rekordbox's own label: "Intro", "Up", "Down", "Chorus", "Verse 2", "Outro", ...
    var label: String
    /// What it means for mixing: intro / build / drop / breakdown / groove / outro.
    var kind: String
    /// 1-based beat number where the phrase starts, and its length in beats.
    var startBeat: Int
    var beats: Int
    /// Start / end in seconds (from Rekordbox's beat grid).
    var start: Double
    var end: Double

    var bars: Int { beats / 4 }
    var endBeat: Int { startBeat + beats }
}

/// A suggested phrase-aligned blend from track A (playing) into track B,
/// as a house DJ would plan it: bring B in so its intro ends - and its
/// first main section lands - exactly as A's last phrase ends.
struct MixPlan: Hashable {
    /// Where to start B, in A's timeline (seconds into A, when beatmatched).
    var startInA: Double
    /// How many bars before A ends B starts (the length of B's intro).
    var barsBeforeEnd: Int
    /// Bars where both tracks play together over A's outro (the clean blend).
    var blendBars: Int
    /// What A is playing when B comes in ("Outro", "Chorus", ...).
    var aPhraseAtStart: String
    /// B's first phrase after its intro - what lands as A finishes.
    var bLandsOn: String?
    var warnings: [String]

    /// Plans the transition from `a` into `b`, or nil if either track has
    /// no phrase analysis.
    static func plan(from a: Track, to b: Track, minBlendBars: Int = 4) -> MixPlan? {
        let minBeats = max(4, minBlendBars * 4)
        guard let aPhrases = a.phrases, let bPhrases = b.phrases,
              let aLast = aPhrases.last, !bPhrases.isEmpty else { return nil }
        var warnings: [String] = []

        // A's outro: the trailing run of outro phrases.
        let aOutro = Array(aPhrases.reversed().prefix { $0.kind == "outro" })
        let outroBeats = aOutro.reduce(0) { $0 + $1.beats }
        if outroBeats == 0 {
            warnings.append("A has no outro - ends on \(aLast.label)")
        }

        // B's intro: the leading run of intro phrases.
        let bIntro = Array(bPhrases.prefix { $0.kind == "intro" })
        let introBeats = bIntro.reduce(0) { $0 + $1.beats }
        let bLandsOn = bPhrases.dropFirst(bIntro.count).first?.label
        if introBeats == 0 {
            warnings.append("B has no intro - starts on \(bPhrases[0].label)")
        } else if introBeats < 32 {
            warnings.append("B's intro is only \(introBeats / 4) bars")
        }

        // Beatmatched, B's intro takes `introBeats` of A's beats - so B
        // starts that many beats before A's last beat.
        let aEndBeat = aLast.endBeat
        let startBeat = max(aPhrases[0].startBeat, aEndBeat - max(introBeats, minBeats))
        let startInA = time(ofBeat: startBeat, in: aPhrases)
        let atStart = aPhrases.last { $0.startBeat <= startBeat } ?? aPhrases[0]

        if introBeats > outroBeats, outroBeats > 0 {
            warnings.append("B starts \((introBeats - outroBeats) / 4) bars before A's outro (over A's \(atStart.label))")
        }

        return MixPlan(
            startInA: startInA,
            barsBeforeEnd: max(introBeats, minBeats) / 4,
            blendBars: min(outroBeats, max(introBeats, minBeats)) / 4,
            aPhraseAtStart: atStart.label,
            bLandsOn: introBeats > 0 ? bLandsOn : nil,
            warnings: warnings
        )
    }

    /// Seconds at a beat number, interpolated within its phrase.
    private static func time(ofBeat beat: Int, in phrases: [Phrase]) -> Double {
        guard let phrase = phrases.last(where: { $0.startBeat <= beat }) ?? phrases.first else { return 0 }
        guard phrase.beats > 0 else { return phrase.start }
        let fraction = min(1, max(0, Double(beat - phrase.startBeat) / Double(phrase.beats)))
        return phrase.start + fraction * (phrase.end - phrase.start)
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "—" }
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}
