import SwiftUI

/// Detail pane for whatever track is currently selected/previewing:
/// full BPM/key/genre, all four vibe dimensions, duration, source, and
/// file path - the compact library/setlist rows deliberately don't show
/// all of this, this is where you go look at it.
struct TrackInspectorView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var tagStore: TagStore
    let track: Track?
    @State private var newTag = ""

    var body: some View {
        ScrollView {
            if let track = track.map(library.latest) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        TrackArt(track: track, size: 64, glow: true, embedded: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.system(size: 16, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                            Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button { tagStore.toggleFavorite(track.id) } label: {
                            Image(systemName: tagStore.isFavorite(track.id) ? "star.fill" : "star")
                                .font(.system(size: 16))
                                .foregroundStyle(tagStore.isFavorite(track.id) ? Theme.ok : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Favorite (F)")
                    }
                    .padding(.bottom, 2)

                    HStack(spacing: 8) {
                        StatTile(title: "BPM") {
                            Text(track.bpm.map { String(format: abs($0 - $0.rounded()) < 0.05 ? "%.0f" : "%.1f", $0) } ?? "—")
                                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        }
                        StatTile(title: "Key") {
                            KeyBadge(key: track.key, large: true)
                        }
                        StatTile(title: "Energy") {
                            HStack(spacing: 6) {
                                Text(track.vibe.map { "\(Int(($0.energy * 100).rounded()))" } ?? "—")
                                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                                EnergyMeter(energy: track.vibe?.energy)
                            }
                        }
                    }

                    InspectorSection(title: "Tags") {
                        TagEditor(trackId: track.id, newTag: $newTag)
                    }

                    InspectorSection(title: "Analysis") {
                        InspectorRow(label: "Genre", value: track.genre ?? "—")
                        InspectorRow(label: "Source", value: sourceLabel)
                    }

                    if let vibe = track.vibe {
                        InspectorSection(title: "Vibe") {
                            VibeBar(label: "Energy", value: vibe.energy)
                            VibeBar(label: "Percussiveness", value: vibe.percussiveness)
                            VibeBar(label: "Density", value: vibe.density)
                            VibeBar(label: "Brightness", value: vibe.brightness)
                        }
                    }

                    if let phrases = track.phrases, !phrases.isEmpty {
                        InspectorSection(title: "Phrases" + (track.phraseMood.map { " · \($0) mood" } ?? "")) {
                            PhraseStripView(phrases: phrases, duration: track.durationSeconds ?? phrases.last?.end ?? 0)
                                .frame(height: 10)
                                .padding(.bottom, 4)
                            ForEach(Array(phrases.enumerated()), id: \.offset) { _, phrase in
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 2).fill(phrase.color).frame(width: 8, height: 8)
                                    Text(phrase.label).font(.caption)
                                    Spacer()
                                    Text("\(phrase.bars) bars").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(formatTime(phrase.start)).font(.caption.monospacedDigit())
                                        .frame(width: 38, alignment: .trailing)
                                }
                            }
                        }
                    }

                    InspectorSection(title: "Sounds Like") {
                        SoundsLikeView(track: track)
                    }

                    if let mb = track.musicBrainz {
                        InspectorSection(title: "Release") {
                            if mb.matched {
                                if let release = mb.release {
                                    InspectorRow(label: "Release", value: release)
                                }
                                if let label = mb.label {
                                    InspectorRow(label: "Label", value: label)
                                }
                                if let year = mb.year {
                                    InspectorRow(label: "Year", value: String(year))
                                }
                                if let genres = mb.genres, !genres.isEmpty {
                                    InspectorRow(label: "Tags", value: genres.joined(separator: ", "))
                                }
                                if let url = mb.url {
                                    Link("View on MusicBrainz", destination: url).font(.caption)
                                }
                            } else {
                                Text("Not found on MusicBrainz (common for promos, edits and bootlegs).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Button("Look Up on MusicBrainz") { library.startMusicBrainzLookup([track]) }
                            .controlSize(.small)
                            .disabled(library.isLookingUpMusicBrainz)
                            .help("Fetches label, release and year. Sends only artist and title.")
                    }

                    InspectorSection(title: "File") {
                        if let album = track.album { InspectorRow(label: "Album", value: album) }
                        if let label = track.label { InspectorRow(label: "Label", value: label) }
                        if let year = track.year, year > 0 { InspectorRow(label: "Year", value: String(year)) }
                        InspectorRow(label: "Duration", value: durationString)
                        if let original = track.originalTitle {
                            InspectorRow(label: "Original name", value: original)
                        }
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
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(title: title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 10)
    }
}

private struct StatTile<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(title: title)
            content.frame(height: 26, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 9)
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
                        .fill(Theme.accent)
                        .frame(width: max(2, geo.size.width * CGFloat(min(max(value, 0), 1))))
                }
            }
            .frame(height: 6)
        }
    }
}


/// The track's tags as removable pills, an add field, and one-click
/// chips for tags you already use.
struct TagEditor: View {
    @EnvironmentObject var tagStore: TagStore
    let trackId: String
    @Binding var newTag: String

    var body: some View {
        let current = tagStore.tags(for: trackId)
        let others = tagStore.allTags.filter { !tagStore.has($0, trackId) }.prefix(10)
        VStack(alignment: .leading, spacing: 7) {
            if !current.isEmpty {
                FlowRow(spacing: 5) {
                    ForEach(current, id: \.self) { tag in
                        Button { tagStore.remove(tag, from: trackId) } label: {
                            HStack(spacing: 3) {
                                Text(tag)
                                Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Theme.accent.opacity(0.25)))
                            .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                        .help("Remove this tag")
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "tag").font(.caption).foregroundStyle(.secondary)
                TextField("Add a tag (dubby, vocal, tool…)", text: $newTag)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .onSubmit(addTyped)
                if !TagStore.clean(newTag).isEmpty {
                    Button("Add", action: addTyped)
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(Theme.panelStrong, in: RoundedRectangle(cornerRadius: 6))
            if !others.isEmpty {
                FlowRow(spacing: 5) {
                    ForEach(Array(others), id: \.self) { tag in
                        Button { tagStore.add(tag, to: trackId) } label: {
                            Text("+ \(tag)")
                                .font(.system(size: 10.5))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().strokeBorder(Theme.hairline))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

extension TagEditor {
    private func addTyped() {
        for tag in newTag.split(separator: ",") { tagStore.add(String(tag), to: trackId) }
        newTag = ""
    }
}

/// Wraps its children onto new lines, like words.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
