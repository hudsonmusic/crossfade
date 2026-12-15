import AppKit
import SwiftUI

/// Bar-style waveform from precomputed peak values, with the played
/// portion highlighted and tap/drag-to-seek.
///
/// Rendering notes (this used to look like flat static): peaks are
/// normalized against a high percentile rather than the raw max, so a
/// single loud transient doesn't crush every other bar to near-zero, and
/// a light square-root curve lifts quieter detail so the shape actually
/// reads instead of looking like a uniform brick. Bars are mirrored
/// top/bottom from a center line with rounded caps, which is what makes
/// it look like "a waveform" rather than a bar chart.
struct WaveformView: View {
    let peaks: [Float]
    /// 0...1 playback position.
    let progress: Double
    var onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let scale = normalizationScale(peaks)
                let barWidth = size.width / CGFloat(peaks.count)
                let gap = max(0.5, barWidth * 0.25)
                let midY = size.height / 2
                let minHeight: CGFloat = 2

                for (index, peak) in peaks.enumerated() {
                    // Loudness relative to the track's loudest part, with
                    // a gentle curve that exaggerates the gap between a
                    // breakdown and the drop.
                    let raw = min(1, CGFloat(peak) / scale)
                    let normalized = pow(raw, 1.6)
                    let barHeight = max(minHeight, normalized * size.height * 0.92)
                    let x = CGFloat(index) * barWidth
                    let played = (Double(index) / Double(peaks.count)) <= progress
                    let rect = CGRect(
                        x: x,
                        y: midY - barHeight / 2,
                        width: max(1, barWidth - gap),
                        height: barHeight
                    )
                    // Played: accent → pink gradient across the track.
                    // Unplayed: brighter where it's louder, so drops and
                    // breakdowns read at a glance.
                    let along = Double(index) / Double(max(peaks.count - 1, 1))
                    let shading: GraphicsContext.Shading = played
                        ? .color(Self.blend(Theme.accent, Color(red: 1, green: 0.38, blue: 0.62), along))
                        : .color(Color.white.opacity(0.12 + 0.32 * Double(normalized)))
                    context.fill(Path(roundedRect: rect, cornerRadius: min(2, barWidth / 2)), with: shading)
                }

                // Playhead line, so the exact position reads clearly even
                // between bars.
                if progress > 0, progress < 1 {
                    let playheadX = CGFloat(progress) * size.width
                    var line = Path()
                    line.move(to: CGPoint(x: playheadX, y: 0))
                    line.addLine(to: CGPoint(x: playheadX, y: size.height))
                    context.stroke(line, with: .color(Theme.accent.opacity(0.35)), lineWidth: 5)
                    context.stroke(line, with: .color(.white), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in seek(value: value, in: geo) }
                    .onEnded { value in seek(value: value, in: geo) }
            )
        }
    }

    /// 90th-percentile peak value, clamped away from zero. Using a high
    /// percentile instead of the flat max keeps one loud transient from
    /// making every other bar in a quieter track look silent.
    private func normalizationScale(_ peaks: [Float]) -> CGFloat {
        let sorted = peaks.sorted()
        let idx = min(sorted.count - 1, Int(Double(sorted.count) * 0.98))
        return CGFloat(max(sorted[idx], 0.02))
    }

    private static func blend(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .white
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .white
        let t = CGFloat(min(max(t, 0), 1))
        return Color(red: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
                     green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
                     blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t)
    }

    private func seek(value: DragGesture.Value, in geo: GeometryProxy) {
        guard geo.size.width > 0 else { return }
        let fraction = max(0, min(1, value.location.x / geo.size.width))
        onSeek(fraction)
    }
}
