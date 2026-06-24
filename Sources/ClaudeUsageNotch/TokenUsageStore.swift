import Foundation
import Combine

/// Token totals for one model.
struct ModelUsage: Equatable {
    var model: String
    var blockTokens: Int   // current 5-hour block
    var todayTokens: Int   // since local midnight
}

/// Which model the token view is focused on.
enum ModelSelection: Equatable {
    case all
    case model(String)
}

/// Which time window the token view reports.
enum TokenWindow: Equatable {
    case today   // since local midnight
    case block   // current rolling 5-hour block
}

/// A snapshot of local Claude Code token usage, read from the `~/.claude/projects`
/// JSONL transcripts. This is the data source for "proxy mode": it works no matter
/// what backend Claude Code talks to (Anthropic, a proxy like glm-5, an API key),
/// because it just sums the per-message `usage` each response reported — no
/// credentials, no network. Verified: glm-5 responses do record real token usage.
struct TokenSnapshot: Equatable {
    var models: [ModelUsage]      // biggest first (by today, then block)
    var blockResetAt: Date?       // current block start + 5h
    var updatedAt: Date

    static let empty = TokenSnapshot(models: [], blockResetAt: nil, updatedAt: .distantPast)

    var totalBlock: Int { models.reduce(0) { $0 + $1.blockTokens } }
    var totalToday: Int { models.reduce(0) { $0 + $1.todayTokens } }

    func blockTokens(for sel: ModelSelection) -> Int {
        switch sel {
        case .all:          return totalBlock
        case .model(let m): return models.first { $0.model == m }?.blockTokens ?? 0
        }
    }
    func todayTokens(for sel: ModelSelection) -> Int {
        switch sel {
        case .all:          return totalToday
        case .model(let m): return models.first { $0.model == m }?.todayTokens ?? 0
        }
    }

    func tokens(for sel: ModelSelection, window: TokenWindow) -> Int {
        switch window {
        case .today: return todayTokens(for: sel)
        case .block: return blockTokens(for: sel)
        }
    }
}

/// Holds the current token snapshot + which model is focused, refreshing from the
/// local transcripts.
@MainActor
final class TokenUsageStore: ObservableObject {
    @Published private(set) var snapshot: TokenSnapshot = .empty
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var hasData = false
    @Published private(set) var selection: ModelSelection = .all
    @Published private(set) var window: TokenWindow = .today

    private var userChoseModel = false
    private let reader = TokenUsageReader()
    private var timer: Timer?
    private let interval: TimeInterval = 60

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// User picked a model (or "all") from the card; sticks across refreshes.
    func select(_ sel: ModelSelection) {
        userChoseModel = true
        selection = sel
    }

    /// User picked the time window (today vs current 5-hour block).
    func selectWindow(_ w: TokenWindow) {
        window = w
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let reader = self.reader
        Task { @MainActor in
            do {
                let snap = try await reader.read()
                snapshot = snap
                hasData = true
                lastError = nil
                reconcileSelection(snap)
            } catch {
                lastError = String(describing: error)
                Log.write("token refresh failed: \(error)")
            }
            isRefreshing = false
        }
    }

    /// Until the user picks, focus the biggest model. If a chosen model disappears,
    /// fall back gracefully.
    private func reconcileSelection(_ snap: TokenSnapshot) {
        if !userChoseModel {
            selection = snap.models.first.map { .model($0.model) } ?? .all
            return
        }
        if case .model(let m) = selection, !snap.models.contains(where: { $0.model == m }) {
            selection = snap.models.first.map { .model($0.model) } ?? .all
        }
    }
}

