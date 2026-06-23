import Foundation
import Combine

/// One snapshot of plan usage, mirroring Claude's `/api/organizations/{id}/usage`.
struct UsageSnapshot: Equatable {
    var fiveHourPercent: Double      // 0...100
    var weeklyPercent: Double        // 0...100
    var fiveHourResetAt: Date?
    var weeklyResetAt: Date?
    var updatedAt: Date

    static let empty = UsageSnapshot(
        fiveHourPercent: 0, weeklyPercent: 0,
        fiveHourResetAt: nil, weeklyResetAt: nil, updatedAt: .distantPast
    )
}

/// Holds the current usage snapshot and refreshes it from the live provider.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot = .empty
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var hasData = false

    private let session = UsageSession()
    private var timer: Timer?
    private let interval: TimeInterval = 60

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let session = self.session
        Task { @MainActor in
            do {
                // UsageSession is an actor, so the blocking keychain/sqlite work
                // runs off the main thread and the Keychain is read at most once.
                let snap = try await session.fetch()
                snapshot = snap
                hasData = true
                lastError = nil
            } catch {
                lastError = String(describing: error)
                Log.write("refresh failed: \(error)")
            }
            isRefreshing = false
        }
    }
}
