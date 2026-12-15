import SwiftUI

@main
struct CrossfadeApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var setlist = SetlistStore()
    @StateObject private var previewStore = PreviewStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(setlist)
                .environmentObject(previewStore)
                .frame(minWidth: 1100, minHeight: 700)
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
    }
}

extension Notification.Name {
    static let importFolderRequested = Notification.Name("importFolderRequested")
    static let importRekordboxRequested = Notification.Name("importRekordboxRequested")
    static let exportSetlistRequested = Notification.Name("exportSetlistRequested")
    static let exportRekordboxRequested = Notification.Name("exportRekordboxRequested")
}
