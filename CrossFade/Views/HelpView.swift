import SwiftUI

/// Help ▸ Crossfade Help: a short, scannable guide to the whole app.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Crossfade Help").font(.title2.weight(.semibold))
                        Text("Build sets that mix: phrase-aware, key-aware, and built for the booth.")
                            .foregroundStyle(.secondary)
                    }
                }

                HelpSection(icon: "square.and.arrow.down", title: "1. Bring in your music") {
                    HelpLine("**Import ▸ From Rekordbox…** reads your USB's Rekordbox playlists. **From Folder…** or dragging files in from Finder works too.")
                    HelpLine("Every track is analyzed once (BPM, key, energy, phrases, sound) and remembered, so re-imports are instant.")
                    HelpLine("Songs play straight from your USB. Crossfade **never writes to your USB**: it only reads it.")
                }

                HelpSection(icon: "list.bullet.rectangle", title: "2. Build a set") {
                    HelpLine("Double-click a track, press **Return**, or drag it into the set. **Delete** takes the selected track back out.")
                    HelpLine("**Good Openers** (shown while the set is empty) are full-length, calm tracks with long intros.")
                    HelpLine("**Suggested Next** ranks the library against your last track by key, tempo, sound and where your energy is heading. Use ↻ for other picks, and the ★ / Key / BPM chips to narrow them.")
                    HelpLine("**Auto-Sequence** reorders the whole set for the smoothest mixes. Pinned tracks stay where you put them.")
                }

                HelpSection(icon: "waveform.path", title: "3. Check the mixes") {
                    HelpLine("Each transition is rated **Smooth**, **OK** or **Rough**, with where to mix out and in on the phrase.")
                    HelpLine("**Hear Mix** plays the real overlap of two tracks, beat-matched. Space stops it.")
                    HelpLine("**Bridge** finds the tracks to get from one vibe or key to another in steps. Right-click any library track ▸ **Bridge to This Track…** to plan where you're heading.")
                }

                HelpSection(icon: "star", title: "4. Favorites & tags") {
                    HelpLine("Press **F** (or click ☆) to star a track. Starred tracks get a small boost in suggestions.")
                    HelpLine("Add tags like *warmup*, *peak* or *vocal* in the info panel (ⓘ) or from the right-click menu, then filter by them in the library.")
                }

                HelpSection(icon: "square.and.arrow.up", title: "5. Play it out") {
                    HelpLine("**Send to Rekordbox** saves the set as a playlist file and walks you through importing it into Rekordbox. Rekordbox then exports it to your USB the normal way.")
                }

                HelpSection(icon: "keyboard", title: "Keyboard shortcuts") {
                    ShortcutGrid(rows: [
                        ("Space", "Play / pause (stops Hear Mix)"),
                        ("↑ / ↓", "Previous / next track"),
                        ("Return", "Add selected track to the set"),
                        ("Delete", "Remove selected track from the set"),
                        ("F", "Favorite / unfavorite"),
                        ("⌘I", "Show track info & similar tracks"),
                        ("⇧⌘D", "Deck / compact player"),
                        ("⌥⌘S", "Auto-Sequence the set"),
                        ("⌘N / ⌘S", "New set / save set"),
                        ("⌘O", "Import a folder"),
                        ("⇧⌘O", "Import from Rekordbox"),
                        ("⇧⌘R", "Send set to Rekordbox"),
                    ])
                }
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(minWidth: 520, idealWidth: 640, minHeight: 480, idealHeight: 720)
        .preferredColorScheme(.dark)
    }
}

private struct HelpSection<Content: View>: View {
    let icon: String
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 6) { content }
                .padding(.leading, 26)
        }
    }
}

private struct HelpLine: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.primary.opacity(0.85))
    }
}

private struct ShortcutGrid: View {
    let rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(rows, id: \.0) { key, what in
                GridRow {
                    Text(key)
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.08)))
                    Text(what).foregroundStyle(.secondary)
                }
            }
        }
    }
}
