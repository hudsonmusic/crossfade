import SwiftUI

/// "Sounds Like": library tracks closest to `track` by Discogs-EffNet sound
/// fingerprint (texture, groove, production), with key and BPM shown
/// so you can judge whether each one is mixable right now.
struct SoundsLikeView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    let track: Track

    @State private var results: [SimilarTrack]?
    @State private var loading = false
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if loading && results == nil {
                ProgressView().controlSize(.small)
            } else if unavailable {
                Text(track.hasSoundProfile == true
                     ? "No other tracks have a sound profile yet."
                     : "This track has no sound profile yet. Run Analyze in the library to build one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let results {
                ForEach(results) { match in
                    row(match)
                }
            }
        }
        // Refetch when the selected track changes or more tracks get
        // fingerprinted (analysis running in the background).
        .task(id: "\(track.id)|\(fingerprintCount)") { await load() }
    }

    private var fingerprintCount: Int {
        library.tracks.lazy.filter { $0.hasSoundProfile == true }.count / 25
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let found = await library.similarTracks(to: track)
        unavailable = (found?.isEmpty ?? true)
        results = found
    }

    private func row(_ match: SimilarTrack) -> some View {
        let other = match.track
        let keyDistance = track.key.flatMap { a in other.key.map { a.distance(to: $0) } }
        let bpmDelta = (track.bpm ?? 0) > 0 && (other.bpm ?? 0) > 0 ? abs(track.bpm! - other.bpm!) : nil
        let inSet = setlist.entries.contains { $0.track.id == other.id }
        return HStack(spacing: 6) {
            Text("\(Int((max(0, match.score) * 100).rounded()))")
                .font(.caption2.monospacedDigit().bold())
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .trailing)
                .help("Sound similarity (0-100)")
            VStack(alignment: .leading, spacing: 1) {
                Text(other.title).font(.caption).lineLimit(1)
                HStack(spacing: 4) {
                    Text(other.artist).lineLimit(1)
                    if let key = other.key {
                        Text(key.description)
                            .foregroundStyle((keyDistance ?? 9) <= 1.5 ? Theme.good : Color.secondary)
                    }
                    if let bpm = other.bpm, bpm > 0 {
                        Text(String(format: "%.0f", bpm))
                            .foregroundStyle((bpmDelta ?? 99) <= 3 ? Theme.good : Color.secondary)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if !match.reasons.isEmpty {
                    Text(match.reasons.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                setlist.add(other)
            } label: {
                Image(systemName: inSet ? "checkmark.circle.fill" : "plus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(inSet)
            .help(inSet ? "Already in the setlist" : "Add to the setlist")
        }
        .contentShape(Rectangle())
        .onTapGesture { previewStore.select(other, in: (results ?? []).map(\.track)) }
        .help("Click to inspect and preview")
    }
}
