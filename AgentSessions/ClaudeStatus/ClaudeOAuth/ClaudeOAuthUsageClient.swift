import Foundation
import CryptoKit
import os.log

private let log = OSLog(subsystem: "com.triada.AgentSessions", category: "ClaudeOAuth")

// MARK: - Raw DTOs (defensive decoding)
//
// Mirrors the shape observed from api.anthropic.com/api/oauth/usage.
// Uses optional fields throughout — fail closed in the normalizer, not here.

struct ClaudeOAuthRawUsageResponse: Decodable {
    let fiveHour: RawWindow?
    let sevenDay: RawWindow?
    let sevenDayOpus: RawWindow?
    let sevenDaySonnet: RawWindow?  // decoded but not yet surfaced in ClaudeLimitSnapshot

    /// The window list the account actually reports. Observed 2026-08-28 carrying
    /// `session`, `weekly_all` and `weekly_scoped` entries, while `seven_day_opus` and
    /// `seven_day_sonnet` were both null — so on a current account the named top-level
    /// keys are dead and this is the only place a model-scoped weekly window appears.
    ///
    /// Every field is optional on purpose. The same payload carries a dozen codenamed
    /// experiment keys (`tangelo`, `nimbus_quill`, `juniper_tide`, …) and new `kind` or
    /// `scope` values are expected; an unknown one must degrade to "no scoped window",
    /// never fail the whole usage fetch.
    let limits: [RawLimit]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOpus = "seven_day_opus"
        case sevenDaySonnet = "seven_day_sonnet"
        case limits
    }

    struct RawWindow: Decodable {
        let utilization: Double?   // percent used (0-100)
        let resetsAt: String?      // ISO 8601 timestamp

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
    }

    struct RawLimit: Decodable {
        let kind: String?          // "session" | "weekly_all" | "weekly_scoped" | future
        let group: String?         // "session" | "weekly"
        let percent: Double?       // percent used (0-100); arrives as a JSON integer
        let severity: String?      // "normal" | "warning"
        let resetsAt: String?
        let isActive: Bool?        // the server's own "this window is the binding one"
        let scope: RawScope?       // null on unscoped windows

        enum CodingKeys: String, CodingKey {
            case kind, group, percent, severity, scope
            case resetsAt = "resets_at"
            case isActive = "is_active"
        }

        struct RawScope: Decodable {
            let model: RawModel?   // `surface` also occurs here and is ignored

            struct RawModel: Decodable {
                let id: String?
                let displayName: String?   // "Fable" — the label to show the user

                enum CodingKeys: String, CodingKey {
                    case id
                    case displayName = "display_name"
                }
            }
        }
    }
}

// MARK: - OAuth Usage Client

enum ClaudeOAuthUsageClientError: Error {
    case networkError(Error)
    case httpError(Int)
    case decodingError(Error)
    case unauthorized           // 401 — token invalid/expired
    case accountUnavailable     // 402, or a 403 body that explicitly names plan/billing access
    case forbidden              // 403 permission/scope failure — not evidence of an inactive plan
    case rateLimited(retryAfter: TimeInterval)  // 429 — honor Retry-After
}

