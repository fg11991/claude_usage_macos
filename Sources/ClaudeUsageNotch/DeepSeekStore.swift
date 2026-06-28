import Foundation

// MARK: - Data types

/// Token totals for one DeepSeek model.
struct DeepSeekModelUsage: Equatable {
    var model: String
    var blockTokens: Int
    var todayTokens: Int
}

/// What the compact pill shows for DeepSeek mode.
enum PillDisplayMode: Equatable {
    case balance   // ¥XX.XX
    case tokens    // model-name 123k
}

/// One snapshot of DeepSeek usage & balance.
struct DeepSeekSnapshot: Equatable {
    var models: [DeepSeekModelUsage]   // biggest first
    var totalBalance: Double = 0
    var grantedBalance: Double = 0
    var toppedUpBalance: Double = 0
    var blockResetAt: Date?
    var updatedAt: Date = .distantPast

    static let empty = DeepSeekSnapshot(models: [])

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

/// Fetches DeepSeek balance from API and reads token usage from local transcripts.
///
/// Balance: `GET /user/balance` (needs API key).
/// Tokens: scanned from `~/.claude/projects/**/*.jsonl`, filtered to models whose
///         name contains "deepseek".  No cost/pricing computation — just token counts.
@MainActor
final class DeepSeekStore: ObservableObject {
    @Published private(set) var snapshot: DeepSeekSnapshot = .empty
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var hasData = false

    // Model / window selection (same shape as TokenUsageStore).
    @Published var selection: ModelSelection = .all
    @Published var window: TokenWindow = .today
    @Published var pillMode: PillDisplayMode = .balance

