import SwiftUI

/// Rekordbox-style 3-band colors: lows blue, mids orange, highs cream.
nonisolated enum DeckColors {
    static let low = Color(red: 0.12, green: 0.45, blue: 1.0)
    static let mid = Color(red: 0.98, green: 0.58, blue: 0.12)
    static let high = Color(red: 1.0, green: 0.95, blue: 0.86)
    static let playhead = Color(red: 1.0, green: 0.2, blue: 0.25)
}

/// Beat positions from Rekordbox's phrase analysis: each phrase start is
/// an exact (beat, time) anchor on the track's grid, so bars line up with
/// the music even if the grid drifts. Tracks without phrase data have no
/// known downbeat, so they get no grid (better none than a wrong one).
struct BeatGrid {
    private let beats: [Double]
    private let times: [Double]
    let secondsPerBeat: Double

    init?(phrases: [Phrase]?, bpm: Double?) {
        guard let phrases, let first = phrases.first else { return nil }
        var b: [Double] = [], t: [Double] = []
        for phrase in phrases {
            b.append(Double(phrase.startBeat)); t.append(phrase.start)
        }
        if let last = phrases.last { b.append(Double(last.endBeat)); t.append(last.end) }
        let spb = bpm.flatMap { $0 > 0 ? 60 / $0 : nil }
            ?? (first.end - first.start) / Double(max(first.beats, 1))
        guard spb > 0 else { return nil }
        beats = b; times = t; secondsPerBeat = spb
    }

    /// 1-based fractional beat number at a time.
    func beat(at time: Double) -> Double {
        guard let i = times.lastIndex(where: { $0 <= time }) else {
            return beats[0] - (times[0] - time) / secondsPerBeat
        }
        guard i + 1 < times.count, times[i + 1] > times[i] else {
            return beats[i] + (time - times[i]) / secondsPerBeat
        }
        return beats[i] + (time - times[i]) / (times[i + 1] - times[i]) * (beats[i + 1] - beats[i])
    }

    func time(ofBeat beat: Double) -> Double {
        guard let i = beats.lastIndex(where: { $0 <= beat }) else {
            return times[0] - (beats[0] - beat) * secondsPerBeat
        }
        guard i + 1 < beats.count, beats[i + 1] > beats[i] else {
            return times[i] + (beat - beats[i]) * secondsPerBeat
        }
        return times[i] + (beat - beats[i]) / (beats[i + 1] - beats[i]) * (times[i + 1] - times[i])
    }

    /// "42.1" - bar 42, beat 1 - like the CDJ / Rekordbox counter.
    func barLabel(at time: Double) -> String {
        let b = Int(floor(beat(at: time))) - 1
        guard b >= 0 else { return "-" }
        return "\(b / 4 + 1).\(b % 4 + 1)"
    }
}

/// The zoomed, scrolling deck waveform: playhead fixed in the middle, the
/// track moving under it, bar lines and phrase markers on the grid.
/// Drag to scrub. Redrawn every display frame while playing, from the
/// audio engine's exact position, so it scrolls perfectly smoothly.
struct ScrollingWaveformView: View {
    let bands: BandWaveform?
    let grid: BeatGrid?
    let phrases: [Phrase]
    var mix: MixPins? = nil
    let duration: Double
    let isPlaying: Bool
    /// Published time (used when paused, so seeks redraw).
    let currentTime: Double
    let timeNow: () -> Double
    @Binding var zoomBars: Int
    var onSeek: (Double) -> Void

