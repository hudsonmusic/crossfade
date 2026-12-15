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
/// list you're browsing. Ignored while typing in a text field, and when a
/// modifier key is held (so ⌘↑ etc. keep their usual meaning).
@MainActor
final class KeyboardControls {
    private var monitor: Any?

    func install(preview: PreviewStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak preview] event in
            guard let preview else { return event }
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
                preview.requestPlayPause()
                return nil
            case 126: // up
                preview.move(by: -1)
                return nil
            case 125: // down
                preview.move(by: 1)
                return nil
            default:
                return event
            }
        }
    }
}
