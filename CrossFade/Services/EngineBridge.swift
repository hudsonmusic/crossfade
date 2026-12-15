import Foundation

/// Talks to the Python analysis/sequencing engine as a subprocess. One call
/// = one process spawn + one JSON round-trip over stdin/stdout, so callers
/// should batch (e.g. "analyze these 40 files") rather than call per-track.
///
/// Two ways this gets invoked, checked in order:
///
/// 1. **Bundled binary** — a standalone executable built by
///    `PythonEngine/build_engine.sh` (PyInstaller), containing Python +
///    librosa/numpy/etc. baked in. No system Python needed. This is what
///    ships in a built .app: the binary lives at
///    `CrossFade/PythonEngine/crossfade-engine` in the source tree, which
///    Xcode's file-system-synchronized group bundles automatically into
///    the app's Resources. Run `./PythonEngine/build_engine.sh` any time
///    the Python engine code changes and you want that reflected in the
///    actual app — Xcode won't do this for you automatically.
/// 2. **Dev-mode fallback** — if no bundled binary is found (e.g. you
///    haven't run the build script yet), falls back to invoking
///    `PythonEngine/run_engine.py` via the dev venv's `python3`, same as
///    before. Lets you iterate on the Python code without rebuilding the
///    binary every time.
/// One progress update from a running engine command, parsed from a
/// "PROGRESS <current>/<total> <label>" line the engine writes to stderr
/// as it works (see PythonEngine/engine/cli.py's _emit_progress).
struct EngineProgress: Sendable {
    var current: Int
    var total: Int
    var label: String

    var fraction: Double {
        guard total > 0 else { return 0 }
        return Double(current) / Double(total)
    }

    static func parse(_ line: String) -> EngineProgress? {
        guard line.hasPrefix("PROGRESS ") else { return nil }
        let rest = line.dropFirst("PROGRESS ".count)
        let parts = rest.split(separator: " ", maxSplits: 1)
        guard let first = parts.first else { return nil }
        let counts = first.split(separator: "/")
        guard counts.count == 2, let current = Int(counts[0]), let total = Int(counts[1]) else { return nil }
        let label = parts.count > 1 ? String(parts[1]) : ""
        return EngineProgress(current: current, total: total, label: label)
    }
}

enum EngineBridge {
    enum EngineError: Error, LocalizedError {
        case engineNotFound
        case processFailed(String)
        case decodingFailed(Error)

        var errorDescription: String? {
            switch self {
            case .engineNotFound:
                return "Couldn't find the analysis engine (bundled binary or dev venv)."
            case .processFailed(let stderr):
                return "Analysis engine failed: \(stderr)"
            case .decodingFailed(let err):
                return "Couldn't decode engine response: \(err)"
            }
        }
    }

    /// How to launch the engine process: a standalone bundled binary run
    /// directly, or a python3 interpreter run against cli.py.
    private enum Invocation {
        case bundledBinary(URL)
        case pythonScript(interpreter: URL, cliPath: URL)
    }

