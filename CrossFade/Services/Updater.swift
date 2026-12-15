import AppKit
import Combine
import Security

/// Self-updater that pulls from the GitHub Releases of hudsonmusic/crossfade.
///
/// 1. Asks the GitHub API for the latest release (no account, no personal
///    data: just the request) and compares its tag with this app's version.
/// 2. Downloads the release's `*-macOS.zip`, unpacks it with ditto.
/// 3. Checks the new app is really Crossfade: same bundle id, a valid code
///    signature, and signed by the *same developer team* as the running app.
///    A zip from anyone else is refused.
/// 4. Swaps it in place of the running app and relaunches.
///
/// Downloads made by the app itself carry no quarantine flag, so friends
/// don't need the `xattr` step again after the first install.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Equatable {
        let version: String
        let notes: String
        let downloadURL: URL
        let size: Int
        let pageURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Release, Double)
        case installing(Release)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// Set by a manual "Check for Updates…" so the UI can say "you're up to date".
    @Published var showResultAlert = false

    static let repo = "hudsonmusic/crossfade"
    private static let lastCheckKey = "update.lastCheck"
    private static let skippedKey = "update.skippedVersion"

    nonisolated static var currentVersion: String {
        if let fake = ProcessInfo.processInfo.environment["CF_FAKE_VERSION"] { return fake }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var timer: Timer?
    private var downloadTask: URLSessionDownloadTask?
    private var progressObservation: NSKeyValueObservation?

    // MARK: - Checking

    /// Called at launch: checks now if it's been a while, then every 12 h
    /// while the app stays open.
    func startAutomaticChecks() {
        guard Prefs.bool(Prefs.autoUpdate, default: true) else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        let due = Date().timeIntervalSince1970 - last > 6 * 3600
        if due {
            // Give launch a moment so the check never competes with it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                Task { await self?.check(userInitiated: false) }
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard Prefs.bool(Prefs.autoUpdate, default: true) else { return }
                await self?.check(userInitiated: false)
            }
        }
    }

    func check(userInitiated: Bool) async {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        state = .checking
        do {
            let release = try await Self.fetchLatest()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            let skipped = UserDefaults.standard.string(forKey: Self.skippedKey)
            if let release, Self.isNewer(release.version, than: Self.currentVersion),
               userInitiated || skipped != release.version {
                state = .available(release)
            } else {
                state = userInitiated ? .upToDate : .idle
            }
        } catch {
            // Offline etc.: stay quiet unless the user asked.
            state = userInitiated ? .failed("Couldn't reach GitHub. Check your connection and try again.") : .idle
        }
        // The banner already announces a new version; the alert is only
        // for "up to date" / "couldn't check" after a manual check.
        if userInitiated, case .available = state {} else if userInitiated { showResultAlert = true }
    }

    func skip(_ release: Release) {
        UserDefaults.standard.set(release.version, forKey: Self.skippedKey)
        state = .idle
    }

    func dismiss() {
        if case .downloading = state { return }
        if case .installing = state { return }
        state = .idle
    }

    private static func fetchLatest() async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Crossfade-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        struct Payload: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let size: Int }
            let tag_name: String
            let body: String?
            let html_url: URL?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.draft != true, payload.prerelease != true,
              let asset = payload.assets.first(where: { $0.name.hasSuffix("-macOS.zip") })
                ?? payload.assets.first(where: { $0.name.hasSuffix(".zip") }) else { return nil }
        return Release(
            version: normalize(payload.tag_name),
            notes: payload.body ?? "",
            downloadURL: asset.browser_download_url,
            size: asset.size,
            pageURL: payload.html_url
        )
    }

    nonisolated static func normalize(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// Numeric compare: 1.10 > 1.9, 1.1 == 1.1.0.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = normalize(a).split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let pb = normalize(b).split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Installing

    func install(_ release: Release) {
        state = .downloading(release, 0)
        let task = URLSession.shared.downloadTask(with: release.downloadURL) { tempURL, response, error in
            // The temp file is deleted when this returns: move it first.
            var kept: URL?
            if let tempURL, error == nil, (response as? HTTPURLResponse)?.statusCode == 200 {
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("crossfade-update-\(UUID().uuidString).zip")
                if (try? FileManager.default.moveItem(at: tempURL, to: dest)) != nil { kept = dest }
            }
            Task { @MainActor in
                let me = Updater.shared
                me.progressObservation = nil
                guard let zip = kept else {
                    me.state = .failed("The download didn't finish. Try again.")
                    return
                }
                me.state = .installing(release)
                await me.finishInstall(zip: zip, release: release)
            }
        }
        progressObservation = task.progress.observe(\.fractionCompleted) { progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                let updater = Updater.shared
                guard case .downloading(let r, let old) = updater.state,
                      fraction - old >= 0.01 || fraction >= 1 else { return }
                updater.state = .downloading(r, fraction)
            }
        }
        downloadTask = task
        task.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        progressObservation = nil
        state = .idle
    }

    private func finishInstall(zip: URL, release: Release) async {
        let current = Bundle.main.bundleURL
        let dryRun = ProcessInfo.processInfo.environment["CF_UPDATE_DRYRUN"] != nil
        let result: Result<URL, UpdateError> = await Task.detached(priority: .userInitiated) {
            Self.unpackAndVerify(zip: zip, expectedVersion: release.version, current: current)
        }.value

        switch result {
        case .failure(let error):
            state = .failed(error.message)
        case .success(let newApp):
            if dryRun {
                NSLog("Crossfade updater dry run: verified %@", newApp.path)
                state = .failed("Dry run: \(release.version) downloaded and verified, not installed.")
                return
            }
            do {
                try Self.swap(current: current, with: newApp)
                Self.relaunch(at: current)
            } catch {
                // No permission to replace it (e.g. installed by another
                // account): hand the verified copy to the user instead.
                let fallback = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent(newApp.lastPathComponent)
                try? FileManager.default.removeItem(at: fallback)
                if (try? FileManager.default.moveItem(at: newApp, to: fallback)) != nil {
                    NSWorkspace.shared.activateFileViewerSelecting([fallback])
                    state = .failed("Couldn't replace the app automatically. The new version is in Downloads — drag it into Applications.")
                } else {
                    state = .failed("Couldn't install the update: \(error.localizedDescription)")
                }
            }
        }
    }

    struct UpdateError: Error { let message: String }

    nonisolated private static func unpackAndVerify(zip: URL, expectedVersion: String, current: URL) -> Result<URL, UpdateError> {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: zip) }
        let folder = fm.temporaryDirectory.appendingPathComponent("crossfade-update-\(UUID().uuidString)")
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return .failure(UpdateError(message: "Couldn't unpack the update."))
        }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        do { try ditto.run(); ditto.waitUntilExit() } catch {}
        guard ditto.terminationStatus == 0,
              let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              let app = items.first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: app) else {
            return .failure(UpdateError(message: "The update file wasn't a valid app."))
        }
        guard bundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            return .failure(UpdateError(message: "The update wasn't Crossfade, so it wasn't installed."))
        }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard !isNewer(expectedVersion, than: version) else {
            return .failure(UpdateError(message: "The downloaded app's version didn't match the release."))
        }
        // Same developer, valid signature - otherwise refuse.
        guard let newTeam = teamIdentifier(of: app, validate: true) else {
            return .failure(UpdateError(message: "The update's signature couldn't be verified, so it wasn't installed."))
        }
        guard let ourTeam = teamIdentifier(of: current, validate: false) else {
            return .failure(UpdateError(message: "This copy of Crossfade isn't signed (a development build), so it can't update itself."))
        }
        guard newTeam == ourTeam else {
            return .failure(UpdateError(message: "The update was signed by a different developer, so it wasn't installed."))
        }
        // Belt and braces: never leave a quarantine flag on it.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", app.path]
        try? xattr.run(); xattr.waitUntilExit()
        return .success(app)
    }

    nonisolated private static func teamIdentifier(of url: URL, validate: Bool) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        if validate {
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
            guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return nil }
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Atomic swap on the same volume; the old copy goes to the Trash so
    /// nothing is ever lost.
    nonisolated private static func swap(current: URL, with newApp: URL) throws {
        let fm = FileManager.default
        let staging = current.deletingLastPathComponent()
            .appendingPathComponent(".Crossfade-update-\(UUID().uuidString).app")
        try fm.moveItem(at: newApp, to: staging) // may cross volumes: copy happens here
        do {
            var trashed: NSURL?
            try fm.trashItem(at: current, resultingItemURL: &trashed)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        try fm.moveItem(at: staging, to: current)
    }

    private static func relaunch(at url: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to quit, then open the new copy.
        shell.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", url.path]
        try? shell.run()
        NSApp.terminate(nil)
    }
}
