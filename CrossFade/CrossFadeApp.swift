import SwiftUI

@main
struct CrossfadeApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var setlist = SetlistStore()
    @StateObject private var previewStore = PreviewStore()
    @AppStorage(Prefs.accent) private var accent: AccentChoice = .violet

    var body: some Scene {
        WindowGroup {
            ContentView()
                // Rebuilds the views when the accent changes (Theme.accent
                // is read directly by many views).
                .id(accent)
                .environmentObject(library)
                .environmentObject(setlist)
                .environmentObject(previewStore)
                .frame(minWidth: 1100, minHeight: 700)
                // Booth-friendly: DJ software is dark, and the key/energy
                // colors are tuned for a dark background.
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .defaultSize(width: 1440, height: 900)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Folder…") {
                    NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Import from Rekordbox…") {
                    NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("Export Setlist (M3U)…") {
                    NotificationCenter.default.post(name: .exportSetlistRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command])

                Button("Export Setlists to Rekordbox") {
                    NotificationCenter.default.post(name: .exportRekordboxRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(library)
                .tint(Theme.accent)
                .id(accent)
        }
    }
}

extension Notification.Name {
    static let importFolderRequested = Notification.Name("importFolderRequested")
    static let importRekordboxRequested = Notification.Name("importRekordboxRequested")
    static let exportSetlistRequested = Notification.Name("exportSetlistRequested")
    static let exportRekordboxRequested = Notification.Name("exportRekordboxRequested")
}
