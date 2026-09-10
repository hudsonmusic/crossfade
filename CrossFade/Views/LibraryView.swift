import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @State private var sortField: SortField = .title
    @State private var filterText: String = ""

    enum SortField: String, CaseIterable, Identifiable {
        case title = "Title", bpm = "BPM", key = "Key", energy = "Energy"
        var id: String { rawValue }
    }

    var filteredSorted: [Track] {
        let filtered = filterText.isEmpty
            ? library.tracks
            : library.tracks.filter {
                $0.title.localizedCaseInsensitiveContains(filterText) ||
                $0.artist.localizedCaseInsensitiveContains(filterText)
            }
        switch sortField {
        case .title: return filtered.sorted { $0.title < $1.title }
        case .bpm: return filtered.sorted { ($0.bpm ?? 0) < ($1.bpm ?? 0) }
        case .key: return filtered.sorted { ($0.key?.description ?? "") < ($1.key?.description ?? "") }
        case .energy: return filtered.sorted { ($0.vibe?.energy ?? 0) < ($1.vibe?.energy ?? 0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Filter", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                Picker("Sort", selection: $sortField) {
                    ForEach(SortField.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
            }
            .padding(8)

            if library.isImporting {
                ImportProgressView(progress: library.importProgress)
                    .padding(8)
            }

            List(filteredSorted) { track in
                LibraryRow(track: track)
                    .contextMenu {
                        Button("Add to Setlist") { setlist.add(track) }
                    }
                    .onTapGesture(count: 2) { setlist.add(track) }
            }
            .listStyle(.inset)
        }
        .navigationTitle("Library (\(library.tracks.count))")
        .toolbar {
            ToolbarItem {
                Menu("Import") {
                    Button("From Folder…") {
                        NotificationCenter.default.post(name: .importFolderRequested, object: nil)
                    }
                    Button("From Rekordbox…") {
                        NotificationCenter.default.post(name: .importRekordboxRequested, object: nil)
                    }
                }
            }
        }
    }
}

struct LibraryRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let bpm = track.bpm {
                Text(String(format: "%.0f", bpm))
                    .font(.caption.monospacedDigit())
                    .frame(width: 32, alignment: .trailing)
                    .fixedSize()
            }
            if let key = track.key {
                Text(key.description)
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
            }
            if !track.isAnalyzed {
                Image(systemName: "waveform.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .help("Not yet analyzed")
            }
        }
        .frame(height: 34)
    }
}


struct ImportProgressView: View {
    let progress: EngineProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let progress, progress.total > 0 {
                ProgressView(value: progress.fraction)
                Text("\(progress.current)/\(progress.total) - \(progress.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                ProgressView()
                Text(progress?.label ?? "Starting…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
