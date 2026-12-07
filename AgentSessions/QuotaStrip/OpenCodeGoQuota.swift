import Combine
import Foundation

struct OpenCodeGoQuotaSnapshot: Equatable, Sendable {
    struct Meter: Equatable, Sendable {
        enum Window: String, Sendable {
            case rolling
            case weekly
            case monthly
        }

        let window: Window
        let status: String
        let usedPercent: Int
        let resetAt: Date?

        var remainingPercent: Int { max(0, min(100, 100 - usedPercent)) }
        var remainingFraction: Double { Double(remainingPercent) / 100.0 }
        var isFull: Bool { usedPercent <= 0 }
        var isExhausted: Bool { usedPercent >= 100 || status == "rate-limited" }

        func displayedPercent(showUsed: Bool) -> Int {
            showUsed ? max(0, min(100, usedPercent)) : remainingPercent
        }

        func compactPercentLabel(showUsed: Bool) -> String {
            "\(displayedPercent(showUsed: showUsed))%"
        }

        /// Before the 5-hour rolling window starts, OpenCode reports a rolling
        /// timestamp five hours ahead, so hide it while the window is untouched.
        var showsReset: Bool { window != .rolling || !isFull }

        func futureReset(at now: Date) -> Date? {
            guard showsReset, let resetAt, resetAt > now else { return nil }
            return resetAt
        }
    }

    let observedAt: Date
    let rolling: Meter?
    let weekly: Meter?
    let monthly: Meter?

    func meter(for window: Meter.Window) -> Meter? {
        switch window {
        case .rolling: return rolling
        case .weekly: return weekly
        case .monthly: return monthly
        }
    }

    static func decode(_ data: Data, observedAt: Date) throws -> Self {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let iso = ISO8601DateFormatter()
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        func parseMeter(_ raw: Payload.RawMeter?, window: Meter.Window) throws -> Meter? {
            guard let raw else { return nil }
            guard (0...100).contains(raw.percent) else {
                throw OpenCodeGoQuotaError.invalidResponse
            }
            let status = raw.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !status.isEmpty else { throw OpenCodeGoQuotaError.invalidResponse }
            let candidate = raw.resetsAt.flatMap { iso.date(from: $0) ?? fractionalISO.date(from: $0) }
            let resetAt = candidate.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            return Meter(window: window, status: status, usedPercent: raw.percent, resetAt: resetAt)
        }

        let rolling = try parseMeter(payload.usage.rolling, window: .rolling)
        let weekly = try parseMeter(payload.usage.weekly, window: .weekly)
        let monthly = try parseMeter(payload.usage.monthly, window: .monthly)
        guard rolling != nil || weekly != nil || monthly != nil else {
            throw OpenCodeGoQuotaError.invalidResponse
        }
        return Self(observedAt: observedAt, rolling: rolling, weekly: weekly, monthly: monthly)
    }

    private struct Payload: Decodable {
        struct RawMeter: Decodable {
            let status: String
            let percent: Int
            let resetsAt: String?
        }

        struct Usage: Decodable {
            let rolling: RawMeter?
            let weekly: RawMeter?
            let monthly: RawMeter?
        }

        let usage: Usage
    }
}

enum OpenCodeGoQuotaError: Error, Equatable, Sendable {
    case missingKey
    case unauthorized
    case noActivePlan
    case timedOut
    case invalidResponse
    case transientRequestFailed
    case requestFailed

    var canRetry: Bool {
        switch self {
        case .timedOut, .transientRequestFailed, .requestFailed:
            return true
        case .missingKey, .unauthorized, .noActivePlan, .invalidResponse:
            return false
        }
    }

    var allowsCachedQuota: Bool {
        switch self {
        case .timedOut, .transientRequestFailed:
            return true
        default:
            return false
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .missingKey: "Sign in to OpenCode Go to read usage."
        case .unauthorized: "OpenCode Go API key is invalid or expired."
        case .noActivePlan: "No active OpenCode Go subscription for this API key."
        case .timedOut: "OpenCode Go quota request timed out."
        case .invalidResponse: "OpenCode Go returned unreadable quota data."
        case .transientRequestFailed, .requestFailed: "Could not refresh OpenCode Go quota."
        }
    }
}

enum OpenCodeGoAuthResolver {
    static func resolveToken(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        for key in ["OPENCODE_GO_API_KEY", "OPENCODE_API_KEY"] {
            if let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
        }

        let dataHome: URL
        if let xdgData = environment["XDG_DATA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !xdgData.isEmpty {
            dataHome = URL(fileURLWithPath: xdgData, isDirectory: true)
        } else {
            dataHome = homeDirectory.appendingPathComponent(".local/share", isDirectory: true)
        }

        let configHome: URL
        if let xdgConfig = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !xdgConfig.isEmpty {
            configHome = URL(fileURLWithPath: xdgConfig, isDirectory: true)
        } else {
            configHome = homeDirectory.appendingPathComponent(".config", isDirectory: true)
        }

        let candidates = [
            dataHome.appendingPathComponent("opencode/auth.json"),
            configHome.appendingPathComponent("opencode/auth.json"),
            homeDirectory.appendingPathComponent(".opencode/auth.json")
        ]

        for url in candidates {
            if let token = readToken(from: url) {
                return token
            }
        }
        return nil
    }

