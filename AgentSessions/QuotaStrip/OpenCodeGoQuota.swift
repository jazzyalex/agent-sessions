import Combine
import CryptoKit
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

/// A resolved OpenCode API key and where it came from. `fingerprint` identifies the
/// credential without keeping a second copy of the key around for comparisons.
struct OpenCodeGoCredential: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case environment(String)
        case authFile(URL, providerKey: String)
    }

    let token: String
    let source: Source
    /// True for `OPENCODE_GO_API_KEY` and the `opencode-go` auth entry.
    let isGoSpecific: Bool

    var fingerprint: String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum OpenCodeGoAuthResolver {
    static let goEnvironmentKey = "OPENCODE_GO_API_KEY"
    static let genericEnvironmentKey = "OPENCODE_API_KEY"
    static let goProviderKey = "opencode-go"
    static let genericProviderKey = "opencode"

    /// Explicit Go credentials win over generic ones across every source:
    /// `OPENCODE_GO_API_KEY`, then an `opencode-go` entry in any auth.json, then
    /// `OPENCODE_API_KEY`, then an `opencode` entry in any auth.json.
    static func resolveCredential(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> OpenCodeGoCredential? {
        let files = authFileCandidates(environment: environment, homeDirectory: homeDirectory)
            .compactMap { url in readAuthObject(from: url).map { (url, $0) } }

        func fromEnvironment(_ key: String, goSpecific: Bool) -> OpenCodeGoCredential? {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return OpenCodeGoCredential(token: raw, source: .environment(key), isGoSpecific: goSpecific)
        }

        func fromFiles(_ providerKey: String, goSpecific: Bool) -> OpenCodeGoCredential? {
            for (url, object) in files {
                if let token = apiKey(in: object[providerKey]) {
                    return OpenCodeGoCredential(token: token,
                                                source: .authFile(url, providerKey: providerKey),
                                                isGoSpecific: goSpecific)
                }
            }
            return nil
        }

        return fromEnvironment(goEnvironmentKey, goSpecific: true)
            ?? fromFiles(goProviderKey, goSpecific: true)
            ?? fromEnvironment(genericEnvironmentKey, goSpecific: false)
            ?? fromFiles(genericProviderKey, goSpecific: false)
    }

    static func resolveToken(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        resolveCredential(environment: environment, homeDirectory: homeDirectory)?.token
    }

    static func authFileCandidates(environment: [String: String], homeDirectory: URL) -> [URL] {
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

        return [
            dataHome.appendingPathComponent("opencode/auth.json"),
            configHome.appendingPathComponent("opencode/auth.json"),
            homeDirectory.appendingPathComponent(".opencode/auth.json")
        ]
    }

    private static func readAuthObject(from url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Only OpenCode's `api` credential type carries a key the usage endpoint accepts.
    /// OAuth (`access`/`refresh`), `wellknown`, untyped, and bare-string entries are ignored.
    static func apiKey(in entry: Any?) -> String? {
        guard let dict = entry as? [String: Any],
              (dict["type"] as? String) == "api",
              let raw = dict["key"] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct OpenCodeGoQuotaProbe {
    static let productionEndpoint = URL(string: "https://opencode.ai/inference/go/v1/usage")!

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private let endpoint: URL?
    private let environment: () -> [String: String]
    private let homeDirectory: URL

    init(
        environment: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.endpoint = Self.endpoint(environment: environment())
    }

    private static func endpoint(environment: [String: String]) -> URL? {
        #if DEBUG
        // UI fixtures can use http://127.0.0.1:<port>/usage with a separate test token.
        if let raw = environment["AS_TEST_OPENCODE_GO_USAGE_URL"] {
            guard let url = URL(string: raw), url.scheme == "http",
                  url.host == "127.0.0.1" || url.host == "localhost",
                  url.user == nil, url.password == nil else { return nil }
            return url
        }
        #endif
        return productionEndpoint
    }

    private var fixtureCredential: OpenCodeGoCredential? {
        let key = "AS_TEST_OPENCODE_GO_USAGE_TOKEN"
        guard let token = environment()[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return OpenCodeGoCredential(token: token, source: .environment(key), isGoSpecific: true)
    }

    func resolveCredential() -> OpenCodeGoCredential? {
        guard let endpoint else { return nil }
        if endpoint != Self.productionEndpoint { return fixtureCredential }
        return OpenCodeGoAuthResolver.resolveCredential(environment: environment(), homeDirectory: homeDirectory)
    }

    func request(token: String) -> URLRequest? {
        let activeToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint, !activeToken.isEmpty,
              endpoint == Self.productionEndpoint || activeToken == fixtureCredential?.token else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func fetch(token: String) async -> Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError> {
        guard let request = request(token: token) else { return .failure(.missingKey) }
        do {
            let (data, response) = try await Self.session.data(for: request)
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
    typealias CredentialResolver = () -> OpenCodeGoCredential?
    typealias Fetcher = (String) async -> Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError>

    static let shared = {
        let probe = OpenCodeGoQuotaProbe()
        return OpenCodeGoQuotaStore(resolveCredential: probe.resolveCredential, fetch: probe.fetch)
    }()

    static let refreshInterval: TimeInterval = 120
    static let pollInterval: Duration = .seconds(15)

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

    /// Fingerprint of the credential `state` belongs to. Any snapshot in `state`
    /// was read with this credential; a different or missing credential clears it.
    private(set) var boundFingerprint: String?

    private let resolveCredential: CredentialResolver
    private let fetch: Fetcher
    private let now: () -> Date

    private var demands: Set<UUID> = []
    private var active = false
    private var polling: Task<Void, Never>?
    private var inFlight: (id: UUID, task: Task<Void, Never>)?
    private var nextRefreshAt: Date?

    init(
        resolveCredential: @escaping CredentialResolver,
        fetch: @escaping Fetcher,
        now: @escaping () -> Date = Date.init
    ) {
        self.resolveCredential = resolveCredential
        self.fetch = fetch
        self.now = now
    }

    var isRequestInFlight: Bool { inFlight != nil }

    func setDemand(_ surface: UUID, enabled: Bool) {
        if enabled {
            demands.insert(surface)
        } else {
            demands.remove(surface)
        }
        let nextActive = !demands.isEmpty
        guard nextActive != active else { return }

        active = nextActive
        polling?.cancel()
        polling = nil
        guard nextActive else {
            nextRefreshAt = nil
            cancelInFlight()
            return
        }

        let credential = bindCredential()
        let current = now()
        if credential != nil,
           let snapshot = state.visibleSnapshot(at: current),
           current.timeIntervalSince(snapshot.observedAt) < Self.refreshInterval {
            nextRefreshAt = snapshot.observedAt.addingTimeInterval(Self.refreshInterval)
        } else {
            if credential != nil, state.visibleSnapshot(at: current) == nil {
                state = .loading
            }
            nextRefreshAt = nil
            refresh()
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled, let self else { return }
                self.pollTick()
            }
        }
    }

    /// One polling step: pick up a changed or removed key right away, otherwise
    /// refresh once the cached reading is due.
    func pollTick() {
        guard active else { return }
        let previous = boundFingerprint
        let credential = bindCredential()
        if credential?.fingerprint != previous {
            refresh()
        } else if let nextRefreshAt, nextRefreshAt <= now() {
            refresh()
        }
    }

    func refresh() {
        guard active, inFlight == nil else { return }
        guard let credential = bindCredential() else {
            // Keep checking so a key added later is picked up.
            nextRefreshAt = now().addingTimeInterval(Self.refreshInterval)
            return
        }

        let requestID = UUID()
        let fingerprint = credential.fingerprint
        let fetch = self.fetch
        refreshing = true
        let task = Task { [weak self] in
            let result = await fetch(credential.token)
            self?.complete(requestID: requestID, fingerprint: fingerprint, result: result)
        }
        inFlight = (requestID, task)
    }

    /// Clears everything read so far, e.g. when tracking is turned off.
    func reset() {
        cancelInFlight()
        boundFingerprint = nil
        state = .loading
        nextRefreshAt = nil
    }

    private func complete(requestID: UUID,
                          fingerprint: String,
                          result: Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError>) {
        // Only the request this store is still waiting for may change state.
        guard inFlight?.id == requestID else { return }
        inFlight = nil
        refreshing = false
        guard active else { return }
        guard bindCredential()?.fingerprint == fingerprint else {
            refresh()
            return
        }

        let current = now()
        switch result {
        case .success(let snapshot):
            state = .ready(snapshot)
            nextRefreshAt = current.addingTimeInterval(Self.refreshInterval)
        case .failure(let error):
            state = state.afterFailure(error, at: current)
            nextRefreshAt = error.canRetry ? current.addingTimeInterval(Self.refreshInterval) : nil
        }
    }

    /// Resolves the current credential and drops any state read with a different one.
    @discardableResult
    private func bindCredential() -> OpenCodeGoCredential? {
        let credential = resolveCredential()
        let fingerprint = credential?.fingerprint
        guard fingerprint != boundFingerprint || (credential == nil && state != .unavailable(.missingKey)) else {
            return credential
        }
        cancelInFlight()
        boundFingerprint = fingerprint
        nextRefreshAt = nil
        state = credential == nil ? .unavailable(.missingKey) : .loading
        return credential
    }

    private func cancelInFlight() {
        inFlight?.task.cancel()
        inFlight = nil
        refreshing = false
    }
}
