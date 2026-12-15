import SwiftUI

/// Crossfade ▸ Settings… (⌘,)
struct SettingsView: View {
    var body: some View {
        TabView {
            PlaybackSettings()
                .tabItem { Label("Playback", systemImage: "play.circle") }
            LibrarySettings()
                .tabItem { Label("Library", systemImage: "square.stack.3d.down.right") }
            AnalysisSettings()
                .tabItem { Label("Analysis", systemImage: "waveform.badge.magnifyingglass") }
            MixingSettings()
                .tabItem { Label("Mixing", systemImage: "arrow.triangle.merge") }
            AppearanceSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 520)
        .preferredColorScheme(.dark)
    }
}

private struct PlaybackSettings: View {
    @AppStorage(Prefs.autoPlay) private var autoPlay = false
    @AppStorage(Prefs.keepPlayingOnArrow) private var keepPlaying = true
    @AppStorage(Prefs.previewStart) private var previewStart: PreviewStart = .beginning
    @AppStorage(Prefs.playerStyle) private var playerStyle: PlayerStyle = .compact

    var body: some View {
        Form {
            Section {
                Picker("Player", selection: $playerStyle) {
                    ForEach(PlayerStyle.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Deck shows a whole-track overview plus a zoomed, scrolling 3-band waveform (lows blue, mids orange, highs white) with bar lines, phrase markers and a bar counter. Drag it to scrub.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Play as soon as a track is selected", isOn: $autoPlay)
                Toggle("Keep playing when moving to another track with ↑ / ↓", isOn: $keepPlaying)
                    .disabled(autoPlay)
            }
            Section {
                Picker("Start previews at", selection: $previewStart) {
                    ForEach(PreviewStart.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Drop and intro positions come from Rekordbox phrase analysis; tracks without phrases start at the beginning.")
                    .foregroundStyle(.secondary)
            }
            Section("Keyboard") {
                LabeledContent("Play / pause", value: "Space")
                LabeledContent("Previous / next track", value: "↑ / ↓")
            }
        }
        .formStyle(.grouped)
    }
}

private struct LibrarySettings: View {
    @AppStorage(Prefs.keyNotation) private var notation: KeyNotation = .camelot
    @AppStorage(Prefs.mixableBpmRange) private var bpmRange = 6.0
    @AppStorage(Prefs.showGenre) private var showGenre = true
    @AppStorage(Prefs.compactRows) private var compactRows = false
    @AppStorage(Prefs.cleanNames) private var cleanNames = true
    @AppStorage(Prefs.showArtwork) private var showArtwork = true

    var body: some View {
        Form {
            Section {
                Picker("Key notation", selection: $notation) {
                    ForEach(KeyNotation.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Show genre under the artist", isOn: $showGenre)
                Toggle("Compact rows", isOn: $compactRows)
                Toggle("Show album covers", isOn: $showArtwork)
            }
            Section {
                Toggle("Tidy up track names on import", isOn: $cleanNames)
            } footer: {
                Text("Turns filename-style names like \u{201C}8A - Artist - Title (Extended Mix)\u{201D} into a proper artist and title, using the song's own tags when it has them. Takes effect on the next import; the original name stays visible in the track details.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Mixable BPM range") {
                    HStack {
                        Slider(value: $bpmRange, in: 1...16, step: 1).frame(width: 180)
                        Text("±\(Int(bpmRange)) BPM").monospacedDigit().frame(width: 70, alignment: .trailing)
                    }
                }
            } footer: {
                Text("The Mixable filter shows tracks whose key works with the last track in your set and whose tempo is within this range.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AnalysisSettings: View {
    @EnvironmentObject var library: LibraryStore
    @AppStorage(Prefs.autoAnalyze) private var autoAnalyze = true
    @AppStorage(Prefs.buildSoundProfiles) private var soundProfiles = true
    @AppStorage(Prefs.analysisCPU) private var cpu: AnalysisCPU = .balanced
    @AppStorage(Prefs.autoMusicBrainz) private var autoMusicBrainz = false
    @State private var storage: Int64 = 0
    @State private var confirmingClear = false

    var body: some View {
        Form {
            Section {
                Toggle("Analyze new tracks automatically after import", isOn: $autoAnalyze)
                Toggle("Build sound profiles for Sounds Like", isOn: $soundProfiles)
                Picker("CPU use", selection: $cpu) {
                    ForEach(AnalysisCPU.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Each song is analyzed once. Results are remembered by the audio file itself, so re-imports, other USBs and Clear Library never re-analyze. Audio is never copied - it streams from the USB.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Saved analysis", value: ByteCountFormatter.string(fromByteCount: storage, countStyle: .file))
                Button("Clear Saved Analysis…", role: .destructive) { confirmingClear = true }
            } footer: {
                Text("Vibe, sound profiles and waveforms for every song you've analyzed. Clearing it means songs are analyzed again next time.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Look up release info on MusicBrainz after import", isOn: $autoMusicBrainz)
            } footer: {
                Text("Adds label, release and year. Sends only artist and title, about one track per second.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { storage = AnalysisStorage.size() }
        .confirmationDialog("Clear all saved analysis?", isPresented: $confirmingClear) {
            Button("Clear Saved Analysis", role: .destructive) {
                library.clearSavedAnalysis()
                storage = AnalysisStorage.size()
            }
        } message: {
            Text("Your library, setlists and audio files aren't touched. Tracks keep the vibe they already show, but sound profiles and waveforms will be rebuilt as needed.")
        }
    }
}

private struct MixingSettings: View {
    @AppStorage(Prefs.minBlendBars) private var minBlendBars = 4
    @AppStorage(Prefs.showMixPlans) private var showMixPlans = true

    var body: some View {
        Form {
            Section {
                Toggle("Show phrase-aligned mix points in the setlist", isOn: $showMixPlans)
                Picker("Minimum blend length", selection: $minBlendBars) {
                    ForEach([4, 8, 16, 32], id: \.self) { Text("\($0) bars").tag($0) }
                }
                .disabled(!showMixPlans)
            } footer: {
                Text("Mix points line up the incoming track's intro to end exactly as the outgoing track ends. The blend is at least this long, even when the intro is shorter.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @AppStorage(Prefs.accent) private var accent: AccentChoice = .violet
    @AppStorage(Prefs.autoUpdate) private var autoUpdate = true

    var body: some View {
        Form {
            Section {
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                    .onChange(of: autoUpdate) { _, on in if on { Updater.shared.startAutomaticChecks() } }
                LabeledContent("Version", value: Updater.currentVersion)
                Button("Check Now") { Task { await Updater.shared.check(userInitiated: true) } }
            } header: {
                Text("Updates")
            } footer: {
                Text("New versions come from Crossfade's GitHub Releases. Updates are only installed if they're signed by the same developer as this copy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Accent color") {
                HStack(spacing: 14) {
                    ForEach(AccentChoice.allCases) { choice in
                        Button {
                            accent = choice
                        } label: {
                            VStack(spacing: 5) {
                                Circle()
                                    .fill(choice.color.gradient)
                                    .frame(width: 30, height: 30)
                                    .overlay(Circle().strokeBorder(.white.opacity(accent == choice ? 0.9 : 0), lineWidth: 2))
                                    .shadow(color: choice.color.opacity(accent == choice ? 0.6 : 0), radius: 6)
                                Text(choice.label).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}

/// Disk used by saved analysis (index, sound profiles, waveforms).
enum AnalysisStorage {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Crossfade", isDirectory: true)
    }

    static let files = ["analysis_index.json", "sound_profiles.npy", "sound_profile_keys.json", "track_cache.json"]

    static func size() -> Int64 {
        let sizes = files.map { name -> Int64 in
            let attrs = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return sizes.reduce(0, +) + WaveformDiskCache.size()
    }

    static func clear() {
        for name in files {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        WaveformDiskCache.clear()
    }
}
