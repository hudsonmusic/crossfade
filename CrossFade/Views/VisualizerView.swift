import SwiftUI

/// Live spectrum visualizer driven by AudioPlayerService.levels - real
/// FFT magnitudes off the actual audio, not a fake animation. Mirrored
/// bars, per-band smoothing (via SwiftUI's implicit animation) so it
/// doesn't look jittery frame to frame.
struct VisualizerView: View {
    let levels: [Float]
    let isActive: Bool

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: max(1, geo.size.width / CGFloat(max(levels.count, 1)) * 0.25)) {
                ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                    let height = max(2, CGFloat(isActive ? level : 0) * geo.size.height)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(barGradient(index: index))
                        .frame(height: height)
                        .frame(maxHeight: .infinity, alignment: .center)
                }
            }
            .animation(.easeOut(duration: 0.08), value: levels)
        }
    }

    private func barGradient(index: Int) -> LinearGradient {
        let fraction = Double(index) / Double(max(levels.count - 1, 1))
        // Low end warmer/dimmer, high end brighter accent - gives the
        // bars a bit of visual life beyond a flat single color.
        let color = Color.accentColor.opacity(0.55 + fraction * 0.45)
        return LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .bottom, endPoint: .top)
    }
}
