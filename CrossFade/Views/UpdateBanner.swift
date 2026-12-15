import SwiftUI

/// Small pill at the top of the window when a new version is on GitHub.
struct UpdateBanner: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Group {
            switch updater.state {
            case .available(let r):
                pill {
                    Text("Crossfade \(r.version) is available").font(.callout.weight(.medium))
                    Button("Install & Relaunch") { updater.install(r) }.buttonStyle(.borderedProminent).tint(Theme.accent)
                    Button("Skip") { updater.skip(r) }
                    Button("Later") { updater.dismiss() }
                }
            case .downloading(let r, let f):
                pill {
                    Text("Downloading \(r.version)…").font(.callout)
                    ProgressView(value: f).frame(width: 140)
                    Button("Cancel") { updater.cancelDownload() }
                }
            case .installing:
                pill { ProgressView().controlSize(.small); Text("Installing…").font(.callout) }
            case .failed(let message) where !updater.showResultAlert:
                pill { Text(message).font(.callout); Button("OK") { updater.dismiss() } }
            default:
                EmptyView()
            }
        }
        .padding(.top, 8)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: updater.state)
        .alert(alertTitle, isPresented: $updater.showResultAlert) {
            Button("OK") { if case .available = updater.state {} else { updater.dismiss() } }
        }
    }

    private var alertTitle: String {
        switch updater.state {
        case .upToDate: return "You're up to date (Crossfade \(Updater.currentVersion))"
        case .available(let r): return "Crossfade \(r.version) is available"
        case .failed(let m): return m
        default: return "Checking for updates…"
        }
    }

    private func pill<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) { content() }
            .controlSize(.small)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}
