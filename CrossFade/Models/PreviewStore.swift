import Combine
import Foundation

/// Which track (if any) is loaded in the bottom preview/player bar.
/// Shared via environmentObject so both the Library list and the Setlist
/// list can select a track into the same player.
@MainActor
final class PreviewStore: ObservableObject {
    @Published var selectedTrack: Track?
}
