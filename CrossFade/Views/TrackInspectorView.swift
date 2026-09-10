import SwiftUI

/// Detail pane for whatever track is currently selected/previewing:
/// full BPM/key/genre, all four vibe dimensions, duration, source, and
/// file path - the compact library/setlist rows deliberately don't show
/// all of this, this is where you go look at it.
struct TrackInspectorView: View {
    let track: Track?

    var body: some View {
        ScrollView {
            if let track {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.title3.bold())
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                    }

                    Divider()

                    InspectorSection(title: "Analysis") {
                        InspectorRow(label: "BPM", value: track.bpm.map { String(format: "%.1f", $0) } ?? "—")
                        InspectorRow(label: "Key", value: track.key?.description ?? "—")
                        InspectorRow(label: "Genre", value: track.genre ?? "—")
                        InspectorRow(label: "Source", value: sourceLabel)
                    }

                    if let vibe = track.vibe {
                        Divider()
                        InspectorSection(title: "Vibe") {
                            VibeBar(label: "Energy", value: vibe.energy)
                            VibeBar(label: "Percussiveness", value: vibe.percussiveness)
                            VibeBar(label: "Density", value: vibe.density)
                            VibeBar(label: "Brightness", value: vibe.brightness)
                        }
                    }

                    Divider()

                    InspectorSection(title: "File") {
                        InspectorRow(label: "Duration", value: durationString)
                        Text(track.filePath.isEmpty ? "No local file" : track.filePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !track.isAnalyzed {
                        Label("Not fully analyzed yet", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(16)
            } else {
                ContentUnavailableView(
                    "No Track Selected",
                    systemImage: "info.circle",
                    description: Text("Click a track in the Library or Setlist to see its details here.")
                )
                .padding(.top, 40)
            }
        }
    }

    private var sourceLabel: String {
        switch track?.source {
        case .rekordbox: return "Rekordbox"
        case .analyzedLocally: return "Analyzed locally"
        case .unanalyzed, .none: return "Unanalyzed"
        }
    }

    private var durationString: String {
        guard let seconds = track?.durationSeconds, seconds.isFinite, seconds > 0 else { return "—" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            content
        }
    }
}

private struct InspectorRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.subheadline)
    }
}

private struct VibeBar: View {
    let label: String
    let value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", value * 100)).font(.caption.monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(2, geo.size.width * CGFloat(min(max(value, 0), 1))))
                }
            }
            .frame(height: 6)
        }
    }
}
