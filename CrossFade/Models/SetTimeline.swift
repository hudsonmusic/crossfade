import Foundation

/// The set as it would actually play: each track comes in at the
/// phrase-aligned mix point of the one before it (see `MixPlan`), so the
/// tracks overlap and the set is shorter than its tracks end to end.
/// Tempo changes from beatmatching are ignored - a few percent at most.
struct SetTimeline {
    struct Slot {
        /// When this track's file starts, in seconds into the set.
        var start: Double
        /// Seconds into this track where the next one comes in
        /// (its first beat lands here). nil for the last track.
        var mixOut: Double?
        /// The mix point is a bar-count guess (no phrase analysis), not a
        /// phrase-aligned plan.
        var estimated = false
    }

    let slots: [Slot]
    /// From the first track's start to the last track's end.
    let length: Double
    /// Every track played start to finish, for comparison.
    let endToEnd: Double

    /// Time saved by playing tracks over each other during the mixes.
    var overlap: Double { max(0, endToEnd - length) }

    /// "2h 05m of music − 23m of mixing overlap (14 mixes) ≈ 1h 42m"
    var breakdown: String {
        let mixes = max(0, slots.count - 1)
        guard mixes > 0 else { return "One track: \(formatSetLength(length))" }
        let guesses = slots.filter(\.estimated).count
        var text = "\(formatSetLength(endToEnd)) of music − \(overlap < 60 ? "\(Int(overlap.rounded()))s" : formatSetLength(overlap)) of mixing overlap (\(mixes) mix\(mixes == 1 ? "" : "es")) ≈ \(formatSetLength(length))"
        if guesses > 0 { text += " · \(guesses) mix point\(guesses == 1 ? "" : "s") estimated" }
        return text
    }

    init(tracks: [Track], minBlendBars: Int) {
        var slots: [Slot] = []
        var start = 0.0
        for (i, track) in tracks.enumerated() {
            var slot = Slot(start: start)
            if i + 1 < tracks.count {
                let next = tracks[i + 1]
                let mix = Self.mixPoint(from: track, to: next, minBlendBars: minBlendBars)
                slot.mixOut = mix.time
                slot.estimated = mix.estimated
                // The next file starts a little before its first beat.
                start += max(0, mix.time - Self.leadIn(next))
            }
            slots.append(slot)
        }
        self.slots = slots
        let last = tracks.last?.durationSeconds ?? 0
        length = tracks.isEmpty ? 0 : (slots.last?.start ?? 0) + last
        endToEnd = tracks.compactMap(\.durationSeconds).reduce(0, +)
    }

    /// Where `b` comes in, in seconds into `a`: the phrase-aligned plan
    /// when both tracks have phrase analysis, otherwise 32 bars from the
    /// end (a common house blend length).
    static func mixPoint(from a: Track, to b: Track, minBlendBars: Int) -> (time: Double, estimated: Bool) {
        if let plan = MixPlan.plan(from: a, to: b, minBlendBars: minBlendBars) {
            return (plan.startInA, false)
        }
        let duration = a.durationSeconds ?? 0
        let secondsPerBar = 240 / max(60, a.bpm ?? 124)
        return (max(duration * 0.5, duration - 32 * secondsPerBar), true)
    }

    /// Seconds before a track's first beat (silence or pickup).
    static func leadIn(_ track: Track) -> Double {
        max(0, track.phrases?.first?.start ?? 0)
    }

    /// How far into `b` the previous track `a` is still playing (where
    /// `a`'s last phrase ends, in `b`'s time), given `a`'s mix point.
    static func overlapEnd(from a: Track, mixOut: Double, into b: Track) -> Double {
        let aEnd = a.phrases?.last?.end ?? a.durationSeconds ?? mixOut
        return max(0, aEnd - mixOut + leadIn(b))
    }
}

/// "1:02:10" / "12:34"
func formatSetTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "—" }
    let total = Int(seconds.rounded())
    return total >= 3600
        ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        : String(format: "%d:%02d", total / 60, total % 60)
}

/// "1h 42m" / "48m"
func formatSetLength(_ seconds: Double) -> String {
    guard seconds > 0 else { return "—" }
    let minutes = Int((seconds / 60).rounded())
    return minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "\(minutes)m"
}
