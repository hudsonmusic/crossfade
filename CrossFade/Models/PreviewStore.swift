import AppKit
import Combine
import Foundation

/// Which track (if any) is loaded in the bottom preview/player bar, and
/// which list it was picked from - so ↑/↓ move through *that* list
/// (library as currently filtered/sorted, or the setlist).
@MainActor
final class PreviewStore: ObservableObject {
    @Published var selectedTrack: Track?
    /// Bumped by the space bar; PreviewBar toggles play/pause on change.
    @Published private(set) var playPauseRequests = 0
    /// True while a track is playing (mirrored from the player) - used to
    /// keep playing when arrowing to the next track.
    @Published var isPlaying = false

    private var context: [Track] = []

    /// Selects `track`, remembering the list it came from for ↑/↓.
    func select(_ track: Track, in list: [Track]) {
        context = list
        selectedTrack = track
        prefetchNeighbors()
    }

    func move(by offset: Int) {
        guard let current = selectedTrack,
              let idx = context.firstIndex(where: { $0.id == current.id }) else {
            if let first = context.first { selectedTrack = first }
            return
        }
        let next = idx + offset
        guard context.indices.contains(next) else { return }
        selectedTrack = context[next]
        prefetchNeighbors()
    }

    /// Return: adds the selected track to the open set (once).
    func addSelected(to setlist: SetlistStore) {
        guard let track = selectedTrack else { return }
        setlist.add(track)
    }

    /// Delete: takes the selected track out of the open set. Never touches
    /// the library. When you're browsing the set itself, the selection
    /// moves on to the next track so you can keep deleting.
    func removeSelected(from setlist: SetlistStore) {
        guard let track = selectedTrack,
              setlist.entries.contains(where: { $0.track.id == track.id }) else { return }
        let browsingSet = context.map(\.id) == setlist.entries.map(\.track.id)
        setlist.remove(track)
        guard browsingSet, let idx = context.firstIndex(where: { $0.id == track.id }) else { return }
        context.remove(at: idx)
        if context.isEmpty {
            selectedTrack = nil
        } else {
            selectedTrack = context[min(idx, context.count - 1)]
            prefetchNeighbors()
        }
    }

    /// Select a track and start playing it (context menu > Play).
    private var playOnLoad: String?

    func play(_ track: Track, in list: [Track]) {
        if selectedTrack?.id == track.id {
            if !isPlaying { requestPlayPause() }
            return
        }
        playOnLoad = track.id
        select(track, in: list)
    }

    /// True once if `id` was asked to play when it loads.
    func takePlayOnLoad(_ id: String) -> Bool {
        guard playOnLoad == id else { return false }
        playOnLoad = nil
        return true
    }

    func requestPlayPause() {
        guard selectedTrack != nil else { return }
        playPauseRequests += 1
    }

    /// Draws the waveforms of the tracks around the selection in the
    /// background, so arrowing through a list never waits on one.
    private func prefetchNeighbors() {
        guard let current = selectedTrack,
              let idx = context.firstIndex(where: { $0.id == current.id }) else { return }
        let around = [idx + 1, idx - 1, idx + 2].filter { context.indices.contains($0) }
        let urls = around.compactMap {
            context[$0].filePath.isEmpty ? nil : URL(fileURLWithPath: context[$0].filePath)
        }
        if PlayerStyle.current == .deck {
            BandWaveform.prefetch(urls)
        } else {
            WaveformExtractor.prefetch(urls)
        }
    }
}

/// App-wide keys: space = play/pause, ↑/↓ = previous/next track in the
/// list you're browsing, Return = add it to the set, Delete = take it out
/// of the set, F = favorite. Ignored while typing in a text field, and when a
/// modifier key is held (so ⌘↑ etc. keep their usual meaning).
@MainActor
final class KeyboardControls {
    private var monitor: Any?

    func install(preview: PreviewStore, setlist: SetlistStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak preview, weak setlist] event in
            guard let preview, let setlist else { return event }
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty == false { return event }
            // Typing in a text field / text view: leave keys alone.
            if let responder = event.window?.firstResponder, responder is NSText || responder is NSTextView {
                return event
            }
            // Only the main window (not sheets, popovers, Settings).
            guard let window = event.window, !window.isKind(of: NSPanel.self), window.sheetParent == nil,
                  window.attachedSheet == nil,
                  !(window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") ?? false)
            else { return event }
            switch event.keyCode {
            case 49: // space
                // A transition preview playing: space stops it.
                if TransitionPlayer.shared.isActive {
                    TransitionPlayer.shared.stop()
                    return nil
                }
                preview.requestPlayPause()
                return nil
            case 3: // f - star / unstar the selected track
                guard let track = preview.selectedTrack, let tags = TagStore.shared else { return event }
                tags.toggleFavorite(track.id)
                return nil
            case 126: // up
                preview.move(by: -1)
                return nil
            case 125: // down
                preview.move(by: 1)
                return nil
            case 36, 76: // return, keypad enter
                guard preview.selectedTrack != nil else { return event }
                preview.addSelected(to: setlist)
                return nil
            case 51, 117: // delete, forward delete
                guard preview.selectedTrack != nil else { return event }
                preview.removeSelected(from: setlist)
                return nil
            default:
                return event
            }
        }
    }
}
