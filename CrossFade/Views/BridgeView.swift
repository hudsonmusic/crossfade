import SwiftUI

/// The bridge finder sheet: from one track to another through the
/// smoothest few tracks in your library. Pick a route, and it goes into
/// the set (before the target if it's in the set, otherwise at the end
/// with the target after it).
struct BridgeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var setlist: SetlistStore
    @EnvironmentObject var previewStore: PreviewStore
    @EnvironmentObject var tagStore: TagStore

    let from: Track
    let to: Track
    let onUse: (BridgeFinder.Route) -> Void

    /// 0 = auto (fewest tracks that stay smooth).
    @State private var steps = 0
    @State private var autoSteps: Int?
    @AppStorage("pref.bridgeFavorites") private var favoritesOnly = false
    @State private var tag: String?
    @State private var routes: [BridgeFinder.Route] = []
    @State private var searching = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            controls
            Divider().opacity(0.4)
            if searching {
                HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                    .frame(height: 120)
            } else if routes.isEmpty {
                Text(favoritesOnly || tag != nil
                     ? "No route with these filters - try turning one off."
                     : "Not enough analyzed tracks to bridge these two.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                            routeCard(route, best: index == 0)
                        }
                    }
                }
                .frame(maxHeight: 440)
            }
            HStack {
                Text("Bridges step BPM, key, energy and vibe a little at a time, with every mix scored like the set's own transitions.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 620)
        .task(id: "\(steps)|\(favoritesOnly)|\(tag ?? "")") { await search() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.55)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bridge Finder").font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    endpoint(from)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                    endpoint(to)
                }
            }
        }
    }

    private func endpoint(_ track: Track) -> some View {
        HStack(spacing: 4) {
            Text(track.title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 170, alignment: .leading)
            BPMLabel(bpm: track.bpm)
            KeyBadge(key: track.key)
        }
        .font(.caption)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Tracks between", selection: $steps) {
                Text(autoSteps.map { "Auto (\($0))" } ?? "Auto").tag(0)
                ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
            Spacer()
            FilterChip(title: "★ Favorites", isOn: $favoritesOnly)
                .help("Only bridge through your favorites")
            if !tagStore.allTags.isEmpty {
                Menu {
                    Button("Any Tag") { tag = nil }
                    Divider()
                    ForEach(tagStore.allTags, id: \.self) { name in
                        Button(name) { tag = name }
                    }
                } label: {
                    Label(tag ?? "Any Tag", systemImage: tag == nil ? "tag" : "tag.fill")
                        .font(.caption)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Only bridge through tracks with this tag")
            }
        }
        .font(.caption)
    }

    private func routeCard(_ route: BridgeFinder.Route, best: Bool) -> some View {
        let chain = [from] + route.tracks + [to]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(best ? "SMOOTHEST" : "ALTERNATIVE")
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.6)
                    .foregroundStyle(best ? Theme.accent : .secondary)
                Text("\(route.tracks.count) track\(route.tracks.count == 1 ? "" : "s") · \(quality(route.roughest) == "Smooth" ? "all mixes smooth" : quality(route.roughest) == "OK" ? "all mixes OK or better" : "has a rough mix")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    onUse(route)
                    dismiss()
                } label: {
                    Label("Use This Route", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.small)
            }
            ForEach(Array(chain.enumerated()), id: \.offset) { i, track in
                if i > 0 {
                    hop(route.hops[safe: i - 1] ?? 0, from: chain[i - 1], to: track)
                }
                stepRow(track, isEndpoint: i == 0 || i == chain.count - 1, list: route.tracks)
            }
        }
        .panel(padding: 10)
    }

    private func stepRow(_ track: Track, isEndpoint: Bool, list: [Track]) -> some View {
        HStack(spacing: 8) {
            TrackArt(track: track, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.caption.weight(isEndpoint ? .regular : .semibold)).lineLimit(1)
                Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if tagStore.isFavorite(track.id) {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(Theme.ok)
            }
            EnergyMeter(energy: track.vibe?.energy, segments: 4)
            BPMLabel(bpm: track.bpm)
            KeyBadge(key: track.key)
        }
        .opacity(isEndpoint ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { previewStore.select(track, in: [from] + list + [to]) }
        .help("Click to load it in the player")
    }

    private func hop(_ cost: Double, from a: Track, to b: Track) -> some View {
        let label = quality(cost)
        return HStack(spacing: 6) {
            Rectangle().fill(Theme.qualityColor(label).opacity(0.7)).frame(width: 2, height: 12)
                .padding(.leading, 10)
            Text(label.uppercased())
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(Theme.qualityColor(label))
            if let ab = a.bpm, let bb = b.bpm {
                Text(abs(bb - ab) < 0.5 ? "same BPM" : String(format: "%+.0f BPM", bb - ab))
            }
        }
        .font(.system(size: 9.5).monospacedDigit())
        .foregroundStyle(.tertiary)
    }

    private func quality(_ cost: Double) -> String {
        // Same thresholds as TransitionScore.qualityLabel.
        cost < 1.0 ? "Smooth" : cost < 2.0 ? "OK" : "Rough"
    }

    private func search() async {
        searching = true
        await Task.yield()
        let inSet = Set(setlist.entries.map(\.track.id))
        let pool = library.tracks.filter { track in
            guard !inSet.contains(track.id) else { return false }
            if favoritesOnly, !tagStore.isFavorite(track.id) { return false }
            if let tag, !tagStore.has(tag, track.id) { return false }
            return true
        }
        let a = library.latest(from), b = library.latest(to)
        let setIds = setlist.entries.map(\.track.id)
        // The engine's bridge uses the sound fingerprints and the full
        // suggestion scoring; the in-app search is the fallback.
        if let result = await library.bridge(from: a, to: b, steps: steps, candidates: pool.map(\.id), setIds: setIds) {
            let byId = Dictionary(library.tracks.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
            if steps == 0 { autoSteps = result.steps }
            routes = result.routes.map { ids in
                let tracks = ids.compactMap { byId[$0] }
                // Hop labels on the same scale as the set's own transitions.
                let chain = [a] + tracks + [b]
                let hops = zip(chain, chain.dropFirst()).map { BridgeFinder.cost($0, $1) }
                return BridgeFinder.Route(tracks: tracks, hops: hops, total: hops.reduce(0, +))
            }
        } else {
            let auto = BridgeFinder.autoSteps(from: a, to: b, pool: pool)
            autoSteps = auto
            await Task.yield()
            routes = BridgeFinder.routes(from: a, to: b, steps: steps == 0 ? auto : steps, pool: pool)
        }
        searching = false
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
