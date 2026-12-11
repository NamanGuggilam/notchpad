import AppKit
import Combine

/// Zen: one switch for the whole desktop, flipped from the Ledge dock (or Lumen). NotchPad listens and quiets
/// itself: the music "ears" on the closed notch go away, and the open panel keeps only the tabs for working.
///
/// The shared contract: `~/Library/Application Support/DeskZen/state.json` holds `{"on": true}` (missing = off), and
/// the distributed notification `com.naman.zen.changed` says it changed.
final class ZenState: ObservableObject {
    static let shared = ZenState()
    private static let name = Notification.Name("com.naman.zen.changed")
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DeskZen/state.json")
    /// The tabs kept while Zen is on, in the usual order.
    static let tabs: [NotchTab] = [.calendar, .notes, .tasks, .code, .timer]

    @Published private(set) var on = false
    private var bag = Set<AnyCancellable>()

    private init() {
        on = ZenState.read()
        DistributedNotificationCenter.default().publisher(for: ZenState.name).receive(on: RunLoop.main).sink { [weak self] _ in
            let value = ZenState.read()
            if value != self?.on { self?.on = value }
        }.store(in: &bag)
    }

    private static func read() -> Bool {
        guard let data = try? Data(contentsOf: file), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["on"] as? Bool ?? false
    }
}
