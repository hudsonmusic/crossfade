import SwiftUI

/// Sheet shown when importing from Rekordbox: choose the whole
/// collection, or a single playlist (useful for pulling in just an
/// already-prepped gig playlist rather than an entire USB drive).
struct RekordboxImportView: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [RekordboxPlaylist] = []
    @State private var source: RekordboxSource?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var selection: String? // nil = whole library

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Import from Rekordbox").font(.headline)
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoading)
                .help("Look for a USB again")
            }

            if let source, !isLoading {
                Label(
                    source.kind == "usb" ? "USB: \(source.name)" : source.name,
                    systemImage: source.kind == "usb" ? "externaldrive.fill" : "desktopcomputer"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                if let hint = source.hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isLoading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Reading playlists…").foregroundStyle(.secondary)
                }
            } else if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("You can still import the entire collection below.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            List(selection: $selection) {
                Label("Entire Collection", systemImage: "externaldrive.fill")
                    .tag(String?.none)
                if !playlists.isEmpty {
                    Section("Playlists") {
                        ForEach(playlists) { playlist in
                            HStack {
                                Label(playlist.name, systemImage: "music.note.list")
                                Spacer()
                                if let count = playlist.trackCount {
                                    Text("\(count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(String?.some(playlist.id))
                        }
                    }
                }
            }
            .frame(minHeight: 220)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Import") {
                    Task {
                        await library.importRekordbox(playlistId: selection)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        selection = nil
        let response = await library.listRekordboxPlaylists()
        playlists = response?.playlists ?? []
        source = response?.source
        if response == nil, library.lastError != nil {
            loadError = library.lastError
            library.lastError = nil
        }
        isLoading = false
    }
}
