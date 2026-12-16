import SwiftUI
import UniformTypeIdentifiers

struct SetlistBuilderView: View {
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var previewStore: PreviewStore
    @EnvironmentObject var tagStore: TagStore
    @State private var isSequencing = false
    @State private var isDropTargeted = false
    @State private var nextSuggestions: [Suggestion] = []
    @State private var isLoadingSuggestions = false
    @State private var showingStats = false
    @State private var renamingId: String?
    @State private var renameText = ""
    @State private var bridge: BridgePair?
    @AppStorage(Prefs.showMixPlans) private var showMixPlans = true
    @AppStorage(Prefs.minBlendBars) private var minBlendBars = 4
    @AppStorage(Prefs.suggestKeyMatch) private var suggestKeyMatch = false
    @AppStorage(Prefs.suggestBpmMatch) private var suggestBpmMatch = false
    @AppStorage("pref.suggestFavorites") private var suggestFavorites = false
    @AppStorage(Prefs.mixableBpmRange) private var mixableBpmRange = 6.0

    /// How many "Suggested Next" tracks to show at once.
    private static let suggestionCount = 8

    private var suggestedNextTracks: [Track] {
        nextSuggestions.compactMap { suggestion in library.tracks.first { $0.id == suggestion.id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            if setlist.entries.isEmpty {
                ContentUnavailableView {
                    Label("\(setlist.activeName) is empty", systemImage: "music.note.list")
                } description: {
                    Text("Double-click or drag tracks in from the Library. Crossfade scores every transition and lines mixes up on phrases.")
                }
            } else {
                let tracks = setlist.entries.map { library.latest($0.track) }
                let timeline = SetTimeline(tracks: tracks, minBlendBars: minBlendBars)
                SetOverviewView(tracks: tracks, timeline: timeline)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                ScrollViewReader { proxy in
                List {
                    ForEach(Array(setlist.entries.enumerated()), id: \.element.id) { index, entry in
                        setRow(index: index, entry: entry, timeline: timeline)
                    }
                    .onMove { setlist.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        for offset in offsets { setlist.remove(setlist.entries[offset].track) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: previewStore.selectedTrack?.id) { _, id in
                    guard let entry = setlist.entries.first(where: { $0.track.id == id }) else { return }
                    DispatchQueue.main.async { proxy.scrollTo(entry.id) }
                }
                }

                TransitionPreviewBanner()
                    .padding(.horizontal, 10)
                    .padding(.top, 8)

                if !setlist.entries.isEmpty {
                    SuggestNextView(
                        tracks: suggestedNextTracks,
                        after: setlist.entries.last.map { library.latest($0.track) },
                        isLoading: isLoadingSuggestions,
                        keyMatch: $suggestKeyMatch,
                        bpmMatch: $suggestBpmMatch,
                        favoritesOnly: $suggestFavorites,
                        bpmRange: mixableBpmRange,
                        onRefresh: { Task { await loadSuggestions(shuffle: true) } },
                        onSelect: { previewStore.select($0, in: suggestedNextTracks) },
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
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .padding(6)
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            AmbientBackground(
                trackColor: previewStore.selectedTrack?.key.map(Theme.keyColor),
                playing: previewStore.isPlaying
            )
        )
        .onDrop(of: [.plainText, .utf8PlainText, .text], isTargeted: $isDropTargeted) { providers in
            let wanted = providers.filter { $0.canLoadObject(ofClass: NSString.self) }
            guard !wanted.isEmpty else { return false }
            for provider in wanted {
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let id = object as? String else { return }
                    Task { @MainActor in
                        guard let track = library.tracks.first(where: { $0.id == id }) else { return }
                        setlist.add(track)
                        await loadSuggestions()
                    }
                }
            }
            return true
        }
        .navigationTitle("\(setlist.activeName)\(setlist.activeIsUnsaved ? " — unsaved" : "") (\(setlist.entries.count))")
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
                                Text(saved.unsaved ? "\(saved.name) (unsaved)" : saved.name)
                            }
                        }
                    }
                    Divider()
                    if setlist.activeIsUnsaved {
                        Button("Save Set…") { renamingId = "save"; renameText = setlist.suggestedName() }
                    }
                    Button("New Set") { setlist.startFreshSet() }
                    Button("Rename Current…") {
                        renamingId = setlist.activeId
                        renameText = setlist.activeName
                    }
                    Button("Duplicate Current") {
                        if let id = setlist.activeId { setlist.duplicateSetlist(id) }
                    }
                    Divider()
                    Button("Send Set to Rekordbox") {
                        NotificationCenter.default.post(name: .sendSetToRekordboxRequested, object: nil)
                    }
                    Button("Export All Setlists to Rekordbox (XML)") {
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
                SendToRekordboxButton(disabled: setlist.entries.isEmpty) {
                    NotificationCenter.default.post(name: .sendSetToRekordboxRequested, object: nil)
                }
                .help("Make this set a new Rekordbox playlist, ready to drag onto your USB")
            }
            ToolbarItem {
                Button {
                    showingStats = true
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                }
                .help("Set statistics")
                .popover(isPresented: $showingStats) {
                    SetStatsView(entries: setlist.entries.map { entry in
                        var updated = entry
                        updated.track = library.latest(entry.track)
                        return updated
                    })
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
            renamingId == "save" ? "Save Set" : renamingId == "new" ? "New Setlist" : "Rename Setlist",
            isPresented: Binding(get: { renamingId != nil }, set: { if !$0 { renamingId = nil } })
        ) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingId = nil }
            Button(renamingId == "save" ? "Save" : renamingId == "new" ? "Create" : "Rename") {
                if renamingId == "save" {
                    setlist.save(as: renameText)
                } else if renamingId == "new" {
                    setlist.createSetlist(name: renameText.isEmpty ? "New Set" : renameText)
                } else if let id = renamingId {
                    setlist.renameSetlist(id, to: renameText)
                }
                renamingId = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .autoSequenceRequested)) { _ in
            guard setlist.entries.count >= 3, !isSequencing else { return }
            Task { await autoSequence() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bridgeRequested)) { note in
            guard let request = note.object as? BridgeRequest,
                  let to = library.tracks.first(where: { $0.id == request.toId }),
                  let fromEntry = request.fromId.flatMap({ id in setlist.entries.first { $0.track.id == id } })
                    ?? setlist.entries.last
            else { return }
            bridge = BridgePair(from: library.latest(fromEntry.track), to: to)
        }
        .sheet(item: $bridge) { pair in
            BridgeView(from: pair.from, to: pair.to) { route in
                insertBridge(route, from: pair.from, to: pair.to)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveSetRequested)) { _ in
            renamingId = setlist.activeIsUnsaved ? "save" : setlist.activeId
            renameText = setlist.activeIsUnsaved ? setlist.suggestedName() : setlist.activeName
        }
        .task(id: setlist.entries.count) {
            await loadSuggestions()
        }
        .onChange(of: suggestKeyMatch) { Task { await loadSuggestions() } }
        .onChange(of: suggestBpmMatch) { Task { await loadSuggestions() } }
        .onChange(of: suggestFavorites) { Task { await loadSuggestions() } }
    }

    /// One set row with its transition connector, actions and menu.
    private func setRow(index: Int, entry: SetlistEntry, timeline: SetTimeline) -> some View {
        let track = library.latest(entry.track)
        let previous: Track? = index > 0 ? library.latest(setlist.entries[index - 1].track) : nil
        let selected = previewStore.selectedTrack?.id == entry.track.id
        let previewMix: (() -> Void)? = previous.map { prev in
            { TransitionPlayer.shared.preview(from: prev, to: track, minBlendBars: minBlendBars) }
        }
        let findBridge: (() -> Void)? = previous.map { prev in
            { bridge = BridgePair(from: prev, to: track) }
        }
        let estimated: Double? = index > 0 && timeline.slots[index - 1].estimated ? timeline.slots[index - 1].mixOut : nil
        let plan: MixPlan? = showMixPlans ? previous.flatMap { MixPlan.plan(from: $0, to: track, minBlendBars: minBlendBars) } : nil
        return SetlistRow(
            index: index + 1,
            entry: entry,
            isSelected: selected,
            isPlaying: previewStore.isPlaying && selected,
            energy: track.vibe?.energy,
            transitionFromPrevious: previous?.transition(to: track),
            isFirst: index == 0,
            isFavorite: tagStore.isFavorite(entry.track.id),
            onBridge: findBridge,
            onPreviewMix: previewMix,
            setTime: timeline.slots[index].start,
            estimatedMixIn: estimated,
            mixPlan: plan
        )
        .contentShape(Rectangle())
        .onTapGesture {
            previewStore.select(track, in: setlist.entries.map { library.latest($0.track) })
        }
        .contextMenu {
            Button("Play") { previewStore.play(track, in: setlist.entries.map { library.latest($0.track) }) }
            Divider()
            if let previewMix, let findBridge {
                Button("Hear Mix from Previous Track", action: previewMix)
                Button("Find a Bridge from Previous Track…", action: findBridge)
                Divider()
            }
            Button(tagStore.isFavorite(entry.track.id) ? "Remove from Favorites" : "Add to Favorites") {
                tagStore.toggleFavorite(entry.track.id)
            }
            Button(entry.pinned ? "Unpin" : "Pin to this position") {
                setlist.togglePin(entry.track)
            }
            Button("Move to Start") { setlist.insert(entry.track, at: 0) }
                .disabled(index == 0)
            Button("Move to End") { setlist.insert(entry.track, at: setlist.entries.count) }
                .disabled(index == setlist.entries.count - 1)
            Divider()
            Button("Show Info & Similar Tracks") { TrackActions.showInfo(track) }
            Button("Show in Finder") { TrackActions.showInFinder(track) }
            Button("Copy “Artist – Title”") { TrackActions.copyName(track) }
            Divider()
            Button("Remove from Setlist", role: .destructive) {
                setlist.remove(entry.track)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
    }

    /// Puts a bridge route into the set: between the two tracks if the
    /// target is already in the set, otherwise right after the start
    /// track, followed by the target.
    private func insertBridge(_ route: BridgeFinder.Route, from: Track, to: Track) {
        var entries = setlist.entries
        let existing = Set(entries.map(\.track.id))
        let fresh = route.tracks.filter { !existing.contains($0.id) }.map { SetlistEntry(track: $0) }
        if let targetIndex = entries.firstIndex(where: { $0.track.id == to.id }) {
            entries.insert(contentsOf: fresh, at: targetIndex)
        } else {
            let startIndex = entries.firstIndex(where: { $0.track.id == from.id }).map { $0 + 1 } ?? entries.count
            entries.insert(contentsOf: fresh + [SetlistEntry(track: to)], at: startIndex)
        }
        setlist.entries = entries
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

    /// Like Rekordbox's Related Tracks: the best few to follow the last
    /// song, optionally narrowed to harmonic keys and/or a BPM range.
    /// `shuffle` draws others from the strong matches instead.
    private func loadSuggestions(shuffle: Bool = false) async {
        let inSetlist = Set(setlist.entries.map { $0.track.id })
        let last = setlist.entries.last.map { library.latest($0.track) }
        let candidates = library.tracks.filter { track in
            guard !inSetlist.contains(track.id) else { return false }
            if suggestFavorites, !tagStore.isFavorite(track.id) { return false }
            if suggestKeyMatch, let lastKey = last?.key {
                guard let key = track.key, key.distance(to: lastKey) <= 1.5 else { return false }
            }
            if suggestBpmMatch, let lastBpm = last?.bpm {
                guard let bpm = track.bpm, abs(bpm - lastBpm) <= mixableBpmRange else { return false }
            }
            return true
        }.map(\.id)
        guard !candidates.isEmpty else {
            nextSuggestions = []
            return
        }
        isLoadingSuggestions = true
        defer { isLoadingSuggestions = false }
        nextSuggestions = await library.suggestNext(
            after: last?.id, candidates: candidates, limit: Self.suggestionCount,
            shuffle: shuffle, excluding: shuffle ? nextSuggestions.map(\.id) : [],
            setIds: setlist.entries.map(\.track.id))
    }
}

struct SuggestNextView: View {
    let tracks: [Track]
    /// The set's last song - what the suggestions follow.
    let after: Track?
    let isLoading: Bool
    @Binding var keyMatch: Bool
    @Binding var bpmMatch: Bool
    @Binding var favoritesOnly: Bool
    let bpmRange: Double
    let onRefresh: () -> Void
    let onSelect: (Track) -> Void
    let onAdd: (Track) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SectionLabel(title: "Suggested Next", systemImage: "sparkles")
                Spacer()
                FilterChip(title: "★", isOn: $favoritesOnly)
                    .help("Only your favorites")
                FilterChip(title: "Key", isOn: $keyMatch)
                    .help("Only harmonic keys: same, relative, or ±1 on the Camelot wheel")
                FilterChip(title: "BPM ±\(bpmRange.formatted(.number.precision(.fractionLength(0...1))))", isOn: $bpmMatch)
                    .help("Only tracks within the mixable BPM range (set in Settings)")
                if isLoading {
                    ProgressView().controlSize(.mini).frame(width: 14)
                } else {
                    Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                        .help("Show other good matches")
                }
            }
            if tracks.isEmpty && !isLoading {
                Text(keyMatch || bpmMatch || favoritesOnly ? "Nothing matches these filters." : "No suggestions yet.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(tracks) { track in
                            SuggestionRow(track: track, detail: relation(of: track),
                                          onSelect: onSelect, onAdd: onAdd)
                        }
                    }
                    // Room for the overlay scroller, so it never sits on
                    // top of the + buttons.
                    .padding(.trailing, 14)
                }
                .frame(maxHeight: 200)
                .scrollIndicators(.automatic)
            }
        }
        .panel(padding: 9)
    }

    /// "Same key · +2 BPM" - how this track sits against the last one.
    private func relation(of track: Track) -> String? {
        guard let after else { return nil }
        var parts: [String] = []
        if let a = after.key, let b = track.key {
            switch a.distance(to: b) {
            case 0: parts.append("same key")
            case 1: parts.append("relative")
            case 1.5: parts.append(b.number == a.number % 12 + 1 ? "+1 key" : "−1 key")
            default: break
            }
        }
        if let a = after.bpm, let b = track.bpm {
            let delta = (b - a).rounded()
            parts.append(delta == 0 ? "same BPM" : String(format: "%+.0f BPM", delta))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Small on/off pill for narrowing suggestions.
struct FilterChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(isOn ? Theme.accent.opacity(0.85) : Theme.panelStrong))
                .foregroundStyle(isOn ? Color.white : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}

struct SetlistRow: View {
    let index: Int
    let entry: SetlistEntry
    var isSelected = false
    var isPlaying = false
    var energy: Double? = nil
    let transitionFromPrevious: TransitionScore?
    var isFirst = false
    var isFavorite = false
    var onBridge: (() -> Void)? = nil
    var onPreviewMix: (() -> Void)? = nil
    /// When this track comes in, in seconds into the set.
    var setTime: Double? = nil
    /// Bar-count guess for the mix point when there's no phrase plan.
    var estimatedMixIn: Double? = nil
    var mixPlan: MixPlan? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isFirst {
                TransitionConnector(score: transitionFromPrevious, plan: mixPlan, estimatedMixIn: estimatedMixIn,
                                    onBridge: onBridge, onPreviewMix: onPreviewMix,
                                    previewId: entry.track.id)
            }
            HStack(spacing: 10) {
                Group {
                    if isPlaying {
                        NowPlayingBars(color: .black).transition(.opacity)
                    } else {
                        Text("\(index)")
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.black : .secondary)
                    }
                }
                .frame(width: 22, height: 22)
                .animation(.easeInOut(duration: 0.3), value: isPlaying)
                .background(Circle().fill(isSelected ? Theme.accent : Theme.panelStrong))
                TrackArt(track: entry.track, size: 32, glow: isPlaying)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.track.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isPlaying ? Theme.accent : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(entry.track.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.ok)
                }
                if entry.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                        .help("Pinned - Auto-Sequence keeps it in this position")
                }
                if let setTime {
                    Text(formatSetTime(setTime))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(minWidth: 44, alignment: .trailing)
                        .help("Comes in \(formatSetTime(setTime)) into the set")
                }
                EnergyMeter(energy: energy)
                BPMLabel(bpm: entry.track.bpm)
                KeyBadge(key: entry.track.key)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .rowBackground(selected: isSelected)
        }
    }
}

