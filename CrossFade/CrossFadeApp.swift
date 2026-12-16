import SwiftUI

/// Quitting (⌘Q, or closing the window - it's a one-window app) asks
/// about unsaved sets first.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.startAutomaticChecks()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            SetlistStore.shared?.confirmUnsavedBeforeClosing() == false ? .terminateCancel : .terminateNow
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CrossfadeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = LibraryStore()
    @StateObject private var setlist = SetlistStore()
    @StateObject private var previewStore = PreviewStore()
    @StateObject private var tags = TagStore()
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
                .environmentObject(tags)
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
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await Updater.shared.check(userInitiated: true) }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Set") {
                    setlist.startFreshSet()
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Save Set…") {
                    NotificationCenter.default.post(name: .saveSetRequested, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command])

                Divider()

                Button("Import Folder…") {
                    NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Import from Rekordbox…") {
                    NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Export Setlist (M3U)…") {
                    NotificationCenter.default.post(name: .exportSetlistRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command])

                Button("Send Set to Rekordbox") {
                    NotificationCenter.default.post(name: .sendSetToRekordboxRequested, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Export All Setlists to Rekordbox (XML)") {
                    NotificationCenter.default.post(name: .exportRekordboxRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            SetCommands(library: library, setlist: setlist, preview: previewStore)
            ControlsCommands(library: library, setlist: setlist, preview: previewStore, tags: tags)
            HelpCommands()
        }

        Window("Crossfade Help", id: "help") {
            HelpView().tint(Theme.accent)
        }
        .defaultSize(width: 640, height: 720)
        .windowResizability(.contentMinSize)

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
    static let saveSetRequested = Notification.Name("saveSetRequested")
    static let sendSetToRekordboxRequested = Notification.Name("sendSetToRekordboxRequested")
    /// object: a BridgeRequest
    static let bridgeRequested = Notification.Name("bridgeRequested")
    /// object: track id - select it and open the info panel (Sounds Like).
    static let showTrackInfoRequested = Notification.Name("showTrackInfoRequested")
    static let autoSequenceRequested = Notification.Name("autoSequenceRequested")
}
