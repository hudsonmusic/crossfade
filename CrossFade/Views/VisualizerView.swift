import SwiftUI

/// Live spectrum from the real audio (FFT on the playing output).
///
/// Why it used to sit at "full": raw FFT magnitudes were mapped to dB
/// without normalizing, so every band read far above the display range.
/// Now bands arrive in true dBFS and are auto-leveled against a running
/// ceiling with headroom, so loud and quiet tracks both move - and a
/// drop visibly hits harder than a breakdown. Bars rise fast and fall
/// smoothly (attack/release like a hardware meter), with falling peak
/// caps and a soft glow, animated on the display's own frame clock.
struct VisualizerView: View {
    let meter: LevelMeter
    let isActive: Bool
    /// Exact playhead, for looking up the precomputed spectrum.
    var timeNow: (() -> Double)? = nil
    var barCount = 24
    @State private var state = VisualizerState()
    @State private var frozen = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: frozen)) { timeline in
            Canvas { context, size in
                let live = timeNow.flatMap { meter.spectrum(at: $0()) }
                state.step(to: timeline.date, spectrum: live ?? meter.snapshot.values, active: isActive, bars: barCount)
                draw(&context, size)
            }
        }
        .onAppear { frozen = !isActive }
        .task(id: isActive) {
            if isActive {
                frozen = false
            } else {
                // Let the bars glide down, then stop redrawing.
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled { frozen = true }
            }
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let n = state.display.count
        guard n > 0 else { return }
        let slot = size.width / CGFloat(n)
        let barWidth = max(1.5, slot * 0.62)
        let mid = size.height / 2
        let maxHalf = mid - 2

        if Self.palette.count != n {
            Self.palette = (0..<n).map { Self.color(at: Double($0) / Double(max(n - 1, 1))) }
        }
        let palette = Self.palette
        func bars(in ctx: inout GraphicsContext, glow: Bool) {
            for i in 0..<n {
                let level = CGFloat(state.display[i])
                let half = max(1, level * maxHalf)
                let x = CGFloat(i) * slot + (slot - barWidth) / 2
                let rect = CGRect(x: x, y: mid - half, width: barWidth, height: half * 2)
                let color = palette[i]
                ctx.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                         with: .color(color.opacity(glow ? 0.55 : 0.35 + 0.65 * Double(level))))
                if !glow {
                    let peak = CGFloat(state.peaks[i]) * maxHalf
                    if peak > half + 1.5 {
                        for y in [mid - peak - 1, mid + peak] {
                            ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: barWidth, height: 1.4), cornerRadius: 0.7),
                                     with: .color(color.opacity(0.9)))
                        }
                    }
                }
            }
        }
        context.drawLayer { glowLayer in
            glowLayer.addFilter(.blur(radius: 5))
            bars(in: &glowLayer, glow: true)
        }
        bars(in: &context, glow: false)
    }

    /// Bar colors, computed once per bar count instead of every frame.
    @MainActor private static var palette: [Color] = []

    /// Accent -> pink -> orange across the spectrum (lows to highs).
    static func color(at t: Double) -> Color {
        let pink = Color(red: 1.0, green: 0.36, blue: 0.62)
        let orange = Color(red: 1.0, green: 0.6, blue: 0.24)
        return t < 0.5 ? Theme.mix(Theme.accent, pink, t * 2) : Theme.mix(pink, orange, (t - 0.5) * 2)
    }
}

/// Smoothing state, advanced once per display frame.
final class VisualizerState {
    var display: [Float] = []
    var peaks: [Float] = []
    private var holds: [Double] = []
    private var ceiling: Float = -30
    private var last: Date?

    func step(to now: Date, spectrum raw: [Float], active: Bool, bars: Int) {
        if display.count != bars {
            display = Array(repeating: 0, count: bars)
            peaks = display
            holds = Array(repeating: 0, count: bars)
        }
        let dt = Float(min(0.1, max(0.001, now.timeIntervalSince(last ?? now))))
        last = now

        // Fold the meter's bands into `bars` columns (max within each).
        var targets = [Float](repeating: -100, count: bars)
        if !raw.isEmpty {
            for i in 0..<bars {
                let a = i * raw.count / bars, b = max(a + 1, (i + 1) * raw.count / bars)
                targets[i] = raw[a..<min(b, raw.count)].max() ?? -100
            }
        }

        // Auto-level: follow the loudest band quickly, relax slowly, and
        // never chase silence (floor at -42 dBFS).
        let frameMax = targets.max() ?? -100
        ceiling = frameMax > ceiling ? ceiling + (frameMax - ceiling) * min(1, dt * 20) : ceiling - 6 * dt
        ceiling = max(ceiling, -42)
        let top = ceiling + 5   // headroom: the loudest band sits around 85%
        let range: Float = 38

        // Near-instant rise, quick fall: follows kicks and hats closely.
        let attack = 1 - exp(-dt * 70), release = 1 - exp(-dt * 14)
        for i in 0..<bars {
            var target = active ? max(0, min(1, (targets[i] - (top - range)) / range)) : 0
            target = pow(target, 1.25) // leave room for the drop to stand out
            let k = target > display[i] ? attack : release
            display[i] += (target - display[i]) * k

            if display[i] >= peaks[i] {
                peaks[i] = display[i]
                holds[i] = 0.2
            } else if holds[i] > 0 {
                holds[i] -= Double(dt)
            } else {
                peaks[i] = max(display[i], peaks[i] - dt * 1.6)
            }
        }
    }
}