    static func readToken(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        for providerKey in ["opencode-go", "opencode"] {
            guard let entry = object[providerKey] else { continue }
            if let raw = entry as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let dict = entry as? [String: Any] {
                for field in ["key", "token", "apiKey", "access"] {
                    if let raw = dict[field] as? String {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                }
            }
        }
        return nil
    }
}

enum OpenCodeGoQuotaProbe {
    static let endpoint = URL(string: "https://opencode.ai/inference/go/v1/usage")!

    static func fetch(
        token: String? = nil,
        session: URLSession = .shared
    ) async -> Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError> {
        let resolved = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeToken = (resolved?.isEmpty == false ? resolved : nil) ?? OpenCodeGoAuthResolver.resolveToken()
        guard let activeToken else {
            return .failure(.missingKey)
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.invalidResponse)
            }
            switch http.statusCode {
            case 200:
                guard let snapshot = try? OpenCodeGoQuotaSnapshot.decode(data, observedAt: Date()) else {
                    return .failure(.invalidResponse)
                }
                return .success(snapshot)
            case 401:
                return .failure(.unauthorized)
            case 403:
                return .failure(.noActivePlan)
            case 429, 500...599:
                return .failure(.transientRequestFailed)
            default:
                return .failure(.requestFailed)
            }
        } catch let urlError as URLError {
            if urlError.code == .timedOut {
                return .failure(.timedOut)
            }
            return .failure(.transientRequestFailed)
        } catch {
            return .failure(.requestFailed)
        }
    }
}

@MainActor
final class OpenCodeGoQuotaStore: ObservableObject {
    static let shared = OpenCodeGoQuotaStore()

    enum State: Equatable {
        case loading
        case ready(OpenCodeGoQuotaSnapshot)
        case retrying(OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError)
        case unavailable(OpenCodeGoQuotaError)

        func visibleSnapshot(at now: Date) -> OpenCodeGoQuotaSnapshot? {
            switch self {
            case .ready(let snapshot), .retrying(let snapshot, _):
                return now.timeIntervalSince(snapshot.observedAt) < 300 ? snapshot : nil
            case .loading, .unavailable:
                return nil
            }
        }

        func afterFailure(_ error: OpenCodeGoQuotaError, at now: Date) -> Self {
            if error.allowsCachedQuota, let snapshot = visibleSnapshot(at: now) {
                return .retrying(snapshot, error)
            }
            return .unavailable(error)
        }
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var refreshing = false

    private var demands: Set<UUID> = []
    private var active = false
    private var generation = 0
    private var polling: Task<Void, Never>?
    private var inFlight: Task<Void, Never>?
    private var nextRefreshAt: Date?

    private init() {}

    func setDemand(_ surface: UUID, enabled: Bool) {
        if enabled {
            demands.insert(surface)
        } else {
            demands.remove(surface)
        }
        let nextActive = !demands.isEmpty
        guard nextActive != active else { return }

        active = nextActive
        generation += 1
        polling?.cancel()
        polling = nil
        guard nextActive else {
            nextRefreshAt = nil
            return
        }

        let now = Date()
        if let snapshot = state.visibleSnapshot(at: now), now.timeIntervalSince(snapshot.observedAt) < 120 {
            nextRefreshAt = snapshot.observedAt.addingTimeInterval(120)
        } else {
            if state.visibleSnapshot(at: now) == nil {
                state = .loading
            }
            nextRefreshAt = nil
            refresh()
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                if let nextRefreshAt = self.nextRefreshAt, nextRefreshAt <= Date() {
                    self.refresh()
                }
            }
        }
    }

    func refresh() {
        guard active, inFlight == nil else { return }
        let requestedGeneration = generation
        refreshing = true
        inFlight = Task {
            let result = await OpenCodeGoQuotaProbe.fetch()
            inFlight = nil
            refreshing = false
            guard requestedGeneration == generation else {
                refresh()
                return
            }

            let now = Date()
            switch result {
            case .success(let snapshot):
                state = .ready(snapshot)
                nextRefreshAt = now.addingTimeInterval(120)
            case .failure(let error):
                state = state.afterFailure(error, at: now)
                nextRefreshAt = error.canRetry ? now.addingTimeInterval(120) : nil
            }
        }
    }
}
