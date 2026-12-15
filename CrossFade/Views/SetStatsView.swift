import SwiftUI

/// Set statistics: total duration, BPM range/average, key distribution,
/// and an energy-curve preview for the current setlist - the kind of
/// at-a-glance summary worth checking before a gig, not just while
/// building the set track by track.
struct SetStatsView: View {
    let entries: [SetlistEntry]

    private var tracks: [Track] { entries.map { $0.track } }

    private var totalDuration: TimeInterval {
        tracks.reduce(0) { $0 + ($1.durationSeconds ?? 0) }
    }

    private var bpms: [Double] { tracks.compactMap { $0.bpm } }

    private var keyDistribution: [(String, Int)] {
        var counts: [String: Int] = [:]
        for track in tracks {
            guard let key = track.key else { continue }
            counts[key.description, default: 0] += 1
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
    }

    private var energyPoints: [Double] {
        tracks.map { $0.vibe?.energy ?? 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set Statistics").font(.headline)

            if entries.isEmpty {
                Text("Add tracks to the setlist to see stats.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 20) {
                    StatBlock(label: "Tracks", value: "\(entries.count)")
                    StatBlock(label: "Duration", value: durationString(totalDuration))
                    if let avg = average(bpms) {
                        StatBlock(label: "Avg BPM", value: String(format: "%.0f", avg))
                    }
                    if let lo = bpms.min(), let hi = bpms.max(), bpms.count > 1 {
                        StatBlock(label: "BPM Range", value: "\(Int(lo))–\(Int(hi))")
                    }
                }

                if !energyPoints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Energy Arc").font(.caption.bold()).foregroundStyle(.secondary)
                        EnergyArcView(points: energyPoints)
                            .frame(height: 60)
                    }
                }

                if !keyDistribution.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Key Distribution").font(.caption.bold()).foregroundStyle(.secondary)
                        FlowKeyBadges(distribution: keyDistribution)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }

    private func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private func durationString(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }
}

private struct StatBlock: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.bold().monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct EnergyArcView: View {
    let points: [Double]

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard points.count > 1 else { return }
                var path = Path()
                for (index, value) in points.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(points.count - 1)
                    let y = size.height * (1 - CGFloat(min(max(value, 0), 1)))
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                context.stroke(path, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2, lineJoin: .round))

                var fill = path
                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                fill.addLine(to: CGPoint(x: 0, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .color(Theme.accent.opacity(0.12)))
            }
        }
    }
}

private struct FlowKeyBadges: View {
    let distribution: [(String, Int)]

    var body: some View {
        // Simple wrapping "flow" via a fixed-column grid - good enough
        // for the handful of distinct keys a typical set uses.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(distribution, id: \.0) { key, count in
                Text("\(key) ×\(count)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
    }
}
