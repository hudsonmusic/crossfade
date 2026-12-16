import AppKit
import SwiftUI

/// Shown after "Send to Rekordbox": what was saved, then a walkthrough of
/// getting it into Rekordbox and onto a USB. Crossfade itself never
/// touches the USB - Rekordbox does that last step.
struct RekordboxGuideView: View {
    let result: RekordboxExportResult
    @Environment(\.dismiss) private var dismiss

    private var fileURL: URL { URL(fileURLWithPath: result.outputPath) }
    private var fileName: String { fileURL.lastPathComponent }
    private var playlistName: String { fileURL.deletingPathExtension().lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.6)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "square.and.arrow.up.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready for Rekordbox").font(.title3.weight(.semibold))
                    Text("“\(playlistName)” · \(result.trackCount) track\(result.trackCount == 1 ? "" : "s")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if !result.missingTitles.isEmpty {
                Label {
                    Text("\(result.missingTitles.count) left out, no file found (is the USB plugged in?): "
                         + result.missingTitles.prefix(3).joined(separator: ", ")
                         + (result.missingTitles.count > 3 ? "…" : ""))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.ok)
                }
                .font(.caption)
            }

            VStack(alignment: .leading, spacing: 12) {
                GuideStep(number: 1, title: "Open Rekordbox",
                          detail: "The button below opens it and shows “\(fileName)” in Finder.")
                GuideStep(number: 2, title: "Drag the file onto Playlists",
                          detail: "Drop “\(fileName)” on Playlists in Rekordbox's sidebar. Or use File → Import → Import Playlist and pick it from Music → Crossfade → Sets.")
                GuideStep(number: 3, title: "Drag the playlist onto your USB",
                          detail: "Drag the new “\(playlistName)” playlist onto your USB under Devices. Rekordbox copies it over.")
            }
            .panel(padding: 14)

            Label("Crossfade never writes to your USB. Rekordbox handles that last step itself.",
                  systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Show File") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    RekordboxExporter.openRekordbox()
                } label: {
                    Label("Open Rekordbox", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

private struct GuideStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The toolbar's Send to Rekordbox control: an accent capsule, so the
/// "I'm done, get it to my USB" action stands out.
struct SendToRekordboxButton: View {
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .bold))
                Text("Rekordbox")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(disabled ? 0.45 : 1))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(
                    LinearGradient(colors: [Theme.accent.opacity(disabled ? 0.25 : (hovering ? 1 : 0.85)),
                                            Theme.accent.opacity(disabled ? 0.15 : (hovering ? 0.8 : 0.6))],
                                   startPoint: .top, endPoint: .bottom)
                )
            )
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: Theme.accent.opacity(disabled ? 0 : 0.35), radius: hovering ? 6 : 3)
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .accessibilityLabel("Send to Rekordbox")
    }
}
