import Foundation

/// Talks to PythonEngine/engine/cli.py as a subprocess. One call = one
/// process spawn + one JSON round-trip over stdin/stdout, so callers should
/// batch (e.g. "analyze these 40 files") rather than call per-track.
///
/// This is dev-scaffold plumbing: it locates PythonEngine by walking up
/// from the source file's own path, which only works when running via
/// `swift run` from the repo. Once this ships as a real .app, bundle
/// PythonEngine into the app's Resources and point `enginePath` there
/// instead (see note in Package.swift).
enum EngineBridge {
    enum EngineError: Error, LocalizedError {
        case pythonNotFound
        case engineNotFound
        case processFailed(String)
        case decodingFailed(Error)

        var errorDescription: String? {
            switch self {
            case .pythonNotFound: return "Couldn't find a python3 interpreter."
            case .engineNotFound: return "Couldn't locate PythonEngine/engine/cli.py."
            case .processFailed(let stderr): return "Analysis engine failed: \(stderr)"
            case .decodingFailed(let err): return "Couldn't decode engine response: \(err)"
            }
        }
    }

    private static var repoRoot: URL {
        // Sources/Crossfade/Services/EngineBridge.swift -> repo root is 4 levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var cliPath: URL {
        repoRoot.appendingPathComponent("PythonEngine/engine/cli.py")
    }

    /// Prefer the engine's own venv if present, else fall back to `python3` on PATH.
    private static var pythonExecutable: URL {
        let venvPython = repoRoot.appendingPathComponent("PythonEngine/.venv/bin/python3")
        if FileManager.default.isExecutableFile(atPath: venvPython.path) {
            return venvPython
        }
        return URL(fileURLWithPath: "/usr/bin/env")
    }

    /// Sends a JSON command to cli.py and decodes the JSON response.
    /// `command` is e.g. {"action": "analyze", "paths": [...]}.
    static func run<Response: Decodable>(command: [String: Any]) async throws -> Response {
        guard FileManager.default.fileExists(atPath: cliPath.path) else {
            throw EngineError.engineNotFound
        }

        let process = Process()
        let usingEnvWrapper = pythonExecutable.lastPathComponent == "env"
        process.executableURL = pythonExecutable
        process.arguments = usingEnvWrapper ? ["python3", cliPath.path] : [cliPath.path]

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