/// The link between two setlist tracks: transition quality, BPM/key
/// change, and the phrase-aligned mix point, drawn as a short rail so
/// the set reads top to bottom like a timeline.
struct TransitionConnector: View {
    let score: TransitionScore?
    let plan: MixPlan?
    var estimatedMixIn: Double? = nil
    var onBridge: (() -> Void)? = nil
    var onPreviewMix: (() -> Void)? = nil
    /// The incoming track's id - lights the preview button while its mix plays.
    var previewId: String? = nil
    @ObservedObject private var transitionPlayer = TransitionPlayer.shared
    @State private var hovering = false

    private var label: String { score?.qualityLabel ?? "Unscored" }
    private var color: Color { score == nil ? Color.secondary : Theme.qualityColor(label) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(color.opacity(score == nil ? 0.3 : 0.7))
                .frame(width: 2)
                .frame(maxHeight: .infinity)
                .padding(.leading, 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(label.uppercased())
                        .font(.system(size: 9, weight: .heavy))
                        .tracking(0.5)
                        .foregroundStyle(color)
                    if let score {
                        Text(bpmText(score))
                        Text("·").foregroundStyle(.quaternary)
                        Text(keyText(score))
                    } else {
                        Text("needs BPM, key and vibe on both tracks")
                    }
                    if let plan {
                        Text("·").foregroundStyle(.quaternary)
                        Image(systemName: "arrow.triangle.merge")
                            .foregroundStyle(Theme.accent)
                        Text("in at \(formatTime(plan.startInA))")
                            .foregroundStyle(.primary)
                        Text(plan.blendBars > 0 ? "\(plan.blendBars)-bar blend" : "quick swap")
                    } else if let estimatedMixIn {
                        Text("·").foregroundStyle(.quaternary)
                        Image(systemName: "arrow.triangle.merge")
                        Text("in at ~\(formatTime(estimatedMixIn))")
                            .help("No phrase analysis on these tracks - estimated as 32 bars from the end")
                    }
                }
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                if let plan {
                    ForEach(plan.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.ok)
                    }
                }
            }
            .padding(.vertical, 5)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                if let onBridge, hovering || label == "Rough" {
                    ConnectorButton(title: "Bridge", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                    prominent: label == "Rough", action: onBridge)
                        .help("Find tracks to put in between, so this change happens gradually")
                        .transition(.opacity)
                }
                if let onPreviewMix {
                    let playing = transitionPlayer.isActive && transitionPlayer.incomingId == previewId
                    ConnectorButton(title: playing ? "Stop" : "Hear Mix",
                                    systemImage: playing ? "stop.fill" : "headphones",
                                    prominent: playing) {
                        playing ? transitionPlayer.stop() : onPreviewMix()
                    }
                    .help("Play this transition as it would sound: the outgoing track into this one, beatmatched at the mix point")
                }
            }
            .padding(.top, 4)
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help(plan == nil
              ? "Transition score from BPM, key and vibe"
              : "\(planDetail(plan!)). Phrase-aligned from Rekordbox's phrase analysis: this track's intro ends exactly as the previous track's last phrase ends.")
    }

    private func bpmText(_ score: TransitionScore) -> String {
        score.bpmDelta < 0.5 ? "same BPM" : String(format: "±%.0f BPM", score.bpmDelta)
    }

    private func keyText(_ score: TransitionScore) -> String {
        switch score.keyDistance {
        case 0: return "same key"
        case ..<1.6: return "harmonic"
        case ..<3: return "key shift"
        default: return "key clash"
        }
    }

    private func planDetail(_ plan: MixPlan) -> String {
        var parts = ["\(plan.barsBeforeEnd) bars before the end, over the \(plan.aPhraseAtStart)"]
        if let lands = plan.bLandsOn { parts.append("next track's \(lands) lands as this ends") }
        return parts.joined(separator: " · ")
    }
}