    @State private var dragStart: Double?
    @State private var dragTime: Double?

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1 / 120, paused: !isPlaying)) { _ in
                let now = dragTime ?? (isPlaying ? timeNow() : currentTime)
                Canvas { context, size in
                    draw(&context, size, now: now)
                }
                .overlay(alignment: .top) {
                    if let grid {
                        Text("\(grid.barLabel(at: now)) Bars")
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.black.opacity(0.55)))
                            .offset(y: 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let start = dragStart ?? (isPlaying ? timeNow() : currentTime)
                        dragStart = start
                        let t = start - Double(value.translation.width) * secondsPerPoint(geo.size.width)
                        dragTime = max(0, min(duration, t))
                    }
                    .onEnded { _ in
                        if let t = dragTime { onSeek(t) }
                        dragStart = nil
                        // Keep showing the drag position until the seek lands.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { dragTime = nil }
                    }
            )
        }
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) { zoomControls.padding(6) }
    }

    private var zoomControls: some View {
        VStack(spacing: 4) {
            zoomButton("plus.magnifyingglass") { zoomBars = max(2, zoomBars / 2) }
            Button("RST") { zoomBars = 16 }
                .buttonStyle(.plain)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
            zoomButton("minus.magnifyingglass") { zoomBars = min(64, zoomBars * 2) }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.5)))
    }

    private func zoomButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.25)) { action() } }) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func secondsPerPoint(_ width: CGFloat) -> Double {
        let spb = grid?.secondsPerBeat ?? 0.48
        return Double(zoomBars * 4) * spb / Double(max(width, 1))
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, now: Double) {
        let spp = secondsPerPoint(size.width)
        let center = size.width / 2
        let mid = size.height / 2
        let half = mid - 6

        // Waveform: three layered mirrored shapes.
        if let bands {
            // Columns sit at fixed points on the song's timeline (not at
            // fixed screen pixels), so as the track scrolls each column
            // keeps the same slices and just slides - no shimmer. The
            // column width follows the zoom.
            let step: CGFloat = 1
            let columnSeconds = Double(step) * spp
            let firstColumn = floor((now - Double(center) * spp) / columnSeconds) - 1
            let lastColumn = ceil((now + Double(size.width - center) * spp) / columnSeconds) + 1
            var lowPath = Path(), midPath = Path(), highPath = Path()
            var tops: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [] // x, l, m, h
            var column = firstColumn
            while column <= lastColumn {
                let t = column * columnSeconds
                if t >= 0, t <= duration {
                    let a = Int((t * BandWaveform.rate).rounded(.down))
                    let b = Int(((t + columnSeconds) * BandWaveform.rate).rounded(.down))
                    if let (l, m, h) = bands.column(from: a, to: b) {
                        let x = center + CGFloat((t - now) / spp)
                        tops.append((x, CGFloat(l), CGFloat(m), CGFloat(h)))
                    }
                }
                column += 1
            }
            func shape(_ path: inout Path, _ pick: ((CGFloat, CGFloat, CGFloat, CGFloat)) -> CGFloat) {
                guard let first = tops.first else { return }
                path.move(to: CGPoint(x: first.0, y: mid))
                for c in tops { path.addLine(to: CGPoint(x: c.0, y: mid - max(0.5, pick(c) * half))) }
                for c in tops.reversed() { path.addLine(to: CGPoint(x: c.0, y: mid + max(0.5, pick(c) * half))) }
                path.closeSubpath()
            }
            shape(&lowPath) { $0.1 }
            shape(&midPath) { $0.2 }
            shape(&highPath) { $0.3 }
            context.fill(lowPath, with: .color(DeckColors.low))
            context.fill(midPath, with: .color(DeckColors.mid))
            context.fill(highPath, with: .color(DeckColors.high))
        }

        // Beat grid and phrase markers.
        if let grid {
            let startTime = now - Double(center) * spp
            let endTime = now + Double(size.width - center) * spp
            let phraseStarts = Dictionary(phrases.map { ($0.startBeat, $0) }, uniquingKeysWith: { a, _ in a })
            var beat = floor(grid.beat(at: max(0, startTime)))
            let lastBeat = ceil(grid.beat(at: min(duration, endTime)))
            let beatSpacing = grid.secondsPerBeat / spp
            while beat <= lastBeat {
                let t = grid.time(ofBeat: beat)
                let x = center + CGFloat((t - now) / spp)
                let n = Int(beat)
                if n >= 1, t >= 0, t <= duration {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0)); line.addLine(to: CGPoint(x: x, y: size.height))
                    if let phrase = phraseStarts[n] {
                        context.stroke(line, with: .color(DeckColors.playhead.opacity(0.85)), lineWidth: 1.5)
                        triangle(&context, x: x, top: true, color: DeckColors.playhead)
                        triangle(&context, x: x, top: false, height: size.height, color: DeckColors.playhead)
                        context.draw(Text(phrase.label).font(.system(size: 9, weight: .bold)).foregroundStyle(phrase.color),
                                     at: CGPoint(x: x + 4, y: 9), anchor: .leading)
                    } else if (n - 1) % 4 == 0 {
                        context.stroke(line, with: .color(.white.opacity(0.32)), lineWidth: 1)
                        triangle(&context, x: x, top: true, color: .white.opacity(0.55), small: true)
                    } else if beatSpacing > 6 {
                        var tick = Path()
                        tick.move(to: CGPoint(x: x, y: 0)); tick.addLine(to: CGPoint(x: x, y: 6))
                        tick.move(to: CGPoint(x: x, y: size.height - 6)); tick.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(tick, with: .color(.white.opacity(0.3)), lineWidth: 1)
                    }
                }
                beat += 1
            }
        }

        // Mix points from the open set: the next track's entry, and where
        // the previous track has finished.
        if let mix {
            let startTime = now - Double(center) * spp
            let endTime = now + Double(size.width - center) * spp
            func x(_ t: Double) -> CGFloat { center + CGFloat((t - now) / spp) }
            if let end = mix.overlapEnd, end > startTime {
                let right = min(size.width, x(end))
                context.fill(Path(CGRect(x: 0, y: 0, width: max(0, right), height: size.height)),
                             with: .color(.white.opacity(0.06)))
                if end < endTime {
                    var line = Path()
                    line.move(to: CGPoint(x: right, y: 0)); line.addLine(to: CGPoint(x: right, y: size.height))
                    context.stroke(line, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    context.draw(Text("PREV OUT").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white.opacity(0.6)),
                                 at: CGPoint(x: right - 4, y: size.height - 8), anchor: .trailing)
                }
            }
            if let out = mix.mixOut, out < endTime {
                let left = max(0, x(out))
                context.fill(Path(CGRect(x: left, y: 0, width: size.width - left, height: size.height)),
                             with: .color(Theme.accent.opacity(0.13)))
                if out > startTime {
                    var line = Path()
                    line.move(to: CGPoint(x: left, y: 0)); line.addLine(to: CGPoint(x: left, y: size.height))
                    context.stroke(line, with: .color(Theme.accent), lineWidth: 2)
                    let label = "MIX ▸ " + (mix.nextTitle ?? "next")
                    context.draw(Text(label).font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.accent),
                                 at: CGPoint(x: left + 5, y: size.height - 8), anchor: .leading)
                }
            }
        }

        // Fixed playhead.
        var head = Path()
        head.move(to: CGPoint(x: center, y: 0)); head.addLine(to: CGPoint(x: center, y: size.height))
        context.stroke(head, with: .color(DeckColors.playhead.opacity(0.35)), lineWidth: 6)
        context.stroke(head, with: .color(DeckColors.playhead), lineWidth: 2)
    }

    private func triangle(_ context: inout GraphicsContext, x: CGFloat, top: Bool, height: CGFloat = 0,
                          color: Color, small: Bool = false) {
        let w: CGFloat = small ? 3 : 4.5, h: CGFloat = small ? 4 : 6
        var p = Path()
        if top {
            p.move(to: CGPoint(x: x - w, y: 0)); p.addLine(to: CGPoint(x: x + w, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
        } else {
            p.move(to: CGPoint(x: x - w, y: height)); p.addLine(to: CGPoint(x: x + w, y: height)); p.addLine(to: CGPoint(x: x, y: height - h))
        }
        p.closeSubpath()
        context.fill(p, with: .color(color))
    }
}

/// Whole-track 3-band overview: played part dimmed, the zoomed window
/// outlined, click or drag to jump anywhere.
struct BandOverviewView: View {
    let trackID: String
    let bands: BandWaveform?
    let duration: Double
    let progress: Double
    /// Seconds shown in the zoomed view, to outline that window.
    let windowSeconds: Double
    var onSeek: (Double) -> Void

    @State private var columns: [(Float, Float, Float)] = []
    @State private var columnsFor: Int = -1

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard !columns.isEmpty else { return }
                let mid = size.height / 2, half = mid - 1
                let w = size.width / CGFloat(columns.count)
                let playedX = CGFloat(progress) * size.width
                for (i, c) in columns.enumerated() {
                    let x = CGFloat(i) * w
                    let played = x < playedX
                    let o = played ? 0.38 : 1.0
                    for (value, color) in [(c.0, DeckColors.low), (c.1, DeckColors.mid), (c.2, DeckColors.high)] {
                        let h = max(0.5, CGFloat(value) * half)
                        context.fill(Path(CGRect(x: x, y: mid - h, width: max(1, w), height: h * 2)),
                                     with: .color(color.opacity(o)))
                    }
                }
                if duration > 0 {
                    let ww = CGFloat(windowSeconds / duration) * size.width
                    let rect = CGRect(x: playedX - ww / 2, y: 0.5, width: ww, height: size.height - 1)
                    context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white.opacity(0.35)), lineWidth: 1)
                }
                var head = Path()
                head.move(to: CGPoint(x: playedX, y: 0)); head.addLine(to: CGPoint(x: playedX, y: size.height))
                context.stroke(head, with: .color(DeckColors.playhead), lineWidth: 1.5)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                guard geo.size.width > 0 else { return }
                onSeek(max(0, min(1, value.location.x / geo.size.width)) * duration)
            })
            .onAppear { buildColumns(width: geo.size.width) }
            .onChange(of: geo.size.width) { _, w in buildColumns(width: w) }
            .onChange(of: trackID) { _, _ in columnsFor = -1; columns = []; buildColumns(width: geo.size.width) }
            .onChange(of: bands?.count) { _, _ in columnsFor = -1; buildColumns(width: geo.size.width) }
        }
    }

    /// Downsample once per track / width, not on every redraw.
    private func buildColumns(width: CGFloat) {
        let count = max(50, Int(width / 1.5))
        guard let bands, bands.count > 0, count != columnsFor else {
            if bands == nil { columns = [] }
            return
        }
        columnsFor = count
        let per = Double(bands.count) / Double(count)
        let raw = (0..<count).compactMap { i in
            bands.column(from: Int(Double(i) * per), to: Int(Double(i + 1) * per), average: true)
        }
        // Averages sit lower than peaks: stretch so the loudest part of
        // the track fills the overview's height.
        let peak = max(0.05, raw.map { max($0.0, $0.1, $0.2) }.max() ?? 1)
        columns = raw.map { ($0.0 / peak, $0.1 / peak, $0.2 / peak) }
    }
}
