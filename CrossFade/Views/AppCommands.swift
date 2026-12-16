import SwiftUI

/// Menu bar: Set menu.
struct SetCommands: Commands {
    @ObservedObject var library: LibraryStore
    @ObservedObject var setlist: SetlistStore
    @ObservedObject var preview: PreviewStore

    var body: some Commands {
        CommandMenu("Set") {
            let selected = preview.selectedTrack
            let inSet = selected.map { t in setlist.entries.contains { $0.track.id == t.id } } ?? false
            Button("Add Selected Track") { preview.addSelected(to: setlist) }
                .disabled(selected == nil || inSet)
            Button("Add Selected Track to Start") {
                if let selected { setlist.insert(selected, at: 0) }
            }
            .disabled(selected == nil)
            Button("Remove Selected Track") { preview.removeSelected(from: setlist) }
                .disabled(!inSet)
            Divider()
            Button("Hear Mix into Selected Track") {
                guard let selected, let last = setlist.entries.last(where: { $0.track.id != selected.id }) else { return }
                let bars = UserDefaults.standard.object(forKey: Prefs.minBlendBars) as? Int ?? 4
                TransitionPlayer.shared.preview(from: library.latest(last.track), to: library.latest(selected), minBlendBars: bars)
            }
            .disabled(selected == nil || setlist.entries.isEmpty || inSet)
            Button("Find a Bridge to Selected Track…") {
                if let selected {
                    NotificationCenter.default.post(name: .bridgeRequested, object: BridgeRequest(toId: selected.id))
                }
            }
            .disabled(selected == nil || setlist.entries.isEmpty || inSet)
            Button("Stop Mix Preview") { TransitionPlayer.shared.stop() }
            Divider()
            Button("Auto-Sequence Set") {
                NotificationCenter.default.post(name: .autoSequenceRequested, object: nil)
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(setlist.entries.count < 3)
        }
    }
}

/// Menu bar: Controls menu (playback and the selected track).
struct ControlsCommands: Commands {
    @ObservedObject var library: LibraryStore
    @ObservedObject var setlist: SetlistStore
    @ObservedObject var preview: PreviewStore
    @ObservedObject var tags: TagStore
    @AppStorage(Prefs.playerStyle) private var style: PlayerStyle = .compact

    var body: some Commands {
        CommandMenu("Controls") {
            let selected = preview.selectedTrack
            // Space is handled by the window (so it still types in text
            // fields); the menu item mirrors it without a key equivalent.
            Button(preview.isPlaying ? "Pause" : "Play") { preview.requestPlayPause() }
                .disabled(selected == nil)
            Button("Previous Track") { preview.move(by: -1) }
                .disabled(selected == nil)
            Button("Next Track") { preview.move(by: 1) }
                .disabled(selected == nil)
            Divider()
            Button(selected.map { tags.isFavorite($0.id) } == true ? "Remove from Favorites" : "Add to Favorites") {
                if let selected { tags.toggleFavorite(selected.id) }
            }
            .disabled(selected == nil)
            Button("Show Info & Similar Tracks") {
                if let selected { TrackActions.showInfo(selected) }
            }
            .keyboardShortcut("i", modifiers: [.command])
            .disabled(selected == nil)
            Button("Show in Finder") {
                if let selected { TrackActions.showInFinder(selected) }
            }
            .disabled(selected == nil)
            Button("Copy “Artist – Title”") {
                if let selected { TrackActions.copyName(selected) }
            }
            .disabled(selected == nil)
            Divider()
            Button(style == .deck ? "Use Compact Player" : "Use Deck Player") {
                style = style == .deck ? .compact : .deck
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        }
    }
}

/// Help menu: our own guide instead of the empty Help Book.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Crossfade Help") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: [.command])
            Divider()
            Button("What's New in Crossfade") {
                NSWorkspace.shared.open(URL(string: "https://github.com/hudsonmusic/crossfade/releases")!)
            }
            Button("Report a Problem…") {
                NSWorkspace.shared.open(URL(string: "https://github.com/hudsonmusic/crossfade/issues/new")!)
            }
        }
    }
}
