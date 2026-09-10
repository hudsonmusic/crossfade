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
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("PythonEngine/crossfade-engine")
            if FileManager.default.isExecutableFile(atPath: bundled.path) {
                return .bundledBinary(bundled)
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
    static func run<Response: Decodable>(command: [String: Any]) async throws -> Response {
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

        let payload = try JSONSerialization.data(withJSONObject: command)
        stdin.fileHandleForWriting.write(payload)
        stdin.fileHandleForWriting.closeFile()

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(data: errData, encoding: .utf8) ?? "unknown error"
            throw EngineError.processFailed(message)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: outData)
        } catch {
            throw EngineError.decodingFailed(error)
        }
    }
}
