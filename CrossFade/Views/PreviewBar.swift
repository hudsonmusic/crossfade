import SwiftUI
import AppKit
import QuartzCore
import Combine

/// Persistent bottom player: shows whatever track is selected (Library,
/// Setlist, suggestions...). Two layouts (Preferences > Playback, or the
/// toggle button in the bar):
/// - Compact: one row, overview waveform + phrase strip.
/// - Deck: Rekordbox-style - whole-track 3-band overview on top, a
///   zoomed scrolling 3-band waveform with beat grid, phrase markers and
///   bar counter below.
/// Audio streams from where the file lives (e.g. the USB), never copied.
struct PreviewBar: View {
    @EnvironmentObject var previewStore: PreviewStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @StateObject private var player = AudioPlayerService()
    @State private var peaks: [Float] = []
    @State private var bands: BandWaveform?
    @State private var bandsTrackID: String?
    @State private var peaksTrackID: String?
    @State private var isLoadingWaveform = false
    /// 0 = compact, 1 = deck. Tweened by hand, frame by frame, rather than
    /// with a SwiftUI animation: the split view above is AppKit-backed and
    /// only follows real layout passes, so with a SwiftUI animation it
    /// jumped to its final size while the player was still moving.
    @StateObject private var deck = DeckProgress(PlayerStyle.current == .deck ? 1 : 0)
    @State private var tween = FrameTween()
    @AppStorage(Prefs.autoPlay) private var autoPlay = false
    @AppStorage(Prefs.keepPlayingOnArrow) private var keepPlaying = true
    @AppStorage(Prefs.previewStart) private var previewStart: PreviewStart = .beginning
    @AppStorage(Prefs.playerStyle) private var style: PlayerStyle = .compact
    @AppStorage(Prefs.deckZoomBars) private var zoomBars = 16
    @AppStorage(Prefs.minBlendBars) private var minBlendBars = 4

