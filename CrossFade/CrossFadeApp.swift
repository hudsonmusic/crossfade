import SwiftUI

@main
struct CrossfadeApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var setlist = SetlistStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .environmentObject(setlist)
                .frame(minWidth: 900, minHeight: 600)
        }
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
            }
        }
    }
}

extension Notification.Name {
    static let importFolderRequested = Notification.Name("importFolderRequested")
    static let importRekordboxRequested = Notification.Name("importRekordboxRequested")
}
