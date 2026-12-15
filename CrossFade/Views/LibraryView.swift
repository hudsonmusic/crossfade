import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    @State private var sortField: SortField = .title
    @State private var filterText: String = ""
    @State private var editingTrack: Track?
    @State private var isDropTargeted = false
    @State private var openerSuggestions: [Suggestion] = []
    @State private var isLoadingOpeners = false
    @State private var showOpeners = true
    @State private var compatibleOnly = false
    @State private var confirmingClear = false

    enum SortField: String, CaseIterable, Identifiable {
        case title = "Title", bpm = "BPM", key = "Key", energy = "Energy"
        var id: String { rawValue }
    }

    /// The last track in the active setlist, if any - what "compatible
    /// with" means when the compatible-only filter is on.
    private var lastSetlistTrack: Track? { setlist.entries.last?.track }

    var filteredSorted: [Track] {
        var filtered = filterText.isEmpty
            ? library.tracks
            : library.tracks.filter {
                $0.title.localizedCaseInsensitiveContains(filterText) ||
                $0.artist.localizedCaseInsensitiveContains(filterText)
            }
        if compatibleOnly, let lastKey = lastSetlistTrack?.key {
            // "Compatible" = Smooth or OK by the same key-distance scale
            // TransitionBadge uses (< 2.0 on the 0...~4 scale from
            // CamelotKey.distance), not just a strict wheel-neighbor check.
            filtered = filtered.filter { track in
                guard let key = track.key else { return false }
                return lastKey.distance(to: key) < 2.0
            }
        }
        switch sortField {
        case .title: return filtered.sorted { $0.title < $1.title }
        case .bpm: return filtered.sorted { ($0.bpm ?? 0) < ($1.bpm ?? 0) }
        case .key: return filtered.sorted { ($0.key?.description ?? "") < ($1.key?.description ?? "") }
        case .energy: return filtered.sorted { ($0.vibe?.energy ?? 0) < ($1.vibe?.energy ?? 0) }
        }
    }

    private var openerTracks: [Track] {
        openerSuggestions.compactMap { suggestion in library.tracks.first { $0.id == suggestion.id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField("Filter", text: $filterText)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 10) {
                    Picker("Sort", selection: $sortField) {
                        ForEach(SortField.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)

                    if lastSetlistTrack != nil {
                        Toggle(isOn: $compatibleOnly) {
                            Text("Mixes with last track")
                        }
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .controlSize(.small)
                    }
                }
            }
            .padding(10)

            if library.isImporting {
                ImportProgressView(progress: library.importProgress)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            } else if library.isAnalyzing {
                HStack(alignment: .top) {
                    ImportProgressView(progress: library.analysisProgress.map {
                        EngineProgress(current: $0.current, total: $0.total, label: "Analyzing vibe - \($0.label)")
                    })
                    Button("Stop") { library.cancelVibeAnalysis() }
                        .controlSize(.small)
                        .help("Stops right away; tracks already analyzed are kept")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            } else if !library.tracksNeedingAnalysis.isEmpty {
                let count = library.tracksNeedingAnalysis.count
                HStack {
                    Label("\(count) track\(count == 1 ? "" : "s") need vibe analysis", systemImage: "waveform.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Analyze") { library.startVibeAnalysis() }
                        .controlSize(.small)
                        .help("Measures energy, percussiveness, density and brightness - used by Good Openers, Energy sort and Auto-Sequence")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if showOpeners && filterText.isEmpty && !library.tracks.isEmpty {
                OpenerSuggestionsView(
                    tracks: openerTracks,
                    isLoading: isLoadingOpeners,
                    onRefresh: { Task { await loadOpeners() } },
                    onSelect: { previewStore.selectedTrack = $0 },
                    onAdd: { setlist.add($0) }
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            List(filteredSorted) { track in
                LibraryRow(track: track)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                    .contextMenu {
                        Button("Add to Setlist") { setlist.add(track) }
                        Button("Edit Info…") { editingTrack = track }
                        Divider()
                        Button("Remove from Library", role: .destructive) {
                            library.removeTrack(track.id)
                        }
                    }
                    .draggable(track.id) {
                        LibraryRow(track: track).frame(width: 260)
                    }
                    .onTapGesture { previewStore.selectedTrack = track }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { setlist.add(track) })
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .sheet(item: $editingTrack) { track in
                EditTrackView(track: track) { title, artist in
                    library.updateTrackInfo(id: track.id, title: title, artist: artist)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 0).fill(.clear)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                            .padding(6)
                    }
                }
        )
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.map { $0.path }
            guard !paths.isEmpty else { return false }
            Task { await library.importFiles(paths) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .navigationTitle("Library (\(library.tracks.count))")
        .toolbar {
            ToolbarItem {
                Menu("Import") {
                    Button("From Folder…") {
                        NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                    }
                    Button("From Rekordbox…") {
                        NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                    }
                    Text("or drag audio files in from Finder")
                }
            }
            ToolbarItem {
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Label("Clear Library", systemImage: "trash")
                }
                .help("Remove all songs from the library")
                .disabled(library.tracks.isEmpty || library.isImporting)
            }
        }
        .confirmationDialog(
            "Remove all \(library.tracks.count) songs from the library?",
            isPresented: $confirmingClear
        ) {
            Button("Clear Library", role: .destructive) {
                library.clearLibrary()
                openerSuggestions = []
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your audio files and saved setlists aren't affected. You can re-import songs at any time.")
        }
        .task(id: library.tracks.count) {
            if openerSuggestions.isEmpty { await loadOpeners() }
        }
        .onChange(of: library.isAnalyzing) { _, analyzing in
            // Openers depend on vibe data, so refresh once a run finishes.
            if !analyzing { Task { await loadOpeners() } }
        }
    }

    private func loadOpeners() async {
        isLoadingOpeners = true
        defer { isLoadingOpeners = false }
        openerSuggestions = await library.suggestOpeners(limit: 3)
    }
}

/// A drop target for audio files (drag-and-drop import) lives on the
/// whole library pane above, so anywhere in the list works as a target -
/// this row highlight is a visual affordance, not the actual mechanism.
struct OpenerSuggestionsView: View {
    let tracks: [Track]
    let isLoading: Bool
    let onRefresh: () -> Void
    let onSelect: (Track) -> Void
    let onAdd: (Track) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Good Openers", systemImage: "sunrise.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            if tracks.isEmpty && !isLoading {
                Text("Analyze some tracks to see opener suggestions.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(tracks) { track in
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 4))
                            .foregroundStyle(Color.accentColor)
                        Text(track.title)
                            .font(.caption)
                            .lineLimit(1)
                        Text("· \(track.artist)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LibraryRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(energyColor)
                .frame(width: 3, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    Text(track.artist)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let genre = track.genre {
                        Text("· \(genre)")
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let bpm = track.bpm {
                Text(String(format: "%.0f", bpm))
                    .font(.caption.monospacedDigit())
                    .frame(width: 32, alignment: .trailing)
                    .fixedSize()
            }
            if let key = track.key {
                Text(key.description)
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
            }
            if !track.isAnalyzed {
                Image(systemName: "waveform.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .help("Not analyzed yet (no vibe data) - use Analyze above the list")
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 6)
        .background(.background.opacity(0.001)) // keeps the whole row hit-testable
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
    }

    private var energyColor: Color {
        guard let energy = track.vibe?.energy else { return .secondary.opacity(0.3) }
        // Low energy = cool blue (good opener), high energy = warm orange/red (peak time).
        return Color(hue: max(0, 0.62 - energy * 0.62), saturation: 0.65, brightness: 0.85)
    }
}


struct ImportProgressView: View {
    let progress: EngineProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let progress, progress.total > 0 {
                ProgressView(value: progress.fraction)
                Text("\(progress.current)/\(progress.total) - \(progress.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                ProgressView()
                Text(progress?.label ?? "Starting…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct EditTrackView: View {
    @Environment(\.dismiss) private var dismiss
    let track: Track
    let onSave: (_ title: String, _ artist: String) -> Void

    @State private var title: String
    @State private var artist: String

    init(track: Track, onSave: @escaping (String, String) -> Void) {
        self.track = track
        self.onSave = onSave
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Track Info").font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Title").font(.caption).foregroundStyle(.secondary)
                TextField("Title", text: $title).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Artist").font(.caption).foregroundStyle(.secondary)
                TextField("Artist", text: $artist).textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    onSave(title.trimmingCharacters(in: .whitespaces), artist.trimmingCharacters(in: .whitespaces))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}
