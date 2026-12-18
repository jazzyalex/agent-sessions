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

        var remainingPercent: Int { isExhausted ? 0 : max(0, min(100, 100 - usedPercent)) }
        var remainingFraction: Double { Double(remainingPercent) / 100.0 }
        var isFull: Bool { remainingPercent == 100 }
        var isExhausted: Bool { usedPercent >= 100 || status == "rate-limited" }

        func displayedPercent(showUsed: Bool) -> Int {
            showUsed ? 100 - remainingPercent : remainingPercent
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

    private var windows: [Meter] { [rolling, weekly, monthly].compactMap { $0 } }

    func nextReset(after now: Date) -> Date? {
        windows.compactMap { $0.futureReset(at: now) }.min()
    }

    func hasExpiredWindow(at now: Date) -> Bool {
        windows.contains { $0.showsReset && ($0.resetAt.map { $0 <= now } ?? false) }
    }

    func removingExpiredWindows(at now: Date) -> Self? {
        func current(_ meter: Meter?) -> Meter? {
            guard let meter else { return nil }
            if meter.showsReset, let reset = meter.resetAt, reset <= now { return nil }
            return meter
        }
        let snapshot = Self(observedAt: observedAt, rolling: current(rolling),
                            weekly: current(weekly), monthly: current(monthly))
        return snapshot.windows.isEmpty ? nil : snapshot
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
    case rateLimited
    case requestFailed

    var canRetry: Bool {
        switch self {
        case .timedOut, .transientRequestFailed, .rateLimited, .requestFailed:
            return true
        case .missingKey, .unauthorized, .noActivePlan, .invalidResponse:
            return false
        }
    }

    var allowsCachedQuota: Bool {
        switch self {
        case .timedOut, .transientRequestFailed, .rateLimited:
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
        case .transientRequestFailed, .rateLimited, .requestFailed: "Could not refresh OpenCode Go quota."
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
        func fromEnvironment(_ key: String, goSpecific: Bool) -> OpenCodeGoCredential? {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return OpenCodeGoCredential(token: raw, source: .environment(key), isGoSpecific: goSpecific)
        }

        if let explicit = fromEnvironment(goEnvironmentKey, goSpecific: true) { return explicit }

        let files = authFileCandidates(environment: environment, homeDirectory: homeDirectory)
            .compactMap { url in readAuthObject(from: url).map { (url, $0) } }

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

        return fromFiles(goProviderKey, goSpecific: true)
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

struct OpenCodeGoQuotaProbe: Sendable {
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
    private let environment: @Sendable () -> [String: String]
    private let homeDirectory: URL

    init(
        environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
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
            try Task.checkCancellation()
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
            case 429:
                return .failure(.rateLimited)
            case 500...599:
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

private actor OpenCodeGoCredentialReader {
    func resolve(using probe: OpenCodeGoQuotaProbe) -> OpenCodeGoCredential? {
        probe.resolveCredential()
    }
}

@MainActor
final class OpenCodeGoQuotaStore: ObservableObject {
    typealias CredentialResolver = () async -> OpenCodeGoCredential?
    typealias Fetcher = (String) async -> Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError>

    static let shared = {
        let probe = OpenCodeGoQuotaProbe()
        let reader = OpenCodeGoCredentialReader()
        return OpenCodeGoQuotaStore(resolveCredential: { await reader.resolve(using: probe) }, fetch: probe.fetch)
    }()

    static let refreshInterval: TimeInterval = 120
    static let pollInterval: Duration = .seconds(15)

    enum State: Equatable {
        case loading
        case ready(OpenCodeGoQuotaSnapshot)
        case retrying(OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError)
        case unavailable(OpenCodeGoQuotaError)

        var snapshot: OpenCodeGoQuotaSnapshot? {
            switch self {
            case .ready(let snapshot), .retrying(let snapshot, _): return snapshot
            case .loading, .unavailable: return nil
            }
        }

        func visibleSnapshot(at now: Date) -> OpenCodeGoQuotaSnapshot? {
            guard let snapshot, now.timeIntervalSince(snapshot.observedAt) < 300 else { return nil }
            return snapshot.removingExpiredWindows(at: now)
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
    @Published private(set) var credentialVerified = false

    /// Fingerprint of the credential `state` belongs to. Any snapshot in `state`
    /// was read with this credential; a different or missing credential clears it.
    private(set) var boundFingerprint: String?

    private let resolveCredential: CredentialResolver
    private let fetch: Fetcher
    private let now: () -> Date

    private var demands: Set<UUID> = []
    private var active = false
    private var polling: Task<Void, Never>?
    private var inFlight: (id: UUID, startedAt: Date, task: Task<Void, Never>)?
    private var nextRefreshAt: Date?
    private var refreshRequested = false
    private var credentialCheck: Task<Void, Never>?
    private var resetRefresh: Task<Void, Never>?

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
            cancelCredentialCheck()
            resetRefresh?.cancel()
            resetRefresh = nil
            credentialVerified = false
            refreshRequested = false
            nextRefreshAt = nil
            cancelInFlight()
            return
        }

        checkCredential { store, credential in
            let current = store.now()
            if !store.refreshRequested, credential != nil, let snapshot = store.state.snapshot,
               current.timeIntervalSince(snapshot.observedAt) < Self.refreshInterval,
               !snapshot.hasExpiredWindow(at: current) {
                store.nextRefreshAt = snapshot.observedAt.addingTimeInterval(Self.refreshInterval)
                store.scheduleReset(for: snapshot)
            } else {
                store.startRequest(with: credential)
            }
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
        let previous = boundFingerprint
        checkCredential { store, credential in
            let scheduledRefreshIsDue = store.nextRefreshAt.map { $0 <= store.now() } ?? false
            if store.refreshRequested || credential?.fingerprint != previous || scheduledRefreshIsDue {
                store.startRequest(with: credential)
            }
        }
    }

    func refresh() {
        guard active, inFlight == nil else { return }
        refreshRequested = true
        pollTick()
    }

    private func checkCredential(_ apply: @escaping (OpenCodeGoQuotaStore, OpenCodeGoCredential?) -> Void) {
        guard active, credentialCheck == nil else { return }
        let resolve = resolveCredential
        credentialCheck = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let credential = await resolve()
            guard !Task.isCancelled, let self, self.active else { return }
            self.credentialCheck = nil
            self.bindCredential(credential)
            self.credentialVerified = true
            apply(self, credential)
        }
    }

    private func startRequest(with credential: OpenCodeGoCredential?) {
        guard active, inFlight == nil else { return }
        refreshRequested = false
        guard let credential else { return }
        let requestID = UUID()
        let fingerprint = credential.fingerprint
        let fetch = self.fetch
        refreshing = true
        let task = Task { [weak self] in
            guard !Task.isCancelled, self?.active == true, self?.inFlight?.id == requestID else { return }
            let result = await fetch(credential.token)
            self?.complete(requestID: requestID, fingerprint: fingerprint, result: result)
        }
        inFlight = (requestID, now(), task)
    }

    /// Clears everything read so far, e.g. when tracking is turned off.
    func reset() {
        cancelCredentialCheck()
        resetRefresh?.cancel()
        resetRefresh = nil
        credentialVerified = false
        cancelInFlight()
        boundFingerprint = nil
        refreshRequested = false
        state = .loading
        nextRefreshAt = nil
    }

    private func complete(requestID: UUID,
                          fingerprint: String,
                          result: Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError>) {
        guard active, inFlight?.id == requestID else { return }
        cancelCredentialCheck()
        checkCredential { store, credential in
            guard let request = store.inFlight, request.id == requestID else {
                store.startRequest(with: credential)
                return
            }
            store.inFlight = nil
            store.refreshing = false
            guard credential?.fingerprint == fingerprint else { return }

            let current = store.now()
            func crossedReset(in snapshot: OpenCodeGoQuotaSnapshot?) -> Bool {
                snapshot?.nextReset(after: request.startedAt).map { $0 <= current } ?? false
            }
            let crossedKnownReset = crossedReset(in: store.state.snapshot)
            switch result {
            case .success(let snapshot):
                store.state = .ready(snapshot)
                store.nextRefreshAt = current.addingTimeInterval(Self.refreshInterval)
                store.scheduleReset(for: snapshot)
                // A pre-reset request can finish just after the boundary with
                // a reading for the old window. Give the boundary its own
                // refresh once, even when the first request occupied the slot.
                if (crossedKnownReset || crossedReset(in: snapshot)), snapshot.hasExpiredWindow(at: current) {
                    store.startRequest(with: credential)
                }
            case .failure(let error):
                store.state = store.state.afterFailure(error, at: current)
                store.nextRefreshAt = error.canRetry ? current.addingTimeInterval(Self.refreshInterval) : nil
                store.scheduleReset(for: store.state.snapshot)
                if crossedKnownReset, error.canRetry, error != .rateLimited {
                    store.startRequest(with: credential)
                }
            }
        }
    }

    private func scheduleReset(for snapshot: OpenCodeGoQuotaSnapshot?) {
        resetRefresh?.cancel()
        resetRefresh = nil
        guard let resetAt = snapshot?.nextReset(after: now()) else { return }
        resetRefresh = Task { [weak self] in
            guard let delay = self.map({ resetAt.timeIntervalSince($0.now()) }) else { return }
            try? await Task.sleep(for: .seconds(max(0, delay)))
            guard !Task.isCancelled, let self, self.active else { return }
            self.objectWillChange.send()
            // Invalidate the displayed window immediately, even if the
            // boundary refresh has to wait for credential lookup or transport.
            self.nextRefreshAt = self.now()
            self.pollTick()
            self.scheduleReset(for: snapshot)
        }
    }

    private func cancelCredentialCheck() {
        credentialCheck?.cancel()
        credentialCheck = nil
    }

    private func bindCredential(_ credential: OpenCodeGoCredential?) {
        let fingerprint = credential?.fingerprint
        guard fingerprint != boundFingerprint || (credential == nil && state != .unavailable(.missingKey)) else { return }
        cancelInFlight()
        resetRefresh?.cancel()
        resetRefresh = nil
        boundFingerprint = fingerprint
        nextRefreshAt = nil
        state = credential == nil ? .unavailable(.missingKey) : .loading
    }

    private func cancelInFlight() {
        inFlight?.task.cancel()
        inFlight = nil
        refreshing = false
    }
}
