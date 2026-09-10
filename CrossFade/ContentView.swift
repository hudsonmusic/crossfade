import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore

    var body: some View {
        NavigationSplitView {
            LibraryView()
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 480)
        } detail: {
            SetlistBuilderView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importFolderRequested)) { _ in
            presentFolderPicker()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importRekordboxRequested)) { _ in
            Task { await library.importRekordbox() }
        }
        .alert("Import error", isPresented: .constant(library.lastError != nil)) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
    }

    private func presentFolderPicker() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task { await library.importFolder(url.path) }
        }
    }
}
