import Foundation

/// Asks the set view to open the bridge finder: from a track (nil = the
/// set's last track) to another, either already in the set (fill the gap
/// before it) or from the library (bridge to it, then add it).
struct BridgeRequest {
    var fromId: String?
    var toId: String
}

/// Finds the smoothest few tracks to get from one track to another -
/// "I'm in a dubby 122 groove, how do I get to this 126 peak track" -
/// stepping BPM, energy and the vibe gradually instead of jumping.
///
/// Beam search over the library: every step is scored on how well it
/// mixes from the one before (the same BPM/key/vibe cost as the set's
/// transition scores) and on how close it sits to where the bridge should
/// be by then (BPM and vibe interpolated from start to target), with the
/// last step also scored into the target.
enum BridgeFinder {
    struct Route: Identifiable, Hashable {
        var id: String { tracks.map(\.id).joined(separator: "|") }
        /// The tracks in between (not the endpoints).
        var tracks: [Track]
        /// Transition cost of each hop, start -> ... -> target.
        var hops: [Double]
        var total: Double

        /// Worst single hop - what a route is judged on first.
        var roughest: Double { hops.max() ?? 0 }
    }

    /// The best routes with `steps` tracks in between, most different
    /// from each other first. `pool` should exclude what's already in the set.
    static func routes(from a: Track, to b: Track, steps: Int, pool: [Track], count: Int = 3) -> [Route] {
        guard steps > 0 else { return [] }
        let candidates = prefilter(pool.filter { $0.id != a.id && $0.id != b.id && $0.bpm != nil }, a: a, b: b)
        guard candidates.count >= steps else { return [] }

        struct Beam { var path: [Int]; var hops: [Double]; var cost: Double }
        var beams = [Beam(path: [], hops: [], cost: 0)]
        let width = 80, branch = 24

        for step in 1...steps {
            let f = Double(step) / Double(steps + 1)
            var next: [Beam] = []
            for beam in beams {
                let prev = beam.path.last.map { candidates[$0] } ?? a
                var options: [(Int, Double, Double)] = []
                options.reserveCapacity(candidates.count)
                for (i, t) in candidates.enumerated() where !beam.path.contains(i) {
                    let hop = cost(prev, t)
                    options.append((i, hop, hop + 0.8 * drift(t, from: a, to: b, at: f)))
                }
                options.sort { $0.2 < $1.2 }
                for (i, hop, score) in options.prefix(branch) {
                    var path = beam.path; path.append(i)
                    var hops = beam.hops; hops.append(hop)
                    var total = beam.cost + score
                    if step == steps {
                        let last = cost(candidates[i], b)
                        hops.append(last)
                        total += last
                    }
                    next.append(Beam(path: path, hops: hops, cost: total))
                }
            }
            // Rank by the sum, but let a rough hop count extra - one
            // trainwreck spoils a bridge more than several OK mixes.
            next.sort { ($0.cost + ($0.hops.max() ?? 0)) < ($1.cost + ($1.hops.max() ?? 0)) }
            beams = Array(next.prefix(width))
        }

        // Pick distinct routes: each one shares at most half its tracks
        // with a route already chosen.
        var chosen: [Beam] = []
        for beam in beams {
            let set = Set(beam.path)
            let tooSimilar = chosen.contains { Set($0.path).intersection(set).count * 2 > steps }
            if !tooSimilar { chosen.append(beam) }
            if chosen.count == count { break }
        }
        return chosen.map { beam in
            Route(tracks: beam.path.map { candidates[$0] }, hops: beam.hops, total: beam.hops.reduce(0, +))
        }
    }

    /// Fewest steps that give a smooth bridge (every hop at least "OK"),
    /// trying 1 to 5; otherwise the steps whose worst hop is gentlest.
    static func autoSteps(from a: Track, to b: Track, pool: [Track]) -> Int {
        var best = (steps: 2, roughest: Double.infinity)
        for steps in 1...5 {
            guard let route = routes(from: a, to: b, steps: steps, pool: pool, count: 1).first else { continue }
            if route.roughest < 1.0 { return steps }
            if route.roughest < best.roughest - 0.15 { best = (steps, route.roughest) }
        }
        return best.steps
    }

    /// The same weighting as TransitionScore.composite, but tolerant of
    /// missing analysis (soft penalties instead of nil), like the engine's
    /// sequencer.
    static func cost(_ a: Track, _ b: Track) -> Double {
        let bpm = abs((a.bpm ?? 0) - (b.bpm ?? 0))
        let key = (a.key != nil && b.key != nil) ? a.key!.distance(to: b.key!) : 2.0
        let vibe = (a.vibe != nil && b.vibe != nil) ? a.vibe!.distance(to: b.vibe!) : 1.0
        return (bpm / 4.0) * 0.35 + key * 0.4 + vibe * 0.25
    }

    /// How far `t` is from where the bridge should be at fraction `f`.
    private static func drift(_ t: Track, from a: Track, to b: Track, at f: Double) -> Double {
        var d = 0.0
        if let ab = a.bpm, let bb = b.bpm, let tb = t.bpm {
            d += abs(tb - (ab + (bb - ab) * f)) / 4.0 * 0.5
        }
        // Walk the Camelot wheel from A's key toward B's, the short way
        // round, a step at a time.
        if let ak = a.key, let bk = b.key, let tk = t.key {
            var delta = bk.number - ak.number
            if delta > 6 { delta -= 12 } else if delta < -6 { delta += 12 }
            let target = Double(ak.number - 1) + Double(delta) * f
            var off = abs(Double(tk.number - 1) - target).truncatingRemainder(dividingBy: 12)
            off = min(off, 12 - off)
            // Mode: A's until halfway, then B's.
            let mode = f < 0.5 ? ak.isMajor : bk.isMajor
            d += off * 0.45 + (tk.isMajor == mode ? 0 : 0.3)
        }
        if let av = a.vibe, let bv = b.vibe {
            if let tv = t.vibe {
                let target = VibeProfile(
                    energy: av.energy + (bv.energy - av.energy) * f,
                    percussiveness: av.percussiveness + (bv.percussiveness - av.percussiveness) * f,
                    density: av.density + (bv.density - av.density) * f,
                    brightness: av.brightness + (bv.brightness - av.brightness) * f)
                d += tv.distance(to: target) * 1.2
            } else {
                d += 0.5
            }
        }
        return d
    }

    /// Keeps the search quick on big libraries: only tracks within reach
    /// of the BPM range being bridged.
    private static func prefilter(_ pool: [Track], a: Track, b: Track) -> [Track] {
        guard let ab = a.bpm, let bb = b.bpm else { return pool }
        let lo = min(ab, bb) - 6, hi = max(ab, bb) + 6
        let near = pool.filter { ($0.bpm ?? 0) >= lo && ($0.bpm ?? 0) <= hi }
        return near.count >= 5 ? near : pool
    }
}
