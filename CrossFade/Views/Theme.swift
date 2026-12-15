import SwiftUI
import AppKit

/// Shared look: dark, dense, color carrying meaning (key, energy, phrase,
/// transition quality) the way DJ software does, so the eye finds what
/// matters for mixing without reading.
nonisolated enum Theme {
    /// User-chosen accent (Preferences → Appearance); violet by default.
    static var accent: Color { AccentChoice.current.color }

    /// Linear blend between two colors (t = 0...1).
    static func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .white
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .white
        let t = CGFloat(min(max(t, 0), 1))
        return Color(red: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
                     green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
                     blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t)
    }
    static let panel = Color.white.opacity(0.045)
    static let panelStrong = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.08)
    static let good = Color(red: 0.30, green: 0.85, blue: 0.50)
    static let ok = Color(red: 0.98, green: 0.78, blue: 0.25)
    static let bad = Color(red: 1.00, green: 0.38, blue: 0.36)

    /// Camelot wheel colors (the convention Mixed In Key / Rekordbox use):
    /// neighbors on the wheel get neighboring hues, so compatible keys
    /// literally look alike. 1 = teal-green ... wrapping round the hue circle.
    static func keyColor(_ key: CamelotKey) -> Color {
        let hue = (0.45 + Double(key.number - 1) / 12.0).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: key.isMajor ? 0.45 : 0.62, brightness: key.isMajor ? 0.98 : 0.9)
    }

    /// Low energy = cool blue (warm-up), high = hot orange-red (peak).
    static func energyColor(_ energy: Double) -> Color {
        Color(hue: max(0, 0.6 - energy * 0.6), saturation: 0.7, brightness: 0.92)
    }

    static func qualityColor(_ label: String) -> Color {
        switch label {
        case "Smooth": return good
        case "OK": return ok
        default: return bad
        }
    }
}

/// Camelot key as a colored pill.
struct KeyBadge: View {
    let key: CamelotKey?
    var large = false
    @AppStorage(Prefs.keyNotation) private var notation: KeyNotation = .camelot

    var body: some View {
        if let key {
            let color = Theme.keyColor(key)
            Text(notation.format(key))
                .font((large ? Font.callout : Font.caption).monospacedDigit().weight(.semibold))
                .foregroundStyle(color)
                .frame(minWidth: large ? 38 : 30)
                .padding(.vertical, large ? 3 : 1.5)
                .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(0.35), lineWidth: 0.5))
                .fixedSize()
        } else {
            Text("—")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(minWidth: large ? 38 : 30)
        }
    }
}

/// BPM, tabular digits, one decimal only when it matters.
struct BPMLabel: View {
    let bpm: Double?
    var large = false

    var body: some View {
        Group {
            if let bpm, bpm > 0 {
                Text(abs(bpm - bpm.rounded()) < 0.05 ? String(format: "%.0f", bpm) : String(format: "%.1f", bpm))
            } else {
                Text("—").foregroundStyle(.tertiary)
            }
        }
        .font((large ? Font.callout : Font.caption).monospacedDigit().weight(.medium))
        .frame(width: large ? 44 : 36, alignment: .trailing)
    }
}

/// Five-segment energy meter, colored by level.
struct EnergyMeter: View {
    let energy: Double?
    var segments = 5

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<segments, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(fill(i))
                    .frame(width: 3, height: 4 + CGFloat(i) * 2)
            }
        }
        .frame(height: 12, alignment: .bottom)
        .help(energy.map { "Energy \(Int(($0 * 100).rounded()))" } ?? "Not analyzed yet")
    }

    private func fill(_ i: Int) -> Color {
        guard let energy else { return Color.white.opacity(0.08) }
        let lit = Int((energy * Double(segments)).rounded(.up))
        return i < max(1, lit) ? Theme.energyColor(energy) : Color.white.opacity(0.1)
    }
}

