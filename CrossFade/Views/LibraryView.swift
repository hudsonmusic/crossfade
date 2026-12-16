import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    @EnvironmentObject var tagStore: TagStore
    @AppStorage("pref.librarySort") private var sortField: SortField = .title
    @AppStorage("pref.librarySortReversed") private var sortReversed = false
    @State private var filterText: String = ""
    /// The search box only holds the keyboard while you're typing in it -
    /// otherwise space, arrows, Return and Delete would type into it
    /// instead of controlling the player and the set.
    @FocusState private var searchFocused: Bool
    @State private var editingTrack: Track?
    @State private var isDropTargeted = false
    @State private var openerSuggestions: [Suggestion] = []
    @State private var isLoadingOpeners = false
    @State private var showOpeners = true
    @State private var compatibleOnly = false
    @State private var confirmingClear = false
    @AppStorage("pref.favoritesOnly") private var favoritesOnly = false
    /// Tags the list is narrowed to (a track must have all of them).
    @State private var tagFilter: Set<String> = []
    /// Track getting a new tag typed in (context menu > New Tag…).
    @State private var taggingTrack: Track?
    @State private var newTagText = ""
    @AppStorage(Prefs.mixableBpmRange) private var mixableBpmRange = 6.0
    @AppStorage(Prefs.minBlendBars) private var minBlendBars = 4

    enum SortField: String, CaseIterable, Identifiable {
        case recent = "Recently Added", title = "Title A–Z", artist = "Artist A–Z",
             bpm = "BPM", key = "Key", energy = "Energy"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .recent: return "clock.arrow.circlepath"
            case .title: return "textformat"
            case .artist: return "person"
            case .bpm: return "metronome"
            case .key: return "circle.hexagongrid"
            case .energy: return "bolt"
            }
        }
    }

    /// The last track in the active setlist, if any - what "compatible
    /// with" means when the compatible-only filter is on.
    private var lastSetlistTrack: Track? { setlist.entries.last?.track }

    var filteredSorted: [Track] {
        var filtered = filterText.isEmpty
            ? library.tracks
            : library.tracks.filter {
                $0.title.localizedCaseInsensitiveContains(filterText) ||
                $0.artist.localizedCaseInsensitiveContains(filterText) ||
                tagStore.has(filterText, $0.id)
            }
        if favoritesOnly {
            filtered = filtered.filter { tagStore.isFavorite($0.id) }
        }
        if !tagFilter.isEmpty {
            filtered = filtered.filter { track in tagFilter.allSatisfy { tagStore.has($0, track.id) } }
        }
        if compatibleOnly, let lastKey = lastSetlistTrack?.key {
            let lastBpm = lastSetlistTrack?.bpm
            // "Compatible" = Smooth or OK by the same key-distance scale
            // TransitionBadge uses (< 2.0 on the 0...~4 scale from
            // CamelotKey.distance), not just a strict wheel-neighbor check.
            filtered = filtered.filter { track in
                guard let key = track.key else { return false }
                if let lastBpm, let bpm = track.bpm, abs(bpm - lastBpm) > mixableBpmRange { return false }
                return lastKey.distance(to: key) < 2.0
            }
        }
        let sorted: [Track]
        switch sortField {
        case .recent:
            // Newest first; same day -> later in the library = newer.
            let order = Dictionary(library.tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            sorted = filtered.sorted {
                let a = $0.addedSortKey, b = $1.addedSortKey
                return a != b ? a > b : (order[$0.id] ?? 0) > (order[$1.id] ?? 0)
            }
        case .title:
            sorted = filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist:
            sorted = filtered.sorted {
                let c = $0.artist.localizedStandardCompare($1.artist)
                return c != .orderedSame ? c == .orderedAscending
                    : $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .bpm: sorted = filtered.sorted { ($0.bpm ?? 0) < ($1.bpm ?? 0) }
        case .key:
            sorted = filtered.sorted {
                ($0.key?.number ?? 99, $0.key?.isMajor == true ? 1 : 0) < ($1.key?.number ?? 99, $1.key?.isMajor == true ? 1 : 0)
            }
        case .energy: sorted = filtered.sorted { ($0.vibe?.energy ?? 0) < ($1.vibe?.energy ?? 0) }
        }
        return sortReversed ? sorted.reversed() : sorted
    }

    private var openerTracks: [Track] {
        openerSuggestions.compactMap { suggestion in library.tracks.first { $0.id == suggestion.id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 11, weight: .semibold))
                    TextField("Search title or artist", text: $filterText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit { searchFocused = false }
                        .onExitCommand { searchFocused = false }
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Theme.panelStrong, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline, lineWidth: 0.5))

                HStack(spacing: 8) {
                    Menu {
                        Picker("Sort by", selection: $sortField) {
                            ForEach(SortField.allCases) { field in
                                Label(field.rawValue, systemImage: field.symbol).tag(field)
                            }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Toggle("Reverse Order", isOn: $sortReversed)
                    } label: {
                        Label(sortField.rawValue, systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Sort the library")

                    Toggle(isOn: $favoritesOnly) {
                        Image(systemName: favoritesOnly ? "star.fill" : "star")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .tint(Theme.ok)
                    .help("Only show your favorites (F stars the selected track)")

                    if !tagStore.allTags.isEmpty {
                        Menu {
                            ForEach(tagStore.allTags, id: \.self) { tag in
                                Toggle(tag, isOn: Binding(
                                    get: { tagFilter.contains(tag) },
                                    set: { on in if on { tagFilter.insert(tag) } else { tagFilter.remove(tag) } }))
                            }
                            if !tagFilter.isEmpty {
                                Divider()
                                Button("Show All Tags") { tagFilter = [] }
                            }
                        } label: {
                            Label(tagFilter.isEmpty ? "Tags" : tagFilter.sorted().joined(separator: " + "),
                                  systemImage: tagFilter.isEmpty ? "tag" : "tag.fill")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .help("Only show tracks with these tags")
                    }

                    Spacer(minLength: 0)

                    if lastSetlistTrack != nil {
                        Toggle(isOn: $compatibleOnly) {
                            Label("Mixable", systemImage: "link")
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .help("Only show tracks whose key mixes with the last track in your set")
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)

            if library.isImporting {
                ImportProgressView(progress: library.importProgress)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            } else if library.isAnalyzing {
                HStack(alignment: .top) {
                    ImportProgressView(progress: library.analysisProgress.map {
                        EngineProgress(current: $0.current, total: $0.total, label: "Analyzing \($0.label)")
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
                    Label("\(count) track\(count == 1 ? "" : "s") need analysis", systemImage: "waveform.badge.exclamationmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.ok)
                    Spacer()
                    Button("Analyze") { library.startVibeAnalysis() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .help("Vibe (energy, percussiveness, density, brightness - for Good Openers, Energy sort and Auto-Sequence), then a sound profile for Sounds Like")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if library.isLookingUpMusicBrainz {
                HStack(alignment: .top) {
                    ImportProgressView(progress: library.musicBrainzProgress.map {
                        EngineProgress(current: $0.current, total: $0.total, label: "MusicBrainz - \($0.label)")
                    })
                    Button("Stop") { library.cancelMusicBrainzLookup() }
                        .controlSize(.small)
                        .help("Stops right away; results so far are kept")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if showOpeners && filterText.isEmpty && !library.tracks.isEmpty && setlist.entries.isEmpty {
                OpenerSuggestionsView(
                    tracks: openerTracks,
                    isLoading: isLoadingOpeners,
                    onRefresh: { Task { await loadOpeners(shuffle: true) } },
                    onSelect: { previewStore.select($0, in: openerTracks) },
                    onAdd: { setlist.add($0) }
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            if library.tracks.isEmpty && !library.isImporting {
                ContentUnavailableView {
                    Label("Your library is empty", systemImage: "square.stack.3d.down.right")
                } description: {
                    Text("Import a Rekordbox USB or collection to bring in keys, beat grids and phrases - or drop audio files here.")
                } actions: {
                    Button("Import from Rekordbox…") {
                        NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    Button("Import Folder…") {
                        NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
            ScrollViewReader { proxy in
            List(filteredSorted) { track in
                LibraryRow(
                    track: track,
                    isSelected: previewStore.selectedTrack?.id == track.id,
                    isPlaying: previewStore.isPlaying && previewStore.selectedTrack?.id == track.id,
                    isFavorite: tagStore.isFavorite(track.id),
                    tags: tagStore.tags(for: track.id),
                    onToggleFavorite: { tagStore.toggleFavorite(track.id) }
                )
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                    .contextMenu {
                        libraryMenu(track)
                    }
                    // AppKit-style item provider (plain text) rather than
                    // .draggable: the classic drag path, which works the
                    // same on every Mac and input device.
                    .onDrag {
                        NSItemProvider(object: track.id as NSString)
                    } preview: {
                        LibraryRow(track: track, isSelected: false).frame(width: 260)
                    }
                    .onTapGesture { previewStore.select(track, in: filteredSorted) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { setlist.add(track) })
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: previewStore.selectedTrack?.id) { _, id in
                // Picking a song hands the keys back to the player.
                if id != nil { searchFocused = false }
                guard let id, filteredSorted.contains(where: { $0.id == id }) else { return }
                // Next run-loop turn: scrolling inside the same update that
                // redraws the rows is a reentrant NSTableView operation.
                DispatchQueue.main.async { proxy.scrollTo(id) }
            }
            }
            }
        }
        .alert("New Tag", isPresented: Binding(get: { taggingTrack != nil }, set: { if !$0 { taggingTrack = nil } })) {
            TextField("e.g. dubby, vocal, tool", text: $newTagText)
            Button("Cancel", role: .cancel) { taggingTrack = nil }
            Button("Add") {
                if let track = taggingTrack {
                    for tag in newTagText.split(separator: ",") { tagStore.add(String(tag), to: track.id) }
                }
                taggingTrack = nil
            }
        } message: {
            Text(taggingTrack.map { "For “\($0.title)”. Separate several with commas." } ?? "")
        }
        .sheet(item: $editingTrack) { track in
            EditTrackView(track: track) { title, artist in
                library.updateTrackInfo(id: track.id, title: title, artist: artist)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 0).fill(.clear)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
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
                Menu {
                    Button("From Folder…") {
                        NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                    }
                    Button("From Rekordbox…") {
                        NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                    }
                    Text("or drag audio files in from Finder")
                    Divider()
                    Button("Look Up Release Info on MusicBrainz") { library.startMusicBrainzLookup() }
                        .disabled(library.isLookingUpMusicBrainz || library.tracks.isEmpty)
                    Text("Label, release, year - about 1 track/second; sends only artist + title")
                    Divider()
                    Button("Clear Library…", role: .destructive) { confirmingClear = true }
                        .disabled(library.tracks.isEmpty || library.isImporting)
                } label: {
                    ImportButtonLabel()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Import songs from a Rekordbox USB or a folder")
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

    /// Right-click menu for a library track.
    @ViewBuilder
    private func libraryMenu(_ track: Track) -> some View {
        let inSet = setlist.entries.contains { $0.track.id == track.id }
        let last = setlist.entries.last.map { library.latest($0.track) }
        Button("Play") { previewStore.play(track, in: filteredSorted) }
        Divider()
        Button(inSet ? "Already in Setlist" : "Add to Setlist") { setlist.add(track) }
            .disabled(inSet)
        Button(inSet ? "Move to Start of Setlist" : "Add to Start of Setlist") { setlist.insert(track, at: 0) }
        if let last, !inSet {
            Button("Hear Mix from “\(last.title)”") {
                TransitionPlayer.shared.preview(from: last, to: library.latest(track), minBlendBars: minBlendBars)
            }
            Button("Bridge to This Track…") {
                NotificationCenter.default.post(name: .bridgeRequested, object: BridgeRequest(toId: track.id))
            }
        }
        Divider()
        Button(tagStore.isFavorite(track.id) ? "Remove from Favorites" : "Add to Favorites") {
            tagStore.toggleFavorite(track.id)
        }
        Menu("Tags") {
            ForEach(tagStore.allTags, id: \.self) { tag in
                Toggle(tag, isOn: Binding(
                    get: { tagStore.has(tag, track.id) },
                    set: { _ in tagStore.toggle(tag, on: track.id) }))
            }
            if !tagStore.allTags.isEmpty { Divider() }
            Button("New Tag…") { newTagText = ""; taggingTrack = track }
        }
        Divider()
        Button("Show Info & Similar Tracks") { TrackActions.showInfo(track) }
        Button("Show in Finder") { TrackActions.showInFinder(track) }
        Button("Copy “Artist – Title”") { TrackActions.copyName(track) }
        Button("Edit Info…") { editingTrack = track }
        Divider()
        Button("Remove from Library", role: .destructive) {
            library.removeTrack(track.id)
        }
    }

    /// First load shows the best openers; the refresh button draws a
    /// fresh set from the top ~25 (weighted toward the best), never
    /// repeating what's on screen.
    private func loadOpeners(shuffle: Bool = false) async {
        isLoadingOpeners = true
        defer { isLoadingOpeners = false }
        let fresh = await library.suggestOpeners(
            limit: 3, shuffle: shuffle, excluding: shuffle ? openerSuggestions.map(\.id) : [])
        withAnimation(.easeInOut(duration: 0.3)) { openerSuggestions = fresh }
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
                SectionLabel(title: "Good Openers", systemImage: "sunrise.fill")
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
                    .help("New suggestions")
                }
            }
            if tracks.isEmpty && !isLoading {
                Text("Analyze some tracks to see opener suggestions.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(tracks) { track in
                    SuggestionRow(track: track, onSelect: onSelect, onAdd: onAdd)
                }
            }
        }
        .panel(padding: 9)
    }
}

/// Compact suggestion line (openers, suggested next): title, artist,
/// key + BPM, and an add button.
struct SuggestionRow: View {
    let track: Track
    /// Optional second-line note (e.g. how it matches the last song).
    var detail: String? = nil
    let onSelect: (Track) -> Void
    let onAdd: (Track) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            EnergyMeter(energy: track.vibe?.energy, segments: 4)
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.caption.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(track.artist).foregroundStyle(.secondary)
                    if let detail {
                        Text(detail).foregroundStyle(Theme.accent.opacity(0.9))
                    }
                }
                .font(.caption2)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            BPMLabel(bpm: track.bpm)
            KeyBadge(key: track.key)
            Button { onAdd(track) } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .help("Add to the setlist")
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.panelStrong : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { onSelect(track) }
    }
}

struct LibraryRow: View {
    let track: Track
    var isSelected = false
    var isPlaying = false
    var isFavorite = false
    var tags: [String] = []
    var onToggleFavorite: (() -> Void)? = nil
    @State private var hovering = false
    @AppStorage(Prefs.showGenre) private var showGenre = true
    @AppStorage(Prefs.compactRows) private var compact = false

    var body: some View {
        HStack(spacing: 9) {
            TrackArt(track: track, size: compact ? 20 : 28, glow: isPlaying)
                .overlay {
                    if isPlaying {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.45))
                            NowPlayingBars(color: .white)
                        }
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.35), value: isPlaying)

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isPlaying ? Theme.accent : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    Text(track.artist)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    ForEach(tags.prefix(3), id: \.self) { tag in
                        TagPill(tag: tag)
                    }
                    if showGenre, let genre = track.genre {
                        Text("·").foregroundStyle(.quaternary)
                        Text(genre)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !track.isAnalyzed {
                Image(systemName: "waveform.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(Theme.ok)
                    .help("Not analyzed yet (no vibe data) - use Analyze above the list")
            }
            if let onToggleFavorite, isFavorite || hovering || isSelected {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(isFavorite ? Theme.ok : Color.white.opacity(0.35))
                }
                .buttonStyle(.plain)
                .help(isFavorite ? "Favorite - click to remove" : "Add to favorites (F)")
            } else if onToggleFavorite != nil {
                Color.clear.frame(width: 12, height: 12)
            } else if isFavorite {
                Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Theme.ok)
            }
            EnergyMeter(energy: track.vibe?.energy)
            BPMLabel(bpm: track.bpm)
            KeyBadge(key: track.key)
        }
        .frame(height: compact ? 26 : 36)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .rowBackground(selected: isSelected)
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


/// A small tag capsule ("dubby").
struct TagPill: View {
    let tag: String

    var body: some View {
        Text(tag)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.accent.opacity(0.18)))
            .foregroundStyle(Theme.accent.opacity(0.95))
            .lineLimit(1)
            .fixedSize()
    }
}


/// The library's Import menu button. macOS already draws a glass pill
/// around toolbar items, so this is just the content: an accent icon,
/// the word, and a small chevron - no second capsule inside the pill.
struct ImportButtonLabel: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Import")
                .font(.system(size: 12, weight: .medium))
            Image(systemName: "chevron.down")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
    }
}