/// Whole-set summary: running time, BPM range, and the energy curve.
struct SetOverviewView: View {
    let tracks: [Track]
    let timeline: SetTimeline

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 16) {
            stat("Tracks", "\(tracks.count)")
            stat("Est. Set Time", formatSetLength(timeline.length))
                .help(timeline.breakdown)
            stat("BPM", bpmText)
            VStack(alignment: .leading, spacing: 3) {
                SectionLabel(title: "Energy")
                EnergyCurve(values: tracks.map { $0.vibe?.energy })
                    .frame(height: 30)
            }
            .frame(maxWidth: .infinity)
        }
            if tracks.count > 1 {
                Text(timeline.breakdown)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .panel(padding: 10)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title: title)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
        }
        .fixedSize()
    }

    private var bpmText: String {
        let bpms = tracks.compactMap(\.bpm).filter { $0 > 0 }
        guard let lo = bpms.min(), let hi = bpms.max() else { return "—" }
        return Int(lo.rounded()) == Int(hi.rounded())
            ? String(format: "%.0f", lo)
            : String(format: "%.0f–%.0f", lo, hi)
    }
}

/// Smooth energy line across the set; gaps where a track isn't analyzed.
struct EnergyCurve: View {
    let values: [Double?]

    var body: some View {
        GeometryReader { geo in
            let points = values.enumerated().compactMap { i, v -> CGPoint? in
                guard let v else { return nil }
                let x = values.count > 1 ? geo.size.width * CGFloat(i) / CGFloat(values.count - 1) : geo.size.width / 2
                return CGPoint(x: x, y: geo.size.height * (1 - CGFloat(min(max(v, 0), 1))))
            }
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: geo.size.height))
                        for p in points { path.addLine(to: p) }
                        path.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(
                        colors: [Theme.energyColor(0.9).opacity(0.35), Theme.energyColor(0.1).opacity(0.05)],
                        startPoint: .top, endPoint: .bottom))
                    Path { path in
                        path.move(to: points[0])
                        for p in points.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(
                        LinearGradient(colors: [Theme.energyColor(0.15), Theme.energyColor(0.85)],
                                       startPoint: .bottom, endPoint: .top),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    Circle()
                        .fill(Theme.energyColor(1 - Double(p.y / max(geo.size.height, 1))))
                        .frame(width: 4, height: 4)
                        .position(p)
                }
                if points.isEmpty {
                    Text("Analyze tracks to see the energy curve")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}


/// The two ends of a bridge, for the sheet.
struct BridgePair: Identifiable {
    var id: String { from.id + ">" + to.id }
    let from: Track
    let to: Track
}


/// Small pill button on a transition connector.
struct ConnectorButton: View {
    let title: String
    let systemImage: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(prominent ? Theme.accent.opacity(0.85) : Theme.panelStrong))
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .foregroundStyle(prominent ? Color.white : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}


/// While a "Hear Mix" preview plays: which mix, where it is, and Stop.
struct TransitionPreviewBanner: View {
    @ObservedObject private var player = TransitionPlayer.shared

    var body: some View {
        Group {
            if player.isActive {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "headphones")
                            .foregroundStyle(Theme.accent)
                        Text(player.outgoingTitle).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                        Text(player.incomingTitle).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(Theme.accent)
                        Spacer(minLength: 6)
                        Text("\(formatTime(player.elapsed)) / \(formatTime(player.length))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button { player.stop() } label: {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.plain)
                        .help("Stop (space)")
                    }
                    .font(.caption.weight(.medium))
                    GeometryReader { geo in
                        let w = geo.size.width
                        let frac = player.length > 0 ? min(1, player.elapsed / player.length) : 0
                        let drop = player.length > 0 ? player.dropAt / player.length : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.panelStrong)
                            Capsule().fill(Theme.accent.opacity(0.8))
                                .frame(width: w * frac)
                                .animation(.linear(duration: 1), value: frac)
                            Rectangle().fill(Color.white.opacity(0.8))
                                .frame(width: 2, height: 9)
                                .offset(x: w * drop - 1)
                                .help("The incoming track's first beat")
                        }
                    }
                    .frame(height: 5)
                    if !player.detail.isEmpty {
                        Text(player.detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .panel(padding: 9)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let error = player.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.ok)
                    .panel(padding: 8)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: player.isActive)
    }
}
