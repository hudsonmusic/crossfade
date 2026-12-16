import AppKit
import SwiftUI

/// Context-menu actions shared by library and set rows.
enum TrackActions {
    /// Reveals the file in Finder (read-only - nothing is moved or changed).
    /// The file is only looked up when this is clicked, never while a menu
    /// is built, so menus cost nothing even with the USB slow or unplugged.
    static func showInFinder(_ track: Track) {
        guard !track.filePath.isEmpty, FileManager.default.fileExists(atPath: track.filePath) else {
            let alert = NSAlert()
            alert.messageText = "Can't find this file"
            alert.informativeText = "“\(track.title)” isn't at its saved location. Is the USB plugged in?\n\n\(track.filePath)"
            alert.runModal()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: track.filePath)])
    }

    static func copyName(_ track: Track) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(track.artist) – \(track.title)", forType: .string)
    }

    static func showInfo(_ track: Track) {
        NotificationCenter.default.post(name: .showTrackInfoRequested, object: track.id)
    }
}
