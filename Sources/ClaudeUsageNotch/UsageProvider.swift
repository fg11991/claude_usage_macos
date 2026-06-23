import Foundation

/// Fetches live plan usage from claude.ai using the desktop app's session cookie.
struct UsageProvider: Sendable {
    enum ProviderError: Error, CustomStringConvertible {
        case http(Int), noOrg, decode(String)
        var description: String {
            switch self {
            case .http(let c): return "HTTP \(c)"
            case .noOrg:       return "no organization found"
            case .decode(let s): return "decode: \(s)"
            }
        }
    }

    private let base = "https://claude.ai/api"

    // MARK: - Organization discovery

    func organizationID(sessionKey: String) async throws -> String {
        let data = try await get("\(base)/organizations", sessionKey: sessionKey)
        let orgs = try JSONDecoder().decode([Organization].self, from: data)
        let chosen = orgs.first(where: { ($0.capabilities ?? []).contains(where: { $0.contains("chat") }) })
            ?? orgs.first
        guard let uuid = chosen?.uuid else { throw ProviderError.noOrg }
        return uuid
    }

    // MARK: - Usage

    func usage(orgID: String, sessionKey: String) async throws -> UsageSnapshot {
        let data = try await get("\(base)/organizations/\(orgID)/usage", sessionKey: sessionKey)
        let resp: UsageResponse
        do {
            resp = try JSONDecoder().decode(UsageResponse.self, from: data)
        } catch {
            throw ProviderError.decode(String(describing: error))
        }
        let five = resp.five_hour?.utilization ?? 0
        let week = resp.seven_day?.utilization ?? 0
        Log.write("usage ok: 5h=\(five)% weekly=\(week)%")
        return UsageSnapshot(
            fiveHourPercent: five,
            weeklyPercent: week,
            fiveHourResetAt: parseDate(resp.five_hour?.resets_at),
            weeklyResetAt: parseDate(resp.seven_day?.resets_at),
            updatedAt: Date()
        )
    }

    // MARK: - HTTP

    private func get(_ urlString: String, sessionKey: String) async throws -> Data {
        var request = URLRequest(url: URL(string: urlString)!)
        request.setValue("sessionKey=\(sessionKey)", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            Log.write("GET \(urlString) -> \(code)")
            throw ProviderError.http(code)
        }
        return data
    }

    private func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }
}

/// Caches the session key and org id so we hit the Keychain at most once per launch
/// (and only re-read on auth failure). This is what stops the repeated Keychain prompts.
actor UsageSession {
    private let provider = UsageProvider()
    private var sessionKey: String?
    private var orgID: String?

    func fetch() async throws -> UsageSnapshot {
        do {
            return try await attempt()
        } catch UsageProvider.ProviderError.http(let code) where code == 401 || code == 403 {
            // Token likely rotated — drop caches and re-read the cookie once.
            Log.write("auth \(code): clearing cached session, retrying")
            sessionKey = nil
            orgID = nil
            return try await attempt()
        }
    }

    private func attempt() async throws -> UsageSnapshot {
        let key: String
        if let sessionKey {
            key = sessionKey
        } else {
            key = try CookieStore.sessionKey()   // <- the only Keychain access
            sessionKey = key
        }

        let org: String
        if let orgID {
            org = orgID
        } else {
            org = try await provider.organizationID(sessionKey: key)
            orgID = org
        }

        return try await provider.usage(orgID: org, sessionKey: key)
    }
}

// MARK: - Wire models

private struct Organization: Decodable {
    let uuid: String?
    let capabilities: [String]?
}

private struct UsageResponse: Decodable {
    struct Window: Decodable {
        let utilization: Double?
        let resets_at: String?
    }
    let five_hour: Window?
    let seven_day: Window?
}
