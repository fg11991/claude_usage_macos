import Foundation
import Combine

/// One snapshot of Codex plan usage, read from the local rollout files.
///
/// Codex's TUI shows *remaining* usage, but the rollout files record `used_percent`
/// directly — so we display the used percentage, matching Claude's used-style.
struct CodexSnapshot: Equatable {
    var fiveHourPercent: Double      // 0...100 (primary window, 300 min)
    var weeklyPercent: Double        // 0...100 (secondary window, 10080 min)
    var fiveHourResetAt: Date?
    var weeklyResetAt: Date?
    var dataAt: Date?                 // when Codex actually wrote this snapshot
    var updatedAt: Date              // when we last read the files

    static let empty = CodexSnapshot(
        fiveHourPercent: 0, weeklyPercent: 0,
        fiveHourResetAt: nil, weeklyResetAt: nil, dataAt: nil, updatedAt: .distantPast
    )
}

/// Reads Codex rate limits from `~/.codex/sessions/**/rollout-*.jsonl`.
///
/// Each turn Codex appends a `token_count` event whose `rate_limits` carries a
/// `primary` (5-hour) and `secondary` (weekly) window with `used_percent`, `window_minutes`,
/// and `resets_at` (unix seconds). Rate limits are account-global, so the freshest
/// snapshot is the last `rate_limits` line in the most recently written rollout.
@MainActor
final class CodexStore: ObservableObject {
    @Published private(set) var snapshot: CodexSnapshot = .empty
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var hasData = false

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
        Task {
            do {
                let snap = try await Self.read()
                snapshot = snap
                hasData = true
                lastError = nil
            } catch {
                lastError = String(describing: error)
                Log.write("codex refresh failed: \(error)")
                if snapshot.updatedAt == .distantPast { hasData = false }
            }
            isRefreshing = false
        }
    }

    // MARK: - Reading (off the main actor)

    nonisolated private static func read() async throws -> CodexSnapshot {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        guard fm.fileExists(atPath: dir.path) else { throw CodexError.notFound }

        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        var files: [(url: URL, mtime: Date)] = []
        if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            while let u = en.nextObject() as? URL {
                guard u.pathExtension == "jsonl", u.lastPathComponent.hasPrefix("rollout-") else { continue }
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if m >= cutoff { files.append((u, m)) }
            }
        }
        files.sort { $0.mtime > $1.mtime }

        // The newest rollout that carries a rate_limits line has the freshest numbers.
        for f in files.prefix(20) {
            if let (rl, ts) = lastRateLimits(in: f.url) { return snapshot(from: rl, tsString: ts) }
        }
        throw CodexError.noRateLimits
    }

    nonisolated private static func lastRateLimits(in url: URL) -> (RateLimits, String?)? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let dec = JSONDecoder()
        var found: (RateLimits, String?)?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.contains("\"rate_limits\""), line.contains("used_percent") else { continue }
            if let d = line.data(using: .utf8),
               let row = try? dec.decode(RolloutLine.self, from: d),
               let rl = row.payload?.rate_limits {
                found = (rl, row.timestamp)   // keep the last one
            }
        }
        return found
    }

    nonisolated private static func snapshot(from rl: RateLimits, tsString: String?) -> CodexSnapshot {
        func pct(_ w: Window?) -> Double { w?.used_percent ?? 0 }
        func reset(_ w: Window?) -> Date? { w?.resets_at.map { Date(timeIntervalSince1970: $0) } }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter(); isoPlain.formatOptions = [.withInternetDateTime]
        let dataAt = tsString.flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
        return CodexSnapshot(
            fiveHourPercent: pct(rl.primary),
            weeklyPercent: pct(rl.secondary),
            fiveHourResetAt: reset(rl.primary),
            weeklyResetAt: reset(rl.secondary),
            dataAt: dataAt,
            updatedAt: Date()
        )
    }

    // MARK: - Wire models

    private struct RolloutLine: Decodable {
        let timestamp: String?
        let payload: Payload?
        struct Payload: Decodable {
            let type: String?
            let rate_limits: RateLimits?
        }
    }
    struct RateLimits: Decodable {
        let primary: Window?
        let secondary: Window?
    }
    struct Window: Decodable {
        let used_percent: Double?
        let window_minutes: Int?
        let resets_at: Double?
    }
}

enum CodexError: Error, CustomStringConvertible {
    case notFound
    case noRateLimits
    var description: String {
        switch self {
        case .notFound:     return "未找到 ~/.codex/sessions（Codex 未安装或未使用过）"
        case .noRateLimits: return "Codex 记录里暂无用量数据（先在 Codex 里跑一次）"
        }
    }
}