    private static var repoRoot: URL {
        // CrossFade/Services/EngineBridge.swift -> repo root is 3 levels up.
        // (Only meaningful in dev-mode fallback; the bundled binary is
        // located via Bundle.main instead, which works in a shipped .app.)
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func resolveInvocation() -> Invocation? {
        // 1. Bundled binary, wherever Xcode put it in the built app.
        // Xcode's synced group flattens the source tree's PythonEngine/
        // folder, so it lands at Resources/crossfade-engine; the nested
        // path is kept in case the project is ever set to preserve folders.
        if let resourceURL = Bundle.main.resourceURL {
            for relative in ["crossfade-engine.bundle/crossfade-engine",
                             "PythonEngine/crossfade-engine.bundle/crossfade-engine",
                             "crossfade-engine", "PythonEngine/crossfade-engine"] {
                let bundled = resourceURL.appendingPathComponent(relative)
                if FileManager.default.isExecutableFile(atPath: bundled.path) {
                    return .bundledBinary(bundled)
                }
            }
        }

        // 2. Dev-mode fallback: venv python3 + run_engine.py from source.
        // (run_engine.py, not engine/cli.py directly - cli.py uses relative
        // imports that only resolve with proper package context; running it
        // as a bare script fails with "attempted relative import with no
        // known parent package". run_engine.py sits next to the `engine`
        // package so Python's automatic sys.path[0] insertion makes the
        // import work regardless of cwd.)
        let cliPath = repoRoot.appendingPathComponent("PythonEngine/run_engine.py")
        guard FileManager.default.fileExists(atPath: cliPath.path) else { return nil }

        let venvPython = repoRoot.appendingPathComponent("PythonEngine/.venv/bin/python3")
        if FileManager.default.isExecutableFile(atPath: venvPython.path) {
            return .pythonScript(interpreter: venvPython, cliPath: cliPath)
        }
        // Last resort: whatever python3 is on PATH via /usr/bin/env.
        return .pythonScript(interpreter: URL(fileURLWithPath: "/usr/bin/env"), cliPath: cliPath)
    }

    /// Sends a JSON command to the engine and decodes the JSON response.
    /// `command` is e.g. {"action": "analyze", "paths": [...]}.
    ///
    /// Runs the actual process spawn + blocking I/O on a background
    /// DispatchQueue (not Task.detached - see comment below) so it
    /// doesn't tie up whatever actor called us (LibraryStore is
    /// @MainActor - without this, analyzing a folder would freeze the UI
    /// for the entire duration of the Python engine run).
    ///
    /// `onLine` receives every other stderr line as it arrives (used for
    /// streamed per-item results, e.g. "VIBE {...}"). Cancelling the
    /// calling Task terminates the engine process.
    static func run<Response: Decodable>(
        command: [String: Any],
        onProgress: (@Sendable (EngineProgress) -> Void)? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Response {
        // Serialize on the caller's side: [String: Any] isn't Sendable, so
        // we can't capture it directly in the closure below. Data is
        // Sendable and crosses the boundary cleanly.
        let payload = try JSONSerialization.data(withJSONObject: command)

        // Deliberately NOT Task.detached: detached tasks still run on
        // Swift concurrency's small cooperative thread pool, and blocking
        // that pool (Process.run() + DispatchGroup.wait() inside
        // runBlocking) can stall the whole concurrency runtime - including
        // MainActor dispatch - not just this one call. That's what was
        // actually freezing the UI, even though this looked "async."
        // DispatchQueue.global is a real, separate OS thread pool with no
        // such shared-starvation risk, so bridge to it explicitly instead.
        let handle = ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result: Response = try runBlocking(
                            payload: payload, handle: handle, onProgress: onProgress, onLine: onLine
                        )
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            handle.terminate()
        }
    }

    /// Lets a Task cancellation (any thread) terminate the engine process,
    /// including one that hasn't been launched yet when cancel arrives.
    nonisolated private final class ProcessHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        /// Registers the launched process; returns false if already cancelled.
        func attach(_ process: Process) -> Bool {
            lock.lock(); defer { lock.unlock() }
            self.process = process
            return !cancelled
        }

        func terminate() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }

        var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return cancelled
        }
    }

    private static func runBlocking<Response: Decodable>(
        payload: Data,
        handle: ProcessHandle,
        onProgress: (@Sendable (EngineProgress) -> Void)?,
        onLine: (@Sendable (String) -> Void)?
    ) throws -> Response {
        guard let invocation = resolveInvocation() else {
            throw EngineError.engineNotFound
        }

        let process = Process()
        switch invocation {
        case .bundledBinary(let binary):
            process.executableURL = binary
            process.arguments = []
        case .pythonScript(let interpreter, let cliPath):
            let usingEnvWrapper = interpreter.lastPathComponent == "env"
            process.executableURL = interpreter
            process.arguments = usingEnvWrapper ? ["python3", cliPath.path] : [cliPath.path]
        }

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        if !handle.attach(process) {
            process.terminate()
        }

        stdin.fileHandleForWriting.write(payload)
        stdin.fileHandleForWriting.closeFile()

        // Read stdout and stderr concurrently, not sequentially: if the
        // child writes enough to stderr to fill the OS pipe buffer while
        // we're still blocked reading stdout to EOF, the child blocks on
        // its stderr write and we deadlock waiting for stdout to close.
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = stderr.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break } // EOF: process closed stderr
                buffer.append(chunk)
                errData.append(chunk)
                while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[buffer.startIndex..<newlineIndex]
                    buffer.removeSubrange(buffer.startIndex...newlineIndex)
                    if let line = String(data: lineData, encoding: .utf8) {
                        if let progress = EngineProgress.parse(line) {
                            onProgress?(progress)
                        } else {
                            onLine?(line)
                        }
                    }
                }
            }
            group.leave()
        }
        group.wait()

        process.waitUntilExit()

        if handle.isCancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            let message = String(data: errData, encoding: .utf8) ?? "unknown error"
            throw EngineError.processFailed(message)
        }

        do {
            let decoder = JSONDecoder()
            // Python emits snake_case (is_major, ordered_track_ids, ...);
            // Swift models are camelCase. Converting here means individual
            // model types don't need explicit CodingKeys just to match.
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Response.self, from: outData)
        } catch {
            throw EngineError.decodingFailed(error)
        }
    }
}
