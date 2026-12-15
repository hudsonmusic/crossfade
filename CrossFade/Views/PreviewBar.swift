import SwiftUI

/// Persistent bottom player bar: shows whatever track is currently
/// selected (single-click in the Library or Setlist), with waveform,
/// play/pause, live visualizer, and a scrubber. Nothing plays until a
/// track is selected - the bar is simply absent until then.
struct PreviewBar: View {
    @EnvironmentObject var previewStore: PreviewStore
    @EnvironmentObject var library: LibraryStore
    @StateObject private var player = AudioPlayerService()
    @State private var peaks: [Float] = []
    @State private var isLoadingWaveform = false
    @State private var waveformCache: [String: [Float]] = [:]
    @AppStorage(Prefs.autoPlay) private var autoPlay = false
    @AppStorage(Prefs.keepPlayingOnArrow) private var keepPlaying = true
    @AppStorage(Prefs.previewStart) private var previewStart: PreviewStart = .beginning

    var body: some View {
        if let track = previewStore.selectedTrack {
            let latest = library.latest(track)
            HStack(spacing: 14) {
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Theme.accent))
                        .shadow(color: Theme.accent.opacity(player.isPlaying ? 0.5 : 0), radius: 8)
                }
                .buttonStyle(.plain)
                .disabled(player.loadError != nil)
                .help("Play / pause")

                TrackArt(track: latest, size: 44, glow: player.isPlaying, embedded: true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(track.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        KeyBadge(key: latest.key)
                        BPMLabel(bpm: latest.bpm).frame(width: nil)
                        Text("BPM").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 190, alignment: .leading)

                VStack(spacing: 4) {
                    Group {
                        if isLoadingWaveform {
                            ProgressView().controlSize(.small)
                        } else if let error = player.loadError {
                            Label("Can't play: \(error)", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.ok)
                        } else {
                            WaveformView(
                                peaks: peaks,
                                progress: player.duration > 0 ? player.currentTime / player.duration : 0,
                                onSeek: { fraction in player.seek(to: fraction * player.duration) }
                            )
                        }
                    }
                    .frame(height: 34)
                    // Same timeline as the waveform, so phrases line up with it.
                    if let phrases = latest.phrases, !phrases.isEmpty, player.loadError == nil {
                        PhraseStripView(phrases: phrases, duration: player.duration)
                            .frame(height: 5)
                    }
                    HStack {
                        Text(timeString(player.currentTime))
                        Spacer()
                        Text("-" + timeString(max(0, player.duration - player.currentTime)))
                    }
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)

                VisualizerView(levels: player.levels, isActive: player.isPlaying)
                    .frame(width: 80, height: 30)

                Button {
                    player.stop()
                    previewStore.selectedTrack = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Theme.panelStrong))
                }
                .buttonStyle(.plain)
                .help("Close the player")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            .task(id: track.id) {
                // Read before load() stops the previous track.
                let wasPlaying = player.isPlaying
                await loadTrack(library.latest(track), resume: autoPlay || (keepPlaying && wasPlaying))
            }
            .onChange(of: previewStore.playPauseRequests) { _, _ in
                player.togglePlayPause()
            }
            .onChange(of: player.isPlaying) { _, playing in
                previewStore.isPlaying = playing
            }
        }
    }

    /// Audio starts straight away; the waveform draws when ready (from
    /// the disk cache when the song was opened before) - playback never
    /// waits for it. Audio is streamed from where the file lives (e.g.
    /// the USB), never copied.
    private func loadTrack(_ track: Track, resume: Bool) async {
        guard !track.filePath.isEmpty else {
            player.stop()
            player.loadError = "No local file for this track"
            return
        }
        let url = URL(fileURLWithPath: track.filePath)
        player.load(url: url)
        guard player.loadError == nil else { return }
        let start = previewStart.startTime(for: track)
        if start > 0 { player.seek(to: start) }
        if resume { player.togglePlayPause() }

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
