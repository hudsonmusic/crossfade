import SwiftUI

/// Bar-style waveform from precomputed peak values, with the played
/// portion highlighted and tap/drag-to-seek.
struct WaveformView: View {
    let peaks: [Float]
    /// 0...1 playback position.
    let progress: Double
    var onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let maxPeak = max(peaks.max() ?? 1, 0.01)
                let barWidth = size.width / CGFloat(peaks.count)
                let midY = size.height / 2

                for (index, peak) in peaks.enumerated() {
                    let normalized = CGFloat(peak / maxPeak)
                    let barHeight = max(1.5, normalized * size.height * 0.9)
                    let x = CGFloat(index) * barWidth
                    let played = peaks.isEmpty ? false : (Double(index) / Double(peaks.count)) <= progress
                    let rect = CGRect(x: x, y: midY - barHeight / 2, width: max(1, barWidth - 1), height: barHeight)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1),
                        with: .color(played ? Color.accentColor : Color.secondary.opacity(0.35))
                    )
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

    private func seek(value: DragGesture.Value, in geo: GeometryProxy) {
        guard geo.size.width > 0 else { return }
        let fraction = max(0, min(1, value.location.x / geo.size.width))
        onSeek(fraction)
    }
}
