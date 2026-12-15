import SwiftUI

struct SetlistBuilderView: View {
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var previewStore: PreviewStore
    @State private var isSequencing = false
    @State private var isDropTargeted = false
    @State private var nextSuggestions: [Suggestion] = []
    @State private var isLoadingSuggestions = false
    @State private var showingStats = false
    @State private var renamingId: String?
    @State private var renameText = ""

    private var suggestedNextTracks: [Track] {
        nextSuggestions.compactMap { suggestion in library.tracks.first { $0.id == suggestion.id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            if setlist.entries.isEmpty {
                ContentUnavailableView(
                    "No tracks yet",
                    systemImage: "music.note.list",
                    description: Text("Double-click or drag tracks in from the Library, or auto-sequence your whole pool.")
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
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                    }
                    .onMove { setlist.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        for offset in offsets { setlist.remove(setlist.entries[offset].track) }
                    }
                }
                .scrollContentBackground(.hidden)

                if !suggestedNextTracks.isEmpty || isLoadingSuggestions {
                    SuggestNextView(
                        tracks: suggestedNextTracks,
                        isLoading: isLoadingSuggestions,
                        onSelect: { previewStore.selectedTrack = $0 },
                        onAdd: { track in
                            setlist.add(track)
                            Task { await loadSuggestions() }
                        }
                    )
                    .padding(10)
                }
            }
        }
        .background(
            Group {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .padding(6)
                }
            }
        )
        .dropDestination(for: String.self) { ids, _ in
            var added = false
            for id in ids {
                if let track = library.tracks.first(where: { $0.id == id }) {
                    setlist.add(track)
                    added = true
                }
            }
            if added { Task { await loadSuggestions() } }
            return added
        } isTargeted: { isDropTargeted = $0 }
        .navigationTitle("\(setlist.activeName) (\(setlist.entries.count))")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    ForEach(setlist.setlists) { saved in
                        Button {
                            setlist.activeId = saved.id
                        } label: {
                            if saved.id == setlist.activeId {
                                Label(saved.name, systemImage: "checkmark")
                            } else {
                                Text(saved.name)
                            }
                        }
                    }
                    Divider()
                    Button("New Setlist…") {
                        renamingId = "new"
                        renameText = "New Set"
                    }
                    Button("Rename Current…") {
                        renamingId = setlist.activeId
                        renameText = setlist.activeName
                    }
                    Button("Duplicate Current") {
                        if let id = setlist.activeId { setlist.duplicateSetlist(id) }
                    }
                    Divider()
                    Button("Export Setlists to Rekordbox") {
                        NotificationCenter.default.post(name: .exportRekordboxRequested, object: nil)
                    }
                    if setlist.setlists.count > 1 {
                        Divider()
                        Button("Delete Current", role: .destructive) {
                            if let id = setlist.activeId { setlist.deleteSetlist(id) }
                        }
                    }
                } label: {
                    Label(setlist.activeName, systemImage: "list.bullet.rectangle")
                }
            }
            ToolbarItem {
                Button {
                    showingStats = true
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                }
                .help("Set statistics")
                .popover(isPresented: $showingStats) {
                    SetStatsView(entries: setlist.entries)
                }
            }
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
                .help("Reorder the current setlist so it reads as a journey: builds toward a peak, not just smooth adjacent transitions")
            }
        }
        .alert(
            renamingId == "new" ? "New Setlist" : "Rename Setlist",
            isPresented: Binding(get: { renamingId != nil }, set: { if !$0 { renamingId = nil } })
        ) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingId = nil }
            Button(renamingId == "new" ? "Create" : "Rename") {
                if renamingId == "new" {
                    setlist.createSetlist(name: renameText.isEmpty ? "New Set" : renameText)
                } else if let id = renamingId {
                    setlist.renameSetlist(id, to: renameText)
                }
                renamingId = nil
            }
        }
        .task(id: setlist.entries.count) {
            await loadSuggestions()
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

    private func loadSuggestions() async {
        let inSetlist = Set(setlist.entries.map { $0.track.id })
        let candidates = library.tracks.map { $0.id }.filter { !inSetlist.contains($0) }
        guard !candidates.isEmpty else {
            nextSuggestions = []
            return
        }
        isLoadingSuggestions = true
        defer { isLoadingSuggestions = false }
        let lastId = setlist.entries.last?.track.id
        nextSuggestions = await library.suggestNext(after: lastId, candidates: candidates, limit: 3)
    }
}

struct SuggestNextView: View {
    let tracks: [Track]
    let isLoading: Bool
    let onSelect: (Track) -> Void
    let onAdd: (Track) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Suggested Next", systemImage: "sparkles")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                if isLoading { ProgressView().controlSize(.mini) }
            }
            ForEach(tracks) { track in
                HStack(spacing: 6) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 4))
                        .foregroundStyle(Color.accentColor)
                    Text(track.title).font(.caption).lineLimit(1)
                    Text("· \(track.artist)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Add") { onAdd(track) }
                        .buttonStyle(.plain)
                        .font(.caption2.bold())
                        .foregroundStyle(Color.accentColor)
                }
                .contentShape(Rectangle())
                .onTapGesture { onSelect(track) }
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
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
                Text("\(index).")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .trailing)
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
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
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
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(score.qualityLabel)
                .font(.caption2.bold())
                .foregroundStyle(color)
            Text("· Δ\(String(format: "%.0f", score.bpmDelta)) BPM · key dist \(String(format: "%.1f", score.keyDistance))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
    }
}