/// Small caps section header used in panels.
struct SectionLabel: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 9, weight: .bold))
            }
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
        }
        .foregroundStyle(.secondary)
    }
}

extension View {
    /// Rounded translucent card.
    func panel(padding: CGFloat = 10, radius: CGFloat = 10) -> some View {
        self.padding(padding)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

/// Row background with hover + selection states.
struct RowBackground: ViewModifier {
    var selected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Theme.accent.opacity(0.14) : (hovering ? Theme.panelStrong : Theme.panel))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Theme.accent.opacity(0.55) : Color.clear, lineWidth: 1)
            )
            .animation(.easeOut(duration: 0.18), value: selected)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func rowBackground(selected: Bool) -> some View { modifier(RowBackground(selected: selected)) }
}

/// Generated cover art: every track gets a distinctive tile from its key
/// color (hue) and energy (warmth + intensity), so lists are scannable at
/// a glance even with no artwork in the files.
struct TrackArt: View {
    let track: Track
    var size: CGFloat = 30
    var glow = false
    /// Also look inside the audio file for a cover (slower - a file read
    /// per track), so only the player and inspector ask for it, never lists.
    var embedded = false
    @AppStorage(Prefs.showArtwork) private var showArtwork = true
    @State private var cover: NSImage?

    var body: some View {
        let base = track.key.map(Theme.keyColor) ?? Color(white: 0.45)
        ZStack {
            generated
            if let cover {
                Image(nsImage: cover)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: base.opacity(glow ? 0.55 : 0), radius: size * 0.3)
        .animation(.easeInOut(duration: 0.9), value: glow)
        .task(id: "\(track.id)|\(showArtwork)") { await loadCover() }
    }

    private var pixels: Int { Int(size * 2) }

    private func loadCover() async {
        guard showArtwork else { cover = nil; return }
        if let path = track.artworkPath, let hit = ArtworkLoader.cached(path, pixels: pixels) {
            cover = hit; return
        }
        cover = nil
        var image: NSImage?
        if let path = track.artworkPath {
            image = await ArtworkLoader.image(atPath: path, pixels: pixels)
        }
        if image == nil, embedded, !track.filePath.isEmpty {
            image = await ArtworkLoader.embedded(inAudioAt: track.filePath, pixels: pixels)
        }
        guard !Task.isCancelled, let image else { return }
        withAnimation(.easeOut(duration: 0.35)) { cover = image }
    }

    @ViewBuilder private var generated: some View {
        let base = track.key.map(Theme.keyColor) ?? Color(white: 0.45)
        let energy = track.vibe?.energy ?? 0.4
        let hot = Theme.energyColor(energy)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22)
                .fill(LinearGradient(colors: [base.opacity(0.95), hot.opacity(0.75)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            // Concentric "vinyl" rings, tighter for higher energy.
            ForEach(0..<3, id: \.self) { ring in
                Circle()
                    .strokeBorder(Color.white.opacity(0.18 - Double(ring) * 0.04), lineWidth: max(0.6, size * 0.025))
                    .padding(size * (0.14 + CGFloat(ring) * (0.11 - energy * 0.04)))
            }
            Circle()
                .fill(Color.black.opacity(0.35))
                .frame(width: size * 0.18, height: size * 0.18)
            Text(initials)
                .font(.system(size: size * 0.26, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.4), radius: 1, y: 0.5)
                .offset(x: size * 0.2, y: size * 0.24)
        }
    }

    private var initials: String {
        let words = track.title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// Little animated equalizer shown on the row that's playing. Core
/// Animation layers (not a SwiftUI timeline), so macOS animates them in the
/// render server: no per-frame work in the app, no relayout of the list.
struct NowPlayingBars: NSViewRepresentable {
    var color: Color = Theme.accent

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 11.5, height: 11))
        view.wantsLayer = true
        let durations: [CFTimeInterval] = [0.9, 0.7, 1.1]
        let shapes: [[CGFloat]] = [[0.45, 1.0, 0.3, 0.8, 0.55, 0.45],
                                   [0.9, 0.35, 0.7, 0.25, 1.0, 0.9],
                                   [0.3, 0.75, 1.0, 0.5, 0.65, 0.3]]
        for i in 0..<3 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0) // grow up from the bottom
            bar.frame = CGRect(x: CGFloat(i) * 4.5, y: 0, width: 2.5, height: 11)
            bar.cornerRadius = 1
            let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
            anim.values = shapes[i].map { 0.27 + 0.73 * $0 }
            anim.duration = durations[i]
            anim.repeatCount = .infinity
            anim.calculationMode = .cubic
            bar.add(anim, forKey: "eq")
            view.layer?.addSublayer(bar)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let cg = NSColor(color).cgColor
        view.layer?.sublayers?.forEach { $0.backgroundColor = cg }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: 11.5, height: 11)
    }
}

