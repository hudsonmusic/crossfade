// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Crossfade",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Crossfade",
            path: "Sources/Crossfade"
        )
    ]
)

// Note: the Python engine lives in ../PythonEngine (outside this target's
// source tree, since SPM resources must live inside the target directory).
// EngineBridge.swift locates it relative to the app bundle / repo root at
// runtime. Once this becomes a proper .app via Xcode, copy PythonEngine
// into the app bundle's Resources as a build phase instead.
