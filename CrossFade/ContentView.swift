import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    @State private var showingRekordboxImport = false
    @State private var showingInspector = false
    @State private var rekordboxExport: RekordboxExportResult?
    @State private var isExportingRekordbox = false
    @State private var sentSet: RekordboxExportResult?
    @State private var keyboard = KeyboardControls()

    var body: some View {
        // Player bar sits *below* the split view (not a safe-area inset
        // over it): NavigationSplitView columns don't honor an outer
        // safeAreaInset, so the bar used to cover the bottom of the lists.
        VStack(spacing: 0) {
            mainSplit
            PreviewBar()
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowCloseGuard())
        .overlay(alignment: .top) { UpdateBanner() }
        .onAppear {
            keyboard.install(preview: previewStore, setlist: setlist)
            // With "Keyboard navigation" on, macOS puts the cursor in the
            // first text field (the library search) when the window opens,
            // and space then types instead of playing. Start with nothing
            // focused; clicking the search box still focuses it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
                    if window.firstResponder is NSText { window.makeFirstResponder(nil) }
                }
            }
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
        .onReceive(NotificationCenter.default.publisher(for: .exportRekordboxRequested)) { _ in
            Task { await exportToRekordbox() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sendSetToRekordboxRequested)) { _ in
            Task { await sendSetToRekordbox() }
        }
        .alert(
            "Ready for Rekordbox",
            isPresented: Binding(get: { sentSet != nil }, set: { if !$0 { sentSet = nil } }),
            presenting: sentSet
        ) { result in
            Button("Open Rekordbox") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.outputPath)])
                RekordboxExporter.openRekordbox()
            }
            Button("Done", role: .cancel) {}
        } message: { result in
            Text(Self.sendSummary(result))
        }
        .alert(
            "Exported to Rekordbox",
            isPresented: Binding(get: { rekordboxExport != nil }, set: { if !$0 { rekordboxExport = nil } }),
            presenting: rekordboxExport
        ) { result in
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.outputPath)])
            }
            Button("OK", role: .cancel) {}
        } message: { result in
            Text(Self.exportSummary(result))
        }
        .sheet(isPresented: $showingRekordboxImport) {
            RekordboxImportView()
        }
        .alert("Something went wrong", isPresented: .constant(library.lastError != nil)) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
    }

    private var mainSplit: some View {
        NavigationSplitView {
            LibraryView()
                .navigationSplitViewColumnWidth(min: 340, ideal: 420, max: 520)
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
        .inspector(isPresented: $showingInspector) {
            TrackInspectorView(track: previewStore.selectedTrack)
                .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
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

    private func exportToRekordbox() async {
        guard !isExportingRekordbox else { return }
        guard setlist.setlists.contains(where: { !$0.entries.isEmpty }) else {
            library.lastError = "All your setlists are empty - nothing to export."
            return
        }
        isExportingRekordbox = true
        defer { isExportingRekordbox = false }
        do {
            rekordboxExport = try await RekordboxExporter.export(setlist.setlists)
        } catch {
            library.lastError = "Couldn't export to Rekordbox: \(error.localizedDescription)"
        }
    }

    private func sendSetToRekordbox() async {
        guard !setlist.entries.isEmpty else { return }
        let tracks = setlist.entries.map { library.latest($0.track) }
        do {
            sentSet = try await RekordboxExporter.exportPlaylist(name: setlist.activeName, tracks: tracks)
        } catch {
            library.lastError = "Couldn't make the Rekordbox playlist: \(error.localizedDescription)"
        }
    }

    private static func sendSummary(_ r: RekordboxExportResult) -> String {
        let name = URL(fileURLWithPath: r.outputPath).lastPathComponent
        var lines = ["Saved \(r.trackCount) tracks as “\(name)”."]
        if !r.missingTitles.isEmpty {
            let sample = r.missingTitles.prefix(3).joined(separator: ", ")
            lines.append("⚠️ \(r.missingTitles.count) left out - no file found (is the USB plugged in?): \(sample)\(r.missingTitles.count > 3 ? "…" : "")")
        }
        lines.append("""

        In Rekordbox:
        1. Drag “\(name)” from the Finder window onto Playlists in the sidebar (or File → Import → Import Playlist).
        2. Drag the new playlist onto your USB under Devices.
        """)
        return lines.joined(separator: "\n")
    }

    private static func exportSummary(_ r: RekordboxExportResult) -> String {
        var lines = ["\(r.playlistCount) setlist\(r.playlistCount == 1 ? "" : "s") (\(r.trackCount) tracks) saved to \(r.outputPath)."]
        if r.matchedCount > 0 {
            lines.append("\(r.matchedCount) tracks link to your existing Rekordbox collection.")
        }
        if !r.newTrackTitles.isEmpty {
            lines.append("\(r.newTrackTitles.count) aren't in your collection yet and will be added when you import.")
        }
        if !r.missingTitles.isEmpty {
            let sample = r.missingTitles.prefix(3).joined(separator: ", ")
            lines.append("⚠️ \(r.missingTitles.count) have no file (is the USB plugged in?): \(sample)\(r.missingTitles.count > 3 ? "…" : "")")
        }
        lines.append("""

        To import in Rekordbox (first time only): Preferences → Advanced → Database → rekordbox xml → Imported Library, choose this file, then tick "rekordbox xml" under Preferences → View → Layout.
        Then in the sidebar, open rekordbox xml → Playlists → Crossfade, right-click a setlist → Import Playlist.
        """)
        return lines.joined(separator: "\n")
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

/// Asks about unsaved sets when the window's close button / ⌘W is used,
/// *before* the window goes away (so Cancel really keeps it open). Wraps
/// SwiftUI's own window delegate and forwards everything else to it.
struct WindowCloseGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { GuardView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class GuardView: NSView {
        private var proxy: Proxy?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, proxy == nil || window.delegate !== proxy else { return }
            let proxy = Proxy(original: window.delegate)
            self.proxy = proxy
            window.delegate = proxy
        }
    }

    private final class Proxy: NSObject, NSWindowDelegate {
        weak var original: NSWindowDelegate?
        init(original: NSWindowDelegate?) { self.original = original }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : nil
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            let ok = MainActor.assumeIsolated { SetlistStore.shared?.confirmUnsavedBeforeClosing() ?? true }
            guard ok else { return false }
            return original?.windowShouldClose?(sender) ?? true
        }
    }
}