/// Runs its content in its own small SwiftUI host. Per-frame redraws
/// inside (visualizer, playheads) then only touch that piece, instead of
/// re-laying out the whole window on every frame.
struct Isolated<Content: View>: NSViewRepresentable {
    var content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: NSHostingView<Content>, context: Context) {
        host.rootView = content
    }
}

/// Slow "breathing" radial glow, animated by Core Animation in the render
/// server (a SwiftUI repeating animation recomputes the window every frame).
private struct BreathingGlow: NSViewRepresentable {
    var color: Color
    var breathing: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let glow = CAGradientLayer()
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.anchorPoint = CGPoint(x: 1, y: 0) // bottom-right corner (layer y is up)
        view.layer?.addSublayer(glow)
        context.coordinator.glow = glow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let glow = context.coordinator.glow else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Circle of radius 620pt centered on the bottom-right corner.
        let r: CGFloat = 620
        glow.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        glow.position = CGPoint(x: view.bounds.maxX + r, y: view.bounds.minY - r)
        glow.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        glow.colors = [NSColor(color).withAlphaComponent(0.16).cgColor, NSColor.clear.cgColor]
        CATransaction.commit()

        let running = glow.animation(forKey: "breathe") != nil
        if breathing, !running {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.84; scale.toValue = 1.0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.65; fade.toValue = 1.0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 2.5
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(group, forKey: "breathe")
        } else if !breathing, running {
            glow.removeAnimation(forKey: "breathe")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var glow: CAGradientLayer? }
}

/// Soft colored glow behind the main content: accent in one corner, the
/// selected track's key color in the other, breathing slowly while playing.
struct AmbientBackground: View {
    var trackColor: Color?
    var playing: Bool
    /// 0...1, eased toward 1 while playing and back to 0 when paused, so
    /// the glow fades in and out instead of snapping.
    @State private var glow: Double = 0
    @State private var breathe = false

    var body: some View {
        ZStack {
            Color(red: 0.075, green: 0.078, blue: 0.09)
            RadialGradient(colors: [Theme.accent.opacity(0.14), .clear],
                           center: .topLeading, startRadius: 10, endRadius: 520)
            // Resting glow (always there, follows the selected track's key).
            RadialGradient(colors: [(trackColor ?? Theme.accent).opacity(0.09), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 620)
            // Playing glow: fades in, breathes slowly, fades out.
            // Playing glow: fades in (SwiftUI, once), breathes (Core
            // Animation, off the main thread), fades out.
            BreathingGlow(color: trackColor ?? Theme.accent, breathing: breathe)
            .opacity(glow)
        }
        .animation(.easeInOut(duration: 1.0), value: trackColor)
        .ignoresSafeArea()
        .onAppear { glow = playing ? 1 : 0; breathe = playing }
        .onChange(of: playing) { _, now in
            withAnimation(.easeInOut(duration: now ? 1.4 : 1.8)) { glow = now ? 1 : 0 }
            breathe = now
        }
    }
}