    private var userChoseModel = false
    private var timer: Timer?
    private let interval: TimeInterval = 60
    private let baseURL = "https://api.deepseek.com"
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c)
    }()

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func select(_ sel: ModelSelection) {
        selection = sel; userChoseModel = true
    }

    func selectWindow(_ win: TokenWindow) { window = win }

    func togglePillMode() { pillMode = (pillMode == .balance) ? .tokens : .balance }

    // MARK: - Refresh

    private func resolveAPIKey() -> String? {
        let configPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deepseek/config.json").path
        if FileManager.default.fileExists(atPath: configPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: configPath)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let key = obj["api_key"] as? String, !key.isEmpty { return key }
        return ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let key = resolveAPIKey()
        let session = self.session
        Task { @MainActor in
            do {
                async let tokenSnap = readTokensFromTranscripts()
                let balance: (total: Double, granted: Double, toppedUp: Double)?
                if let key {
                    balance = try? await fetchBalance(apiKey: key, session: session)
                } else { balance = nil }

                let tokens = try await tokenSnap
                snapshot = DeepSeekSnapshot(
                    models: tokens.models,
                    totalBalance: balance?.total ?? snapshot.totalBalance,
                    grantedBalance: balance?.granted ?? snapshot.grantedBalance,
                    toppedUpBalance: balance?.toppedUp ?? snapshot.toppedUpBalance,
                    blockResetAt: tokens.blockResetAt,
                    updatedAt: Date()
                )
                hasData = true
                lastError = nil

                // Auto-select first model if user hasn't chosen one.
                if !userChoseModel, let first = tokens.models.first {
                    selection = .model(first.model)
                }
                // Drop selection if chosen model disappeared.
                if case .model(let m) = selection, !tokens.models.contains(where: { $0.model == m }) {
                    selection = tokens.models.first.map { .model($0.model) } ?? .all
                }
            } catch {
                lastError = String(describing: error)
                Log.write("deepseek refresh failed: \(error)")
                if snapshot.updatedAt == .distantPast { hasData = false }
            }
            isRefreshing = false
        }
    }

    // MARK: - Balance API

    private func fetchBalance(apiKey: String, session: URLSession) async throws -> (total: Double, granted: Double, toppedUp: Double) {
        var req = URLRequest(url: URL(string: "\(baseURL)/user/balance")!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw DeepSeekError.http("invalid response") }
        guard http.statusCode == 200 else { throw DeepSeekError.http("HTTP \(http.statusCode)") }
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let body = try decoder.decode(BalanceResponse.self, from: data)
        let info = body.balanceInfos.first(where: { $0.currency == "CNY" }) ?? body.balanceInfos.first
        guard let info else { throw DeepSeekError.parse("no balance_infos") }
        return (Double(info.totalBalance) ?? 0, Double(info.grantedBalance) ?? 0, Double(info.toppedUpBalance) ?? 0)
    }

    private struct BalanceResponse: Decodable {
        let balanceInfos: [Info]
        struct Info: Decodable { let currency: String; let totalBalance: String; let grantedBalance: String; let toppedUpBalance: String }
    }

    // MARK: - Transcript token scanning

    private struct TokenResult { let models: [DeepSeekModelUsage]; let blockResetAt: Date? }

    private func readTokensFromTranscripts() throws -> TokenResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let projectsDir = home.appendingPathComponent(".claude/projects")
        let cal = Calendar.current; let now = Date()
        let todayStart = cal.startOfDay(for: now)

        guard FileManager.default.fileExists(atPath: projectsDir.path) else {
            return TokenResult(models: [], blockResetAt: nil)
        }
        let files = (try? FileManager.default.subpathsOfDirectory(atPath: projectsDir.path))?
            .filter { $0.hasSuffix(".jsonl") } ?? []

        let cutoff = cal.date(byAdding: .day, value: -35, to: now) ?? now
        var entries: [Counted] = []
        for file in files {
            let url = projectsDir.appendingPathComponent(file)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let mod = attrs[.modificationDate] as? Date, mod >= cutoff else { continue }
            parseTranscript(url: url, into: &entries)
        }
        guard !entries.isEmpty else { return TokenResult(models: [], blockResetAt: nil) }

        // 5-hour block (same logic as TokenUsageReader)
        let sorted = entries.sorted { $0.date < $1.date }
        var blockStart = sorted[0].date.flooredToHour()
        let fiveH: TimeInterval = 5 * 3600
        var blockByModel: [String: Int] = [:]
        var todayByModel: [String: Int] = [:]
        for e in sorted {
            if e.date.timeIntervalSince(blockStart) >= fiveH
               || e.date.timeIntervalSince(blockStart) < 0 { blockStart = e.date.flooredToHour() }
            if e.date >= blockStart && e.date < blockStart.addingTimeInterval(fiveH) {
                blockByModel[e.model, default: 0] += e.tokens
            }
            if e.date >= todayStart { todayByModel[e.model, default: 0] += e.tokens }
        }
        let blockResetAt = blockStart.addingTimeInterval(fiveH)

        let names = Set(blockByModel.keys).union(todayByModel.keys)
        let models = names
            .map { DeepSeekModelUsage(model: $0, blockTokens: blockByModel[$0] ?? 0, todayTokens: todayByModel[$0] ?? 0) }
            .sorted { ($0.todayTokens, $0.blockTokens) > ($1.todayTokens, $1.blockTokens) }

        return TokenResult(models: models, blockResetAt: blockResetAt)
    }

    private struct Counted { let date: Date; let model: String; let tokens: Int }

    private func parseTranscript(url: URL, into out: inout [Counted]) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let decoder = JSONDecoder()
        let isoFrac = _isoFractional; let isoPlain = _isoPlain
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.contains("\"usage\""),
                  let data = line.data(using: .utf8),
                  let row = try? decoder.decode(Row.self, from: data),
                  row.type == "assistant",
                  let model = row.message?.model,
                  model.lowercased().contains("deepseek"),
                  let usage = row.message?.usage,
                  let ts = row.timestamp.flatMap({ isoFrac.date(from: $0) ?? isoPlain.date(from: $0) })
            else { continue }
            let tokens = (usage.input_tokens ?? 0) + (usage.output_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0)
            guard tokens > 0 else { continue }
            out.append(Counted(date: ts, model: model, tokens: tokens))
        }
    }

    private struct Row: Decodable {
        let type: String?; let timestamp: String?; let message: Message?
        struct Message: Decodable { let model: String?; let usage: Usage? }
        struct Usage: Decodable {
            let input_tokens: Int?; let output_tokens: Int?; let cache_creation_input_tokens: Int?
        }
    }

    private let _isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private let _isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
}

enum DeepSeekError: Error, CustomStringConvertible {
    case http(String); case parse(String)
    var description: String {
        switch self { case .http(let s): return "DeepSeek API 请求失败：\(s)"; case .parse(let s): return "DeepSeek 数据解析失败：\(s)" }
    }
}