actor ClaudeOAuthUsageClient {
    private let session: URLSession
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    // Shared file cache compatible with ClaudeCodeStatusLine
    // (github.com/daniel3303/ClaudeCodeStatusLine). Both tools read/write the
    // same file so the per-account API quota (~few requests per 20 min) is
    // shared across all consumers rather than each one burning quota independently.
    private static let sharedCacheURL = URL(fileURLWithPath: "/tmp/claude/statusline-usage-cache.json")
    private static let sharedCacheTokenURL = URL(fileURLWithPath: "/tmp/claude/statusline-usage-cache.token")
    static let cacheMaxAge: TimeInterval = 3 * 60

    /// Resolved once at init from `claude --version`; falls back to a safe default.
    private let userAgent: String

    nonisolated static func isAccountUnavailableResponse(statusCode: Int, body: Data) -> Bool {
        if statusCode == 402 { return true }
        guard statusCode == 403,
              let message = String(data: body, encoding: .utf8)?.lowercased() else { return false }
        // A setup-token 403 commonly says the token lacks `user:profile`; that is
        // a scope problem, not a lapsed subscription. Only explicit account-plan
        // language is strong enough to raise the plan-inactive state.
        return message.contains("subscription")
            || message.contains("billing")
            || message.contains("plan inactive")
            || message.contains("inactive plan")
    }

    init(session: URLSession? = nil, userAgent: String? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = session ?? URLSession(configuration: config)
        self.userAgent = userAgent ?? Self.resolveUserAgent()
    }

    /// Shell out to `claude --version` with a timeout guard and cache the result.
    private static func resolveUserAgent() -> String {
        let fallback = "claude-code/0.0.0"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude", "--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return fallback }
        // Poll with timeout (matches ClaudeOAuthTokenResolver pattern)
        let maxWait = 20  // 2 seconds max
        var iterations = 0
        while process.isRunning && iterations < maxWait {
            Thread.sleep(forTimeInterval: 0.1)
            iterations += 1
        }
        if process.isRunning { process.terminate(); return fallback }
        guard process.terminationStatus == 0 else { return fallback }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return fallback }
        // Output is like "2.1.90 (Claude Code)" — extract version number
        let version = raw.components(separatedBy: " ").first ?? raw
        return "claude-code/\(version)"
    }

    typealias Reading = (response: ClaudeOAuthRawUsageResponse, bodyHash: String, rawBody: String, fromCache: Bool, fetchedAt: Date)

    enum FetchPolicy: Sendable {
        case cacheThenNetwork
        case cacheOnly
        case networkOnly
    }

    func fetch(token: String, policy: FetchPolicy) async throws -> Reading? {
        let tokenFP = tokenFingerprint(token)

        // Check shared file cache first — avoids redundant API calls across
        // AgentSessions restarts and external tools (ClaudeCodeStatusLine).
        //
        // Consequence (by design, not a bug): while Claude Code is running, its
        // statusline keeps this cache continuously warm (< cacheMaxAge), so this
        // path nearly always returns fromCache=true → source is reported as
        // "OAuth (cached)" / "recent cache", never "fresh". Because the cached
        // payload refreshes only at the statusline's coarse cadence and at
        // whole-percent resolution, the 5h projection (the ▸ETA badge + runway
        // rate "sharpening") forms far less readily than Codex's fine-grained
        // CLI-RPC stream. This does NOT affect the runway burn itself — that no
        // longer depends on a fresh projection. See
        // docs/claude-usage-projection-freshness.md (decision: accept).
        if policy != .networkOnly, let cached = readSharedCache(tokenFingerprint: tokenFP) {
            os_log("ClaudeOAuth: serving from shared cache (age %.0fs)", log: log, type: .debug, cached.age)
            return cached.result
        }

        guard policy != .cacheOnly else { return nil }

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            os_log("ClaudeOAuth: network error: %{public}@", log: log, type: .error, error.localizedDescription)
            throw ClaudeOAuthUsageClientError.networkError(error)
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 {
                os_log("ClaudeOAuth: 401 unauthorized", log: log, type: .info)
                throw ClaudeOAuthUsageClientError.unauthorized
            }
            if Self.isAccountUnavailableResponse(statusCode: http.statusCode, body: data) {
                os_log("ClaudeOAuth: HTTP %d, account access unavailable", log: log, type: .info, http.statusCode)
                throw ClaudeOAuthUsageClientError.accountUnavailable
            }
            if http.statusCode == 403 {
                os_log("ClaudeOAuth: 403 permission/scope denied", log: log, type: .info)
                throw ClaudeOAuthUsageClientError.forbidden
            }
            if http.statusCode == 429 {
                // Clamp to minimum 5 minutes — server sometimes returns 0 which
                // is not actionable and causes rapid retry loops that extend the window.
                let retryAfter = Self.retryDelay(for: http)
                os_log("ClaudeOAuth: 429 rate limited, retry-after=%.0fs", log: log, type: .info, retryAfter)
                throw ClaudeOAuthUsageClientError.rateLimited(retryAfter: retryAfter)
            }
            guard (200..<300).contains(http.statusCode) else {
                os_log("ClaudeOAuth: HTTP %d", log: log, type: .error, http.statusCode)
                throw ClaudeOAuthUsageClientError.httpError(http.statusCode)
            }
        }

        let bodyHash = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
        // Pretty-print for diagnostics; fall back to raw string if JSONSerialization fails
        let rawBody: String
        if let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: .prettyPrinted),
           let str = String(data: pretty, encoding: .utf8) {
            rawBody = str
        } else {
            rawBody = String(data: data, encoding: .utf8) ?? "<undecodable>"
        }

        let parsed: ClaudeOAuthRawUsageResponse
        do {
            parsed = try JSONDecoder().decode(ClaudeOAuthRawUsageResponse.self, from: data)
        } catch {
            os_log("ClaudeOAuth: decode error: %{public}@", log: log, type: .error, error.localizedDescription)
            throw ClaudeOAuthUsageClientError.decodingError(error)
        }

        // Write successful response to shared cache for other consumers
        writeSharedCache(data: data, tokenFingerprint: tokenFP)

        os_log("ClaudeOAuth: fetch succeeded", log: log, type: .debug)
        return (parsed, bodyHash, rawBody, false, Date())
    }

    nonisolated static func retryDelay(for response: HTTPURLResponse, now: Date = Date()) -> TimeInterval {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return 300 }
        if let seconds = TimeInterval(value), seconds.isFinite {
            return max(seconds, 300)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return max(date.timeIntervalSince(now), 300) }
        }
        return 300
    }

    // MARK: - Shared File Cache

    private struct CachedResult {
        let result: (response: ClaudeOAuthRawUsageResponse, bodyHash: String, rawBody: String, fromCache: Bool, fetchedAt: Date)
        let age: TimeInterval
    }

    /// Stable 8-hex-char fingerprint of a token for per-account cache scoping.
    private func tokenFingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// Read from the shared cache file if it exists, is fresh, and was produced by the same account.
    private func readSharedCache(tokenFingerprint fp: String) -> CachedResult? {
        let url = Self.sharedCacheURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }

        // Check mtime freshness
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        let age = Date().timeIntervalSince(mtime)
        guard age < Self.cacheMaxAge else { return nil }

        // Verify the cache was produced by the same account.
        // Missing sidecar (e.g., written by ClaudeCodeStatusLine or older build) → cache miss.
        // Sidecar format: "{tokenFingerprint}:{contentHash}" — the content hash detects
        // partially-updated pairs (JSON and sidecar are two independent writes).
        guard let sidecar = try? String(contentsOf: Self.sharedCacheTokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let sidecarParts = sidecar.split(separator: ":", maxSplits: 1)
        guard sidecarParts.count == 2, String(sidecarParts[0]) == fp else { return nil }
        let expectedContentHash = String(sidecarParts[1])

        // Parse the cached JSON
        guard let data = try? Data(contentsOf: url) else { return nil }

        // Verify content hash to detect a stale JSON/sidecar pairing
        let actualContentHash = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        guard actualContentHash == expectedContentHash else { return nil }

        // Validate it's a real usage response (has five_hour key), not an error
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["five_hour"] != nil else { return nil }

        guard let parsed = try? JSONDecoder().decode(ClaudeOAuthRawUsageResponse.self, from: data) else { return nil }

        let bodyHash = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
        let rawBody: String
        if let pretty = try? JSONSerialization.data(withJSONObject: obj, options: .prettyPrinted),
           let str = String(data: pretty, encoding: .utf8) {
            rawBody = str
        } else {
            rawBody = String(data: data, encoding: .utf8) ?? "<undecodable>"
        }

        return CachedResult(result: (parsed, bodyHash, rawBody, true, mtime), age: age)
    }

#if DEBUG
    nonisolated static var cacheMaxAgeForTesting: TimeInterval {
        cacheMaxAge
    }

    nonisolated static func isCacheFreshForTesting(age: TimeInterval) -> Bool {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        return now.timeIntervalSince(now.addingTimeInterval(-age)) < cacheMaxAge
    }
#endif

    /// Write a successful API response to the shared cache with token fingerprint.
    /// Sidecar is written AFTER the JSON so readers that see a new sidecar are
    /// guaranteed the JSON is at least as new. Content hash in the sidecar lets
    /// readers detect the reverse race (new JSON, old sidecar).
    private func writeSharedCache(data: Data, tokenFingerprint fp: String) {
        let dir = Self.sharedCacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        try? data.write(to: Self.sharedCacheURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: Self.sharedCacheURL.path
        )
        let contentHash = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        try? "\(fp):\(contentHash)".write(to: Self.sharedCacheTokenURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: Self.sharedCacheTokenURL.path
        )
    }
}
