import SwiftUI

struct SetlistBuilderView: View {
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var previewStore: PreviewStore
    @State private var isSequencing = false

    var body: some View {
        VStack(spacing: 0) {
            if setlist.entries.isEmpty {
                ContentUnavailableView(
                    "No tracks yet",
                    systemImage: "music.note.list",
                    description: Text("Double-click tracks in the library to add them, or auto-sequence your whole pool.")
                )
            } else {
                List {
                    ForEach(Array(setlist.entries.enumerated()), id: \.element.id) { index, entry in
                        SetlistRow(
                            index: index + 1,
                            entry: entry,
                            transitionFromPrevious: index > 0 ? setlist.transitions[index - 1] : nil
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { previewStore.selectedTrack = entry.track }
                        .contextMenu {
                            Button(entry.pinned ? "Unpin" : "Pin to this position") {
                                setlist.togglePin(entry.track)
                            }
                            Button("Remove from Setlist", role: .destructive) {
                                setlist.remove(entry.track)
                            }
                        }
                    }
                    .onMove { setlist.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        for offset in offsets { setlist.remove(setlist.entries[offset].track) }
                    }
                }
            }
        }
        .navigationTitle("Setlist (\(setlist.entries.count))")
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await autoSequence() }
                } label: {
                    if isSequencing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Auto-Sequence", systemImage: "wand.and.stars")
                    }
                }
                .disabled(setlist.entries.count < 2 || isSequencing)
                .help("Reorder the current setlist for the smoothest transitions")
            }
        }
    }

    private func autoSequence() async {
        isSequencing = true
        defer { isSequencing = false }
        let pinned = Dictionary(uniqueKeysWithValues: setlist.entries.enumerated()
            .filter { $0.element.pinned }
            .map { ($0.element.track.id, $0.offset) })
        let ids = setlist.entries.map { $0.track.id }
        guard let ordered = await library.autoSequence(trackIds: ids, pinned: pinned) else { return }
        let byId = Dictionary(uniqueKeysWithValues: setlist.entries.map { ($0.track.id, $0) })
        setlist.entries = ordered.compactMap { byId[$0] }
    }
}

struct SetlistRow: View {
    let index: Int
    let entry: SetlistEntry
    let transitionFromPrevious: TransitionScore?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let transition = transitionFromPrevious {
                TransitionBadge(score: transition)
            }
            HStack(spacing: 8) {
                Text("\(index).").foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.track.title).lineLimit(1).truncationMode(.tail)
                    Text(entry.track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let bpm = entry.track.bpm {
                    Text(String(format: "%.0f", bpm))
                        .font(.caption.monospacedDigit())
                        .frame(width: 32, alignment: .trailing)
                        .fixedSize()
                }
                if let key = entry.track.key {
                    Text(key.description)
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                if entry.pinned {
                    Image(systemName: "pin.fill").foregroundStyle(.blue)
                }
            }
        }
    }
}

struct TransitionBadge: View {
    let score: TransitionScore

    var color: Color {
        switch score.qualityLabel {
        case "Smooth": return .green
        case "OK": return .yellow
        default: return .red
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Rectangle().fill(color).frame(width: 3)
            Text("\(score.qualityLabel) · Δ\(String(format: "%.0f", score.bpmDelta)) BPM · key dist \(String(format: "%.1f", score.keyDistance))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(height: 14)
    }
}