    var body: some View {
        Group {
            if let track = previewStore.selectedTrack {
                let latest = library.latest(track)
                playerLayout(latest)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
                .task(id: track.id) {
                    // Read before load() stops the previous track.
                    let wasPlaying = player.isPlaying
                    loadAudio(library.latest(track), resume: autoPlay || (keepPlaying && wasPlaying) || previewStore.takePlayOnLoad(track.id))
                }
                .task(id: "\(track.id)|\(style.rawValue)") {
                    await loadWaveform(library.latest(track))
                }
                .onChange(of: previewStore.playPauseRequests) { _, _ in
                    player.togglePlayPause()
                }
                .onChange(of: player.isPlaying) { _, playing in
                    previewStore.isPlaying = playing
                    // Only one thing plays at a time.
                    if playing { TransitionPlayer.shared.stop() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .transitionPreviewStarted)) { _ in
                    if player.isPlaying { player.togglePlayPause() }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: previewStore.selectedTrack == nil)
        .onChange(of: style) { _, newStyle in animateDeck(to: newStyle == .deck ? 1 : 0) }
    }

    // MARK: - Layout

    /// One layout for both styles: the header row stays put and the deck
    /// section below grows / shrinks (clipped, faded) when you switch -
    /// so minimizing and expanding animate smoothly instead of swapping
    /// one view for another.
    private func playerLayout(_ track: Track) -> some View {
        let isDeck = style == .deck
        let grid = BeatGrid(phrases: track.phrases, bpm: track.bpm)
        let mix = mixPins(for: track)
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                playButton
                TrackArt(track: track, size: 44, glow: player.isPlaying, embedded: true)
                titleBlock(track).frame(width: 200, alignment: .leading)
                ZStack {
                    DeckFade(progress: deck, showsWhenOpen: false) {
                        compactWaveform(track, mix: mix)
                    }
                    .allowsHitTesting(!isDeck)
                    DeckFade(progress: deck, showsWhenOpen: true) {
                    HStack {
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(timeString(player.currentTime))
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            Text("-" + timeString(max(0, player.duration - player.currentTime)))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                            mixCountdown(mix)
                        }
                    }
                    }
                }
                .frame(maxWidth: .infinity)
                Isolated {
                    VisualizerView(meter: player.meter, isActive: player.isPlaying,
                                   timeNow: { player.timeNow() }, barCount: 28)
                }
                    .frame(width: 140, height: 40)
                styleToggle
                closeButton
            }
            DeckReveal(progress: deck, height: Self.deckHeight + 10) {
                deckSection(track, grid: grid, mix: mix, visible: isDeck)
                    .frame(height: Self.deckHeight)
                    .padding(.top, 10)
            }
            .allowsHitTesting(isDeck)
        }
    }

    private static let deckHeight: CGFloat = 163

    /// Ease the deck open/closed over ~0.42 s, one real layout per display
    /// frame, so everything above (setlist, Suggested Next) moves with it.
    private func animateDeck(to target: CGFloat) {
        let start = deck.amount
        let deck = deck
        guard start != target else { tween.stop(); return }
        tween.run(duration: 0.36) { t in
            // ease-in-out (smootherstep): no jolt at either end
            let e = t * t * t * (t * (t * 6 - 15) + 10)
            var tx = Transaction(); tx.disablesAnimations = true
            withTransaction(tx) { deck.amount = start + (target - start) * CGFloat(e) }
        }
    }

    private func compactWaveform(_ track: Track, mix: MixPins?) -> some View {
        VStack(spacing: 4) {
            Group {
                if let error = player.loadError {
                    errorLabel(error)
                } else if isLoadingWaveform && peaks.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    PlayheadTimeline(player: player, active: style == .compact) { t in
                        WaveformView(
                            peaks: peaks,
                            progress: player.duration > 0 ? t / player.duration : 0,
                            onSeek: { fraction in player.seek(to: fraction * player.duration) }
                        )
                    }
                    .overlay { MixPinsOverlay(pins: mix, duration: player.duration) }
                    .transition(.opacity)
                }
            }
            .frame(height: 34)
            .animation(.easeOut(duration: 0.25), value: peaks.isEmpty)
            if let phrases = track.phrases, !phrases.isEmpty, player.loadError == nil {
                PhraseStripView(phrases: phrases, duration: player.duration).frame(height: 5)
            }
            timeRow(mix)
        }
    }

    private func deckSection(_ track: Track, grid: BeatGrid?, mix: MixPins?, visible: Bool) -> some View {
        let windowSeconds = Double(zoomBars * 4) * (grid?.secondsPerBeat ?? 0.48)
        return VStack(spacing: 8) {
            if let error = player.loadError {
                errorLabel(error).frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 3) {
                    PlayheadTimeline(player: player, active: visible) { t in
                        BandOverviewView(
                            trackID: track.id,
                            bands: bands,
                            duration: player.duration,
                            progress: player.duration > 0 ? t / player.duration : 0,
                            windowSeconds: windowSeconds,
                            onSeek: { player.seek(to: $0) }
                        )
                    }
                    .overlay { MixPinsOverlay(pins: mix, duration: player.duration) }
                    .frame(height: 30)
                    if let phrases = track.phrases, !phrases.isEmpty {
                        PhraseStripView(phrases: phrases, duration: player.duration).frame(height: 4)
                    }
                }
                Isolated {
                    ScrollingWaveformView(
                        bands: bands,
                        grid: grid,
                        phrases: track.phrases ?? [],
                        mix: mix,
                        duration: player.duration,
                        // Hidden (minimized): stop redrawing every frame.
                        isPlaying: player.isPlaying && visible,
                        currentTime: player.currentTime,
                        timeNow: { player.timeNow() },
                        zoomBars: $zoomBars,
                        onSeek: { player.seek(to: $0) }
                    )
                }
                .frame(maxHeight: .infinity)
                .overlay {
                    if bands == nil && isLoadingWaveform {
                        ProgressView().controlSize(.small)
                    }
                }
                .animation(.easeOut(duration: 0.3), value: bands == nil)
            }
        }
    }

    // MARK: - Pieces

    private var playButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.black)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Theme.accent))
                .shadow(color: Theme.accent.opacity(player.isPlaying ? 0.55 : 0), radius: 9)
                .animation(.easeInOut(duration: 0.5), value: player.isPlaying)
        }
        .buttonStyle(.plain)
        .disabled(player.loadError != nil)
        .help("Play / pause (Space)")
    }

    private func titleBlock(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(track.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                KeyBadge(key: track.key)
                BPMLabel(bpm: track.bpm).frame(width: nil)
                Text("BPM").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
            }
        }
        .id(track.id)
        .transition(.opacity)
    }

    private func timeRow(_ mix: MixPins?) -> some View {
        HStack {
            Text(timeString(player.currentTime))
            Spacer()
            mixCountdown(mix)
            Spacer()
            Text("-" + timeString(max(0, player.duration - player.currentTime)))
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func errorLabel(_ error: String) -> some View {
        Label("Can't play: \(error)", systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(Theme.ok)
    }

    private var styleToggle: some View {
        Button {
            style = style == .deck ? .compact : .deck
        } label: {
            Image(systemName: style == .deck ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.panelStrong))
        }
        .buttonStyle(.plain)
        .help(style == .deck ? "Compact player" : "Deck player (Rekordbox-style)")
    }

    private var closeButton: some View {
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

    // MARK: - Set context

    /// Mix points for the playing track when it's in the open set: where
    /// the next track comes in, and how long the previous one is still
    /// playing over the start of this one.
    private func mixPins(for track: Track) -> MixPins? {
        let entries = setlist.entries
        guard let i = entries.firstIndex(where: { $0.track.id == track.id }) else { return nil }
        var pins = MixPins()
        if i + 1 < entries.count {
            let next = library.latest(entries[i + 1].track)
            let point = SetTimeline.mixPoint(from: track, to: next, minBlendBars: minBlendBars)
            pins.mixOut = point.time
            pins.estimated = point.estimated
            pins.nextTitle = next.title
        }
        if i > 0 {
            let previous = library.latest(entries[i - 1].track)
            let point = SetTimeline.mixPoint(from: previous, to: track, minBlendBars: minBlendBars)
            pins.overlapEnd = SetTimeline.overlapEnd(from: previous, mixOut: point.time, into: track)
        }
        return pins.mixOut == nil && pins.overlapEnd == nil ? nil : pins
    }

    /// "Next in 1:23", counting down to the mix point.
    @ViewBuilder
    private func mixCountdown(_ mix: MixPins?) -> some View {
        if let out = mix?.mixOut, player.loadError == nil {
            let left = out - player.currentTime
            Group {
                if left > 0 {
                    Text("Next in \(timeString(left))")
                } else if player.currentTime < player.duration {
                    Text("Mix now")
                }
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.accent)
            .help("\(mix?.estimated == true ? "About when" : "When") to bring in \(mix?.nextTitle ?? "the next track"): \(timeString(out)) into this track")
        }
    }

    // MARK: - Loading

    /// Audio starts straight away; waveforms draw when ready (from the
    /// disk cache when the song was opened before) - playback never waits.
    private func loadAudio(_ track: Track, resume: Bool) {
        guard !track.filePath.isEmpty else {
            player.stop()
            player.loadError = "No local file for this track"
            return
        }
        player.load(url: URL(fileURLWithPath: track.filePath))
        guard player.loadError == nil else { return }
        let start = previewStart.startTime(for: track)
        if start > 0 { player.seek(to: start) }
        if resume { player.togglePlayPause() }
    }

    private func loadWaveform(_ track: Track) async {
        guard !track.filePath.isEmpty else { peaks = []; bands = nil; return }
        let url = URL(fileURLWithPath: track.filePath)
        isLoadingWaveform = true
        defer { isLoadingWaveform = false }
        // Each style's waveform is kept per track, so switching between
        // compact and deck for the same song is instant.
        if style == .deck {
            if bandsTrackID == track.id, bands != nil { return }
            bands = nil
            let loaded = try? await BandWaveform.load(url: url)
            guard !Task.isCancelled else { return }
            bandsTrackID = track.id
            withAnimation(.easeOut(duration: 0.3)) { bands = loaded }
        } else {
            if peaksTrackID == track.id, !peaks.isEmpty { return }
            peaks = []
            let loaded = (try? await WaveformExtractor.extractPeaks(url: url)) ?? []
            guard !Task.isCancelled else { return }
            peaksTrackID = track.id
            withAnimation(.easeOut(duration: 0.3)) { peaks = loaded }
        }
    }

    private func timeString(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let total = Int(time)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Redraws only its content at display rate while playing, so the player
/// itself doesn't rebuild every frame (the published clock only ticks once
/// a second). Hidden/paused: no redraws at all.
private struct PlayheadTimeline<Content: View>: View {
    @ObservedObject var player: AudioPlayerService
    var active: Bool
    @ViewBuilder var content: (TimeInterval) -> Content

    var body: some View {
        let playing = player.isPlaying && active
        Isolated {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { _ in
                content(player.isPlaying ? player.timeNow() : player.currentTime)
            }
        }
    }
}

/// Where the playing track meets its neighbours in the open set.
struct MixPins: Equatable {
    /// Seconds into this track where the next one comes in.
    var mixOut: Double?
    var estimated = false
    var nextTitle: String?
    /// Seconds into this track until the previous one has finished.
    var overlapEnd: Double?
}

/// Pins on a whole-track waveform: the blend from the previous track at
/// the start, and the mix-out point with the blend into the next track
/// shaded to the end.
struct MixPinsOverlay: View {
    let pins: MixPins?
    let duration: Double

    var body: some View {
        Canvas { context, size in
            guard let pins, duration > 0 else { return }
            func x(_ t: Double) -> CGFloat { CGFloat(min(1, max(0, t / duration))) * size.width }
            if let end = pins.overlapEnd, end > 0 {
                context.fill(Path(CGRect(x: 0, y: 0, width: x(end), height: size.height)),
                             with: .color(.white.opacity(0.07)))
                var line = Path()
                line.move(to: CGPoint(x: x(end), y: 0)); line.addLine(to: CGPoint(x: x(end), y: size.height))
                context.stroke(line, with: .color(.white.opacity(0.45)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
            if let out = pins.mixOut {
                let px = x(out)
                context.fill(Path(CGRect(x: px, y: 0, width: size.width - px, height: size.height)),
                             with: .color(Theme.accent.opacity(0.16)))
                var line = Path()
                line.move(to: CGPoint(x: px, y: 0)); line.addLine(to: CGPoint(x: px, y: size.height))
                context.stroke(line, with: .color(Theme.accent), lineWidth: 1.5)
                var flag = Path()
                flag.move(to: CGPoint(x: px, y: 0))
                flag.addLine(to: CGPoint(x: px + 6, y: 0))
                flag.addLine(to: CGPoint(x: px, y: 6))
                flag.closeSubpath()
                context.fill(flag, with: .color(Theme.accent))
            }
        }
        .allowsHitTesting(false)
    }
}


/// Runs a 0...1 progress callback once per screen refresh (display link),
/// so frame-by-frame layout animations stay in step with the display
/// instead of drifting like a sleep-based timer.
@MainActor
final class FrameTween: NSObject {
    private var link: CADisplayLink?
    private var began: CFTimeInterval = 0
    private var duration: Double = 0.3
    private var step: ((Double) -> Void)?

    func run(duration: Double, _ step: @escaping (Double) -> Void) {
        stop()
        self.duration = max(0.01, duration)
        self.step = step
        began = CACurrentMediaTime()
        let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main
        guard let link = screen?.displayLink(target: self, selector: #selector(tick(_:))) else {
            step(1)
            self.step = nil
            return
        }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = min(1, (CACurrentMediaTime() - began) / duration)
        step?(t)
        if t >= 1 { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = nil
    }
}


/// How far the deck is open (0...1). Kept out of PreviewBar's own state so
/// each animation frame only re-renders the small wrappers below - the
/// player, waveforms and visualizer are not rebuilt 60-120 times a second.
@MainActor
final class DeckProgress: ObservableObject {
    @Published var amount: CGFloat
    init(_ amount: CGFloat) { self.amount = amount }
}

/// Grows / shrinks to show the deck (clipped, fading in).
struct DeckReveal<Content: View>: View {
    @ObservedObject var progress: DeckProgress
    let height: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        let amount = progress.amount
        content
            .frame(height: height * amount, alignment: .top)
            .clipped()
            .opacity(Double(min(1, amount * 1.6)))
    }
}

/// Cross-fades header pieces between the compact and deck layouts.
struct DeckFade<Content: View>: View {
    @ObservedObject var progress: DeckProgress
    let showsWhenOpen: Bool
    @ViewBuilder var content: Content

    var body: some View {
        let a = Double(progress.amount)
        content.opacity(showsWhenOpen ? max(0, a * 2 - 1) : max(0, 1 - a * 2))
    }
}