/// Does the off-main-thread file scan + token accounting.
actor TokenUsageReader {
    private static let blockDuration: TimeInterval = 5 * 3600

    /// Counted tokens per message = input + output + cache-creation.
    /// Cache *reads* are excluded: reused context, not fresh work, and they dwarf
    /// everything else.
    private struct Counted { let date: Date; let model: String; let tokens: Int }

    func read() throws -> TokenSnapshot {
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let cutoff = min(startOfDay, now.addingTimeInterval(-6 * 3600))

        let entries = try scan(cutoff: cutoff)
        guard !entries.isEmpty else {
            return TokenSnapshot(models: [], blockResetAt: nil, updatedAt: now)
        }

        // Current 5-hour block (ccusage-style: a new block starts when an entry falls
        // past start+5h, or after a >=5h gap; blocks are floored to the hour). After
        // the loop, blockByModel/blockStart describe the most recent block.
        let sorted = entries.sorted { $0.date < $1.date }
        var blockStart = sorted[0].date.flooredToHour()
        var blockByModel: [String: Int] = [:]
        var lastDate = sorted[0].date
        for e in sorted {
            let beyondWindow = e.date >= blockStart.addingTimeInterval(Self.blockDuration)
            let bigGap = e.date.timeIntervalSince(lastDate) >= Self.blockDuration
            if beyondWindow || bigGap {
                blockStart = e.date.flooredToHour()
                blockByModel = [:]
            }
            blockByModel[e.model, default: 0] += e.tokens
            lastDate = e.date
        }

        var todayByModel: [String: Int] = [:]
        for e in entries where e.date >= startOfDay {
            todayByModel[e.model, default: 0] += e.tokens
        }

        let names = Set(blockByModel.keys).union(todayByModel.keys)
        let models = names
            .map { ModelUsage(model: $0, blockTokens: blockByModel[$0] ?? 0, todayTokens: todayByModel[$0] ?? 0) }
            .sorted { ($0.todayTokens, $0.blockTokens) > ($1.todayTokens, $1.blockTokens) }

        return TokenSnapshot(
            models: models,
            blockResetAt: blockStart.addingTimeInterval(Self.blockDuration),
            updatedAt: now
        )
    }

    private func scan(cutoff: Date) throws -> [Counted] {
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        var out: [Counted] = []
        for dir in projectDirs {
            let files = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )) ?? []
            for file in files where file.pathExtension == "jsonl" {
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let mtime, mtime < cutoff { continue }   // can't hold relevant entries
                parse(file: file, into: &out)
            }
        }
        return out
    }

    private func parse(file: URL, into out: inout [Counted]) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let decoder = JSONDecoder()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.contains("\"usage\""),
                  let data = line.data(using: .utf8),
                  let row = try? decoder.decode(Row.self, from: data),
                  row.type == "assistant",
                  let ts = row.timestamp.flatMap(parseDate),
                  let usage = row.message?.usage else { continue }
            let tokens = (usage.input_tokens ?? 0)
                + (usage.output_tokens ?? 0)
                + (usage.cache_creation_input_tokens ?? 0)
            guard tokens > 0 else { continue }   // skips synthetic/zero messages
            out.append(Counted(date: ts, model: row.message?.model ?? "unknown", tokens: tokens))
        }
    }

    // MARK: - Wire models

    private struct Row: Decodable {
        let type: String?
        let timestamp: String?
        let message: Message?
        struct Message: Decodable {
            let model: String?
            let usage: Usage?
        }
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
        }
    }

    // Actor-isolated so they're safe to reuse across the scan without re-allocating.
    private let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private func parseDate(_ s: String) -> Date? {
        if let d = isoFractional.date(from: s) { return d }
        return isoPlain.date(from: s)
    }
}

// MARK: - Helpers

extension Date {
    func flooredToHour() -> Date {
        let c = Calendar.current
        let comps = c.dateComponents([.year, .month, .day, .hour], from: self)
        return c.date(from: comps) ?? self
    }
}

/// 1234 -> "1.2k", 3_400_000 -> "3.4M".
func formatTokens(_ n: Int) -> String {
    switch n {
    case ..<1_000:        return "\(n)"
    case ..<1_000_000:    return String(format: "%.1fk", Double(n) / 1_000).replacingOccurrences(of: ".0k", with: "k")
    default:              return String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
    }
}

/// Short model label for pills and rows.
func shortModelName(_ raw: String) -> String {
    var s = raw
    for prefix in ["anthropic/", "zhipu/", "claude-"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
    return s
}
