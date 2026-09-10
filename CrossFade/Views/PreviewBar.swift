import SwiftUI

/// Persistent bottom player bar: shows whatever track is currently
/// selected (single-click in the Library or Setlist), with waveform,
/// play/pause, live visualizer, and a scrubber. Nothing plays until a
/// track is selected - the bar is simply absent until then.
struct PreviewBar: View {
    @EnvironmentObject var previewStore: PreviewStore
    @StateObject private var player = AudioPlayerService()
    @State private var peaks: [Float] = []
    @State private var isLoadingWaveform = false
    @State private var waveformCache: [String: [Float]] = [:]

    var body: some View {
        if let track = previewStore.selectedTrack {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.subheadline.bold()).lineLimit(1)
                        Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(width: 200, alignment: .leading)

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 30))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.loadError != nil)

                    Text(timeString(player.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)

                    Group {
                        if isLoadingWaveform {
                            ProgressView()
                        } else if let error = player.loadError {
                            Text("Can't play: \(error)")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            WaveformView(
                                peaks: peaks,
                                progress: player.duration > 0 ? player.currentTime / player.duration : 0,
                                onSeek: { fraction in player.seek(to: fraction * player.duration) }
                            )
                        }
                    }
                    .frame(height: 40)

                    VisualizerView(levels: player.levels, isActive: player.isPlaying)
                        .frame(width: 90, height: 32)

                    Text(timeString(player.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .leading)

                    Button {
                        player.stop()
                        previewStore.selectedTrack = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .top) {
                Divider()
            }
            .task(id: track.id) {
                await loadTrack(track)
            }
        }
    }

    private func loadTrack(_ track: Track) async {
        guard !track.filePath.isEmpty else {
            player.stop()
            player.loadError = "No local file for this track"
            return
        }
        let url = URL(fileURLWithPath: track.filePath)
        player.load(url: url)
        guard player.loadError == nil else { return }

        if let cached = waveformCache[track.id] {
            peaks = cached
            return
        }
        isLoadingWaveform = true
        defer { isLoadingWaveform = false }
        do {
            let extracted = try await WaveformExtractor.extractPeaks(url: url)
            peaks = extracted
            waveformCache[track.id] = extracted
        } catch {
            peaks = []
        }
    }

    private func timeString(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let total = Int(time)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
