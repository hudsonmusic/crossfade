import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    @State private var showingRekordboxImport = false
    @State private var showingInspector = false

    var body: some View {
        NavigationSplitView {
            LibraryView()
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 480)
        } detail: {
            SetlistBuilderView()
                .toolbar {
                    ToolbarItem {
                        Button {
                            showingInspector.toggle()
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .help("Track details")
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            PreviewBar()
        }
        .inspector(isPresented: $showingInspector) {
            TrackInspectorView(track: previewStore.selectedTrack)
                .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
        }
        .onReceive(NotificationCenter.default.publisher(for: .importFolderRequested)) { _ in
            presentFolderPicker()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importRekordboxRequested)) { _ in
            showingRekordboxImport = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportSetlistRequested)) { _ in
            presentExportPanel()
        }
        .sheet(isPresented: $showingRekordboxImport) {
            RekordboxImportView()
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

    private func presentExportPanel() {
        guard !setlist.entries.isEmpty else {
            library.lastError = "Setlist is empty - nothing to export."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u") ?? .plainText]
        panel.nameFieldStringValue = "Crossfade Setlist.m3u"
        if panel.runModal() == .OK, let url = panel.url {
            let content = SetlistExporter.m3u(for: setlist.entries)
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                library.lastError = "Couldn't save playlist: \(error.localizedDescription)"
            }
        }
    }
}
