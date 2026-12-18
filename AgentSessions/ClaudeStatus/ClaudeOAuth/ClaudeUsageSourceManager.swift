import CryptoKit
import Foundation
import os.log

private let log = OSLog(subsystem: "com.triada.AgentSessions", category: "ClaudeOAuth")

// MARK: - Source Manager
//
// Orchestrates Claude usage data collection across OAuth, Web API, and tmux paths.
//
// auto mode (Web API disabled, default):
//   - Primary: OAuth endpoint (60s cadence)
//   - 1 failure  → health = degraded
//   - 2 failures → serve last cached OAuth snapshot if <10min old
//   - 3 failures → activate tmux fallback; OAuth retries when credentials change
//   - When OAuth recovers → switch back automatically
//
// auto mode (Web API enabled via claudeWebApiEnabled pref):
//   OAuth → [credential-gated retry] → Web API → [3 web failures] → tmux
//
// oauthOnly: OAuth only, no web or tmux fallback
// tmuxOnly:  Existing ClaudeStatusService behavior, no OAuth
// webOnly:   claude.ai Web API only, no OAuth or tmux
//
// Credential gating replaces blind time-based backoff after the cold-start
// window. The credential watcher polls every 30s and retries OAuth only when
// the Keychain mtime or .credentials.json hash changes.

actor ClaudeUsageSourceManager {
    typealias SnapshotHandler = @Sendable (ClaudeLimitSnapshot) -> Void
    typealias AvailabilityHandler = @Sendable (ClaudeServiceAvailability) -> Void
    typealias RefreshScheduler = @Sendable (TimeInterval, @escaping @Sendable () async -> Void) -> Task<Void, Never>?

    nonisolated static func scheduleRefresh(delay: TimeInterval,
                                            operation: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        Task {
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    enum OAuthRetryPlan: Equatable {
        case coldStart(delay: TimeInterval)
        case timed(delay: TimeInterval)
        case credentialWatch
    }

    /// Process-local transport state survives replacement of the source manager.
    final class OAuthRetryState: @unchecked Sendable {
        private let lock = NSLock()
        private var owner: UUID?
        private var readOwner: UUID?
        private var rejected: Set<String> = []
        private var deadline: Date?

        func claim() -> UUID {
            lock.withLock {
                let id = UUID()
                owner = id
                return id
            }
        }

        func retire(_ id: UUID) {
            lock.withLock { if owner == id { owner = nil } }
        }

        func owns(_ id: UUID) -> Bool { lock.withLock { owner == id } }
        func hasRejection(_ hash: String) -> Bool { lock.withLock { rejected.contains(hash) } }
        var retryDeadline: Date? { lock.withLock { deadline } }

        func beginRead(owner id: UUID) -> Bool {
            lock.withLock {
                guard owner == id, readOwner == nil, (deadline ?? .distantPast) <= Date() else { return false }
                readOwner = id
                return true
            }
        }

        func finishRead(owner id: UUID, rejectedHash: String? = nil, rateLimitUntil: Date? = nil) {
            lock.withLock {
                guard readOwner == id else { return }
                if let rejectedHash { rejected.insert(rejectedHash) }
                if let rateLimitUntil { deadline = max(deadline ?? rateLimitUntil, rateLimitUntil) }
                readOwner = nil
            }
        }

        func accept(_ hash: String, owner id: UUID) {
            lock.withLock {
                guard owner == id else { return }
                rejected.remove(hash)
                deadline = nil
            }
        }

    }

    // MARK: - Thresholds

    private static let refreshInterval: TimeInterval = 60             // 60 seconds (OAuth + Web)
    private static let cacheStaleThreshold: TimeInterval = 10 * 60    // 10 minutes
    private static let cacheHardExpire: TimeInterval = 30 * 60        // 30 minutes
    private static let credentialWatchInterval: TimeInterval = 30     // 30s watch poll
    private static let visibleFailureRetryInterval: TimeInterval = 3 * 60
    // Fast retries during cold start (first 90s) to close the blank-screen gap.
    private static let coldStartWindow: TimeInterval = 90
    private static let coldStartRetryDelays: [TimeInterval] = [10, 30]
    // Authoritative CLI-status re-probe throttle on the SUCCESS path: at most
    // one `claude auth status` subprocess per this interval. Kept deliberately
    // long (15 min) to minimize auth-endpoint traffic — the failure path already
    // detects a genuinely-unusable token promptly; this success-path probe only
    // adds the "CLI signed out but the cached token still fetches" proactive
    // warning, which does not need to be fast. A live logout is surfaced within
    // one poll of the next re-probe (≤15 min late). The probe never false-fires,
    // so trusting a `.signedOut` from it immediately (no debounce) is safe.
    private static let cliStatusReprobeInterval: TimeInterval = 15 * 60

#if DEBUG
    nonisolated static var refreshIntervalForTesting: TimeInterval {
        refreshInterval
    }
#endif

    // MARK: - State

    private var mode: ClaudeUsageMode = .auto
    private var snapshotHandler: SnapshotHandler?
    private var availabilityHandler: AvailabilityHandler?

    private let tokenResolver: ClaudeOAuthTokenResolver
    private let oauth: OAuthOperations

    struct OAuthOperations {
        let resolve: @Sendable () async -> ClaudeOAuthTokenResolver.ResolvedToken?
        let invalidate: @Sendable () async -> Void
        let fetch: @Sendable (String, ClaudeOAuthUsageClient.FetchPolicy) async throws -> ClaudeOAuthUsageClient.Reading?
        let refreshCredential: @Sendable () async -> ClaudeDelegatedTokenRefresh.RefreshResult
        let probeCLI: @Sendable () async -> CLIAuthStatus
        let tokenEvidence: (@Sendable () async -> KeychainRead)?
    }
    private let store: ClaudeUsageSnapshotStore
    private var tmuxAdapter: ClaudeTmuxUsageFallbackAdapter?

    /// Current auth verdict for this provider. Fed by ClaudeUsageModel/Task 9;
    /// gates the tmux fallback so a signed-out account never spawns a hanging probe.
    private var currentAuthState: UsageAuthState = .unknown

    /// Throttle for the success-path authoritative status probe. Holds the last
    /// `CLIAuthStatus` and when it was taken; re-probed at most every
    /// `cliStatusReprobeInterval`. `nil` until the first success-path probe, in
    /// which case the throttle returns `.unknown` (→ `.ok`, never alarming).
    private var cliStatusCache: (status: CLIAuthStatus, at: Date)?

    /// Monotonic generation for auth-verdict computations (I2). Incremented at the
    /// START of each verdict computation (OAuth success path + `classifyAndPublishAuthState`).
    /// A reentrant older Task that suspended across an `await` compares its captured
    /// generation against this and drops its now-stale `currentAuthState` write when a
    /// newer computation has since started — otherwise concurrent `performOAuthFetch`
    /// invocations (refreshNow, credential watcher, delegated refresh, scheduled loop)
    /// could clobber a newer verdict with a stale one.
    private var authGeneration: UInt64 = 0

    private func nextAuthGeneration() -> UInt64 {
        authGeneration &+= 1
        return authGeneration
    }

    /// Single long-lived classifier instance — it is STATEFUL (debounces the
    /// `signedOut` verdict across polls), so it must never be re-created per call.
    private let authClassifier = ClaudeAuthClassifier()

    /// The tmux `/usage` probe hangs on a login screen when the account is signed
    /// out, the CLI is absent, or the credentials are expired (which triggers a
    /// CLI re-auth prompt that hangs exactly like signed-out), so it must never
    /// run in those states.
    static func shouldSuppressTmuxFallback(_ state: UsageAuthState) -> Bool {
        state == .signedOut || state == .cliNotInstalled || state == .expired || state == .accountUnavailable
    }

    static func shouldPublishSuppressedTmuxAuth(_ state: UsageAuthState,
                                                lastPublished: UsageAuthState?) -> Bool {
        state != .accountUnavailable || lastPublished == .accountUnavailable
    }

    static func transientFailureEndsAccountEpisode(currentState: UsageAuthState,
                                                    hasEpisodeStart: Bool) -> Bool {
        currentState == .accountUnavailable || hasEpisodeStart
    }

    /// Reentrancy guard (I2): a verdict computation may commit its `currentAuthState`
    /// write / availability emit only if no NEWER computation started while it was
    /// suspended across an `await`. `authGeneration` is monotonic, so the captured
    /// generation matches the current one iff this is still the latest computation.
    static func verdictIsCurrent(captured: UInt64, current: UInt64) -> Bool {
        captured == current
    }

    /// Pure routing for the failure-path fast verdict: a verified 401 while ANY
    /// token (keychain / creds-file / env) is still present is `.expired`. Env-token
    /// inclusion prevents an expired env-token 401 from silently falling through to
    /// `.ok` (the resolver's source #1 is the env token).
    static func hasAnyToken(keychainFound: Bool, credsFilePresentToken: Bool, envTokenPresent: Bool) -> Bool {
        keychainFound || credsFilePresentToken || envTokenPresent
    }

    /// Pure success-path advisory. A healthy OAuth fetch PROVES the account works,
    /// so the published verdict is ALWAYS `.ok` and runway stays visible. A CLI
    /// that reports signed-out is only a NON-URGENT heads-up — the app's saved
    /// token still fetches — so it surfaces as a gentle caption (returned here),
    /// never an alarming banner that would HIDE working runway. This is the
    /// root-cause fix for "CLI logout blanks the runway": the old `successPathState`
    /// overrode a healthy fetch to alarming `.signedOut`, and the HUD limits bar
    /// replaces the meters on ANY alarming verdict.
    static func successAdvisory(cli: CLIAuthStatus) -> String? {
        cli == .signedOut ? cliSignedOutAdvisory : nil
    }

    /// Pure throttle predicate: re-probe when never probed (`nil`) or when the
    /// last probe is at least `interval` old; otherwise reuse the cached value.
    static func shouldReprobe(lastAt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAt else { return true }
        return now.timeIntervalSince(lastAt) >= interval
    }

    /// How long to wait between delegated CLI token-refresh attempts while OAuth
    /// keeps returning 401. Long enough not to hammer `claude auth status` on
    /// every 3-minute retry, short enough that a wedged expired token recovers on
    /// its own well before a user would relaunch.
    static let delegatedRefreshRetryInterval: TimeInterval = 10 * 60

    /// Pure predicate governing delegated CLI token refresh. Same shape as
    /// `shouldReprobe`, deliberately: the fix for the relaunch-only wedge is to
    /// make this a THROTTLE, not a one-shot latch — after `interval`, a token
    /// still 401ing re-attempts the refresh instead of giving up until relaunch.
    static func shouldAttemptDelegatedRefresh(lastAt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAt else { return true }
        return now.timeIntervalSince(lastAt) >= interval
    }

    /// True while we're still inside the post-launch cold-start window. A
    /// transient OAuth miss during this window (e.g. the Keychain `security`
    /// read racing app launch, or a single network hiccup) must retry the —
    /// verified-working — OAuth path rather than immediately spawn the tmux
    /// `/usage` CLI probe, which launches an interactive `claude` that can pop a
    /// browser OAuth login even for a signed-in account. Outside this window a
    /// persistent failure still activates the fallback as a genuine last resort.
    static func isWithinColdStartWindow(startedAt: Date?, now: Date) -> Bool {
        guard let startedAt else { return false }
        return now.timeIntervalSince(startedAt) < coldStartWindow
    }

    // MARK: - Cause-aware degradation (P2)

    /// Escalation threshold for publishing `.expired`. The first verified
    /// 401-with-token starts the clock; a later verified 401 at/after this
    /// threshold escalates to the loud banner. The *internal* `currentAuthState`
    /// still flips to `.expired` immediately (see `classifyAndPublishAuthState`)
    /// so `shouldSuppressTmuxFallback` keeps blocking the login-screen hang —
    /// only the *published* banner is debounced. Owner-tunable. 90s keeps a brief
    /// blip from crying "expired" while still surfacing the actionable fix fast,
    /// rather than leaving the user in a multi-minute "reconnecting…" limbo.
    private static let expiredEscalationThreshold: TimeInterval = 90
    /// A persistent 402/403 gets 90 seconds to clear before the actionable
    /// account-state row and one-shot notification replace the retry caption.
    static let accountUnavailableEscalationThreshold: TimeInterval = 90

    /// Calm captions for non-alarming failures — shown in `.secondary` on the
    /// strip without raising the banner or firing a notification.
    static let transientUnavailableReason = "Claude usage temporarily unavailable — retrying"
    static let accountUnavailableCheckingReason = "Claude account access unavailable — checking"
    static let rateLimitedReason = "Rate limited — retrying shortly"
    /// Gentle, non-alarming caption for a signed-out CLI while the app's saved
    /// token still fetches — a heads-up, not a runway-hiding banner (P5).
    static let cliSignedOutAdvisory = "Claude CLI signed out — usage via the app's saved token"
    /// Cause-aware Web API captions. Each failure world needs a DIFFERENT user
    /// action, so they must never collapse into a silent "no session cookie".
    /// On macOS 14/15 Safari no longer exposes the live claude.ai `sessionKey` to
    /// apps (it moved to a store we can't read), so the durable path is a
    /// user-pasted cookie — the "no session" caption points there, not to Safari.
    static let webNeedsFullDiskAccessReason = "Web API needs Full Disk Access to read Safari's claude.ai session"
    static let webNoSafariSessionReason = "No claude.ai session — paste your session cookie in Settings, or use the Claude CLI"
    static let webSessionExpiredReason = "claude.ai session expired — paste a fresh session cookie in Settings"

    /// Pure escalation predicate: escalate `.expired` to the banner only once a
    /// verified 401 has persisted from `first401At` to at least `threshold` later.
    /// No first 401 (`nil`) → never escalate.
    static func shouldEscalateExpired(first401At: Date?, now: Date, threshold: TimeInterval) -> Bool {
        guard let first401At else { return false }
        return now.timeIntervalSince(first401At) >= threshold
    }

    /// Pure publication routing for the verified-401-with-token branch.
    /// Pre-escalation: publish NO auth change (`nil` leaves the banner as-is) plus
    /// the calm transient caption. Post-escalation: publish `.expired`, no caption
    /// (the banner speaks for itself).
    static func expiredPublication(escalated: Bool) -> (authState: UsageAuthState?, reason: String?) {
        escalated ? (.expired, nil) : (nil, transientUnavailableReason)
    }

    static func accountUnavailablePublication(escalated: Bool) -> (authState: UsageAuthState?, reason: String?) {
        escalated ? (.accountUnavailable, nil) : (nil, accountUnavailableCheckingReason)
    }

    /// Idle-aware routing for the verified-401-with-token branch (2026-07-12).
    /// A CLI that still reports signed-in while the SAME token keeps 401ing is a
    /// routine inactivity lapse — nothing refreshes the access token between
    /// sessions (delegated `claude auth status` doesn't, Desktop's own store is
    /// separate) — so publish the calm `.idle` verdict instead of the alarming
    /// expired banner. `freshTokenStill401s` (an externally refreshed token that
    /// is STILL rejected) or a CLI that stops answering signed-in is genuinely
    /// broken and falls back to the debounced expired path.
    static func expired401Publication(cli: CLIAuthStatus,
                                      freshTokenStill401s: Bool,
                                      escalated: Bool) -> (authState: UsageAuthState?, reason: String?) {
        if cli == .signedIn && !freshTokenStill401s { return (.idle, nil) }
        return expiredPublication(escalated: escalated)
    }

    /// Pure remap for `emitAuthAvailability`: while the published verdict is the
    /// calm `.idle`, a suppressed-fallback dead end (tmux/web can't serve an
    /// expired token — the same lapsed-idle token) must re-emit idle, never
    /// escalate it back to the alarming banner.
    static func effectiveEmitState(_ state: UsageAuthState,
                                   lastPublished: UsageAuthState?) -> UsageAuthState {
        (state == .expired && lastPublished == .idle) ? .idle : state
    }

    /// Short non-reversible fingerprint of an access token, kept only to detect
    /// "a DIFFERENT token also 401s" across polls. Never logged, never persisted.
    static func tokenFingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// One-shot fast path for the stale-cached-token 401 race: the resolver's
    /// ~10-min token cache can hand `performOAuthFetch` a copy the CLI has since
    /// refreshed in the Keychain. If a *different* token is available after
    /// invalidating the cache, retry immediately instead of credential-gating on
    /// a token that is already obsolete. `alreadyRetriedHash` caps this at one
    /// immediate retry per fresh token so a new-but-still-invalid token cannot
    /// spin a retry loop.
    static func shouldRetry401WithFreshToken(failedHash: String?,
                                             freshHash: String?,
                                             alreadyRetriedHash: String?) -> Bool {
        guard let failedHash, let freshHash else { return false }
        return freshHash != failedHash && freshHash != alreadyRetriedHash
    }

    /// Pure publication routing for the classifier branch: an alarming verdict
    /// publishes as-is (no caption — the banner owns it); a non-alarming verdict
    /// publishes the calm caption so the strip explains the degradation without alarm.
    static func failurePublication(verdict: UsageAuthState) -> (authState: UsageAuthState?, reason: String?) {
        verdict.isAlarming ? (verdict, nil) : (verdict, transientUnavailableReason)
    }

    /// Whether the interactive tmux `/usage` fallback may activate (P4 Task 14).
    /// `.tmuxOnly` is inherently opted in (the user chose the probe as their mode);
    /// every other mode requires the explicit opt-in pref (default OFF) because the
    /// interactive probe is the browser/ban-risk path.
    static func tmuxFallbackPermitted(mode: ClaudeUsageMode, optIn: Bool) -> Bool {
        mode == .tmuxOnly || optIn
    }

    /// During a 429 window the OAuth path is dark for Retry-After (5 min floor,
    /// observed up to ~47 min at the edge). Cached data goes stale within
    /// minutes; the claude.ai web path is a different endpoint that is NOT
    /// covered by the oauth/usage quota, so it should carry the meter through
    /// the window whenever it is available — not only when there is no cache.
    static func shouldActivateWebFallbackDuringRateLimit(isAutoMode: Bool,
                                                         webApiEnabled: Bool,
                                                         usingWebFallback: Bool) -> Bool {
        isAutoMode && webApiEnabled && !usingWebFallback
    }

    init(store: ClaudeUsageSnapshotStore = ClaudeUsageSnapshotStore(),
         oauthOwnerResolver: (@Sendable () async -> String?)? = nil,
         refreshScheduler: @escaping RefreshScheduler = ClaudeUsageSourceManager.scheduleRefresh,
         oauth: OAuthOperations? = nil,
         oauthRetryState: OAuthRetryState = OAuthRetryState()) {
        let resolver = ClaudeOAuthTokenResolver()
        self.tokenResolver = resolver
        self.oauthRetryState = oauthRetryState
        self.oauthRetryOwner = oauthRetryState.claim()
        if let oauth {
            self.oauth = oauth
        } else {
            let client = ClaudeOAuthUsageClient()
            let delegatedRefresh = ClaudeDelegatedTokenRefresh()
            self.oauth = OAuthOperations(
                resolve: { await resolver.resolve() },
                invalidate: { await resolver.invalidateCache() },
                fetch: { try await client.fetch(token: $0, policy: $1) },
                refreshCredential: { await delegatedRefresh.attemptRefresh() },
                probeCLI: { await CLIAuthStatusProbe.probeClaudeAuthStatus() },
                tokenEvidence: nil
            )
        }
        self.store = store
        self.oauthOwnerResolver = oauthOwnerResolver
        self.refreshScheduler = refreshScheduler
        credentialObservations.insert(NotificationCenter.default.addObserver(
            forName: ClaudeCredentialService.didChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.manualCredentialChanged() }
        })
        credentialObservations.insert(NotificationCenter.default.addObserver(
            forName: ClaudeCredentialService.legacyDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.legacyCredentialChanged() }
        })
        credentialObservations.insert(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            let enabled = UserDefaults.standard.bool(forKey: PreferencesKey.claudeWebApiEnabled)
            Task { await self?.webPreferenceChanged(enabled) }
        })
    }

    private let credentialObservations = CredentialNotificationObservations()
    private let oauthOwnerResolver: (@Sendable () async -> String?)?
    private let refreshScheduler: RefreshScheduler
    private var currentOAuthOwner: String?
    private let tmuxOwner = "tmux:" + UUID().uuidString
    private var lifecycleGeneration: UInt64 = 0
    private var webLifecycleGeneration: UInt64 = 0
    private var webLease: ClaudeCredentialRequestLease?
    private var lastWebPreference = UserDefaults.standard.bool(forKey: PreferencesKey.claudeWebApiEnabled)

    private func invalidateWebRequest() {
        webLifecycleGeneration &+= 1
        webLease?.cancel()
        webRefreshTask?.cancel()
        webFetchGeneration &+= 1
        webFetchInFlight = false
        webRefetchQueued = false
    }

    private func webPreferenceChanged(_ enabled: Bool) {
        guard enabled != lastWebPreference else { return }
        lastWebPreference = enabled
        invalidateWebRequest()
        if shouldRun, mode == .webOnly || (enabled && usingWebFallback) { scheduleWebRefresh(delay: 0) }
    }

    private func legacyCredentialChanged() {
        guard let lease = webLease, !ClaudeCredentialService.shared.isCurrentWebOwner(lease.owner) else { return }
        if lastOAuthSnapshot?.hasWebOwnership == true { lastOAuthSnapshot = nil }
        invalidateWebRequest()
        if shouldRun, mode == .webOnly || (webApiEnabled && usingWebFallback) { scheduleWebRefresh(delay: 0) }
    }

    private func manualCredentialChanged() async {
        if lastOAuthSnapshot?.hasWebOwnership == true { lastOAuthSnapshot = nil }
        invalidateWebRequest()
        await webUsageClient.invalidateOrgId()
        guard shouldRun, !ClaudeCredentialService.shared.isMutating else { return }
        if usingWebFallback || mode == .webOnly { scheduleWebRefresh(delay: 0) }
    }

    private func snapshotIsCurrent(_ snapshot: ClaudeLimitSnapshot) -> Bool {
        guard let owner = snapshot.ownership else { return false }
        if snapshot.hasWebOwnership { return snapshot.webOwnershipIsCurrent }
        if owner.hasPrefix("oauth:") { return owner == currentOAuthOwner }
        return owner == tmuxOwner
    }

    private struct OAuthVisibilityContext {
        var menuVisible: Bool = false
        var stripVisible: Bool = false
        var appIsActive: Bool = false
        var effectiveVisible: Bool { menuVisible || (stripVisible && appIsActive) }
    }

    private var visibilityContext = OAuthVisibilityContext()
    private var tmuxVisibilityUpdateTask: Task<Void, Never>?
    private var visible: Bool { visibilityContext.effectiveVisible }

    // OAuth
    private var oauthFailureCount = 0
    private var oauthFetchGeneration: UInt64 = 0
    private var oauthReadTask: Task<ClaudeOAuthUsageClient.Reading?, Error>?
    private let oauthRetryState: OAuthRetryState
    private let oauthRetryOwner: UUID
    private var pendingOAuthReload: Bool?
    private var delegatedRefreshTask: Task<ClaudeDelegatedTokenRefresh.RefreshResult, Never>?
    private var servedRejectedCacheUntil: Date?
    private var usingTmuxFallback = false
    private var lastOAuthSnapshot: ClaudeLimitSnapshot?
    private(set) var lastRawOAuthPayload: String?
    private var refreshTask: Task<Void, Never>?
    private var oauthRateLimitRetryDeadline: Date? { oauthRetryState.retryDeadline }
    private var shouldRun = false
    private var startedAt: Date?
    /// When delegated CLI token refresh was last attempted. Throttled, NOT a
    /// one-shot latch: a boolean here (reset only by OAuth success) meant that an
    /// expired token whose OAuth never recovers — e.g. FDA-blocked web fallback —
    /// latched delegated refresh off until an app relaunch, so the CLI-refreshable
    /// token was never refreshed. `nil` = not yet attempted this cycle.
    private var lastDelegatedRefreshAt: Date?
    /// Fingerprint of the fresh token the 401 fast path already retried with,
    /// so the same token never earns a second immediate retry. Cleared on any
    /// successful fetch.
    private var last401ImmediateRetryTokenHash: String?
    /// Timestamp of the first verified 401-with-token in the current failure
    /// episode; drives the debounced `.expired` banner escalation (P2). Cleared
    /// on a successful fetch and whenever the failure path takes the non-401
    /// classifier branch (a different cause the classifier's own debounce owns).
    private var first401At: Date?
    /// Fingerprint of the token that took the FIRST verified 401 of the current
    /// episode. A later 401 with a DIFFERENT fingerprint means an externally
    /// refreshed token is still rejected — genuinely broken, never the calm
    /// `.idle` presentation. Cleared with `first401At`.
    private var episodeFirst401TokenHash: String?
    /// The auth verdict most recently PUBLISHED through the availability channel
    /// (nil until the first publish). Routes the tmux-suppression emit and the
    /// escalation timer: while the published verdict is the calm `.idle`, a
    /// suppressed-fallback dead end must not re-raise the alarming banner for
    /// the same lapsed-idle token.
    private var lastPublishedAuthState: UsageAuthState?
    /// One-shot timer that re-publishes the already-verified `.expired` verdict at
    /// `first401At + expiredEscalationThreshold`. Without it the escalation is only
    /// re-evaluated on the NEXT failed poll — and the post-cold-start retry cadence
    /// is minutes (visible: 3 min) or credential-gated/indefinite (hidden), so the
    /// banner could lag the 90s threshold by many minutes. The timer performs NO
    /// network fetch and spawns NO CLI; it only re-emits the known verdict. It is
    /// cancelled by a successful fetch, the non-401 classifier branch, escalation
    /// via a regular poll, and `stop()`.
    private var expiredEscalationTask: Task<Void, Never>?
    private var firstAccountUnavailableAt: Date?
    private var accountUnavailableEscalationTask: Task<Void, Never>?

    // Credential gating
    private let credentialWatcher = ClaudeCredentialFingerprint()
    private var lastFailureFingerprint: ClaudeCredentialFingerprint.Fingerprint?
    private var credentialWatchTask: Task<Void, Never>?

    // Web API
    private let webCookieResolver = ClaudeWebCookieResolver()
    private let webUsageClient = ClaudeWebUsageClient()
    private var webFailureCount = 0
    private var usingWebFallback = false
    private var webRefreshTask: Task<Void, Never>?
    /// Reentrancy guard for `performWebFetch`. Visibility transitions and the
    /// fallback activations all schedule instant refreshes; without the guard a
    /// burst of them runs concurrent fetches and burns webFailureCount to the
    /// tmux-handoff threshold in milliseconds (observed live: 3 failures in
    /// 350ms at launch).
    private var webFetchInFlight = false
    private var webFetchGeneration: UInt64 = 0
    /// Set when a fetch request arrives while one is in flight (e.g. the user's
    /// manual refreshNow racing the scheduled poll). The in-flight guard must
    /// not silently swallow it — one follow-up fetch runs when the current one
    /// completes.
    private var webRefetchQueued = false

    private var webApiEnabled: Bool {
        UserDefaults.standard.bool(forKey: PreferencesKey.claudeWebApiEnabled)
    }

    // MARK: - Lifecycle

    func start(
        mode: ClaudeUsageMode,
        handler: @escaping SnapshotHandler,
        availabilityHandler: @escaping AvailabilityHandler
    ) async {
        self.mode = mode
        self.snapshotHandler = handler
        self.availabilityHandler = availabilityHandler
        self.shouldRun = true
        lifecycleGeneration &+= 1
        oauthFetchGeneration &+= 1
        oauthReadTask?.cancel()
        oauthReadTask = nil
        self.startedAt = Date()
        let lifecycle = lifecycleGeneration

        os_log("ClaudeOAuth: source manager starting, mode=%{public}@", log: log, type: .info, mode.rawValue)

        // Resolve account ownership before restoring data, without waiting for a usage fetch.
        if mode == .auto || mode == .oauthOnly {
            if let oauthOwnerResolver {
                currentOAuthOwner = await oauthOwnerResolver()
            } else if let resolved = await oauth.resolve() {
                currentOAuthOwner = Self.oauthOwner(resolved.token)
            }
        }
        guard shouldRun, lifecycleGeneration == lifecycle else { return }
        // Legacy/unowned snapshots are deliberately not eligible for restoration.
        if let cached = await store.load(), snapshotIsCurrent(cached) {
            guard shouldRun, lifecycleGeneration == lifecycle else { return }
            let age = Date().timeIntervalSince(cached.fetchedAt)
            if age < Self.cacheHardExpire {
                var serving = cached
                serving.source = Self.cachedSource(for: cached.source)
                serving.health = age < Self.cacheStaleThreshold ? .live : .stale
                publish(serving)
                lastOAuthSnapshot = cached
                os_log("ClaudeOAuth: restored cached snapshot, age=%.0fs", log: log, type: .info, age)
            }
        }
        guard shouldRun, lifecycleGeneration == lifecycle else { return }

        switch mode {
        case .auto, .oauthOnly:
            let delay = max(0, oauthRateLimitRetryDeadline?.timeIntervalSinceNow ?? 0)
            if delay > 0 {
                availabilityHandler(ClaudeServiceAvailability(
                    cliUnavailable: false, tmuxUnavailable: false,
                    transientReason: Self.rateLimitedReason, captionOnly: true
                ))
                if mode == .auto, webApiEnabled {
                    usingWebFallback = true
                    scheduleWebRefresh(delay: 0)
                }
            }
            scheduleOAuthRefresh(delay: delay)
        case .tmuxOnly:
            await activateTmuxFallback(reason: "tmuxOnly mode")
        case .webOnly:
            usingWebFallback = true
            scheduleWebRefresh(delay: 0)
        }
    }

    nonisolated func retireOAuthTransport() {
        oauthRetryState.retire(oauthRetryOwner)
    }

    func stop() async {
        retireOAuthTransport()
        shouldRun = false
        lifecycleGeneration &+= 1
        oauthFetchGeneration &+= 1
        oauthReadTask?.cancel()
        oauthReadTask = nil
        delegatedRefreshTask?.cancel()
        delegatedRefreshTask = nil
        pendingOAuthReload = nil
        invalidateWebRequest()
        refreshTask?.cancel()
        refreshTask = nil
        credentialWatchTask?.cancel()
        credentialWatchTask = nil
        cancelExpiredEscalationTimer()
        cancelAccountUnavailableEscalation()
        webRefreshTask?.cancel()
        webRefreshTask = nil
        await tmuxAdapter?.stop()
        tmuxAdapter = nil
        os_log("ClaudeOAuth: source manager stopped", log: log, type: .info)
    }

    func setVisibility(menuVisible: Bool, stripVisible: Bool, appIsActive: Bool) {
        let newContext = OAuthVisibilityContext(menuVisible: menuVisible, stripVisible: stripVisible, appIsActive: appIsActive)
        let wasVisible = visible
        visibilityContext = newContext
        let becameVisible = !wasVisible && visible
        let shouldRetryOAuth = Self.shouldRetryOAuthOnVisibleTransition(
            wasVisible: wasVisible,
            visible: visible,
            mode: mode,
            rateLimitRetryDeadline: oauthRateLimitRetryDeadline,
            now: Date()
        )

        if usingTmuxFallback || mode == .tmuxOnly {
            forwardTmuxVisibility()
            if shouldRetryOAuth {
                wakeOAuthForVisibleTransition()
            }
            return
        }

        // When transitioning hidden → visible, bypass credential gate
        if becameVisible {
            if mode == .webOnly {
                scheduleWebRefresh(delay: 0)
            } else if shouldRetryOAuth {
                wakeOAuthForVisibleTransition()
            }
        }
    }

    func refreshNow(userInitiated: Bool = true) async {
        if mode == .tmuxOnly || (usingTmuxFallback && !userInitiated) {
            await tmuxAdapter?.refreshNow()
            return
        }
        if mode == .webOnly {
            await performWebFetch()
            return
        }
        guard !Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: Date()) else { return }
        credentialWatchTask?.cancel()
        credentialWatchTask = nil
        if userInitiated { lastDelegatedRefreshAt = nil }
        await performOAuthFetch(userRetry: userInitiated, reloadCredential: true)
    }

    // MARK: - OAuth Fetch Loop

    private func scheduleOAuthRefresh(delay: TimeInterval) {
        refreshTask?.cancel()
        guard shouldRun else { return }

        refreshTask = refreshScheduler(min(delay, 24 * 60 * 60)) { [weak self] in
            await self?.runScheduledOAuthRefresh()
        }
    }

    private func runScheduledOAuthRefresh() async {
        guard shouldRun, !Task.isCancelled else { return }
        refreshTask = nil
        if let deadline = oauthRateLimitRetryDeadline, deadline > Date() {
            scheduleOAuthRefresh(delay: deadline.timeIntervalSinceNow)
            return
        }
        await performOAuthFetch(reloadCredential: oauthRateLimitRetryDeadline != nil)
    }

    private func oauthFetchIsCurrent(_ generation: UInt64) -> Bool {
        shouldRun && generation == oauthFetchGeneration && oauthRetryState.owns(oauthRetryOwner)
    }

    private func performOAuthFetch(userRetry: Bool = false, reloadCredential: Bool = false,
                                   permitRotation: Bool = true) async {
        guard shouldRun, !Task.isCancelled, oauthRetryState.owns(oauthRetryOwner),
              !Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: Date()) else { return }
        if reloadCredential || userRetry {
            pendingOAuthReload = userRetry || pendingOAuthReload == true
        }
        guard oauthReadTask == nil else { return }

        oauthFetchGeneration &+= 1
        let generation = oauthFetchGeneration
        var retryScheduled = false
        defer { finishOAuthFetch(generation, drainPending: !retryScheduled) }
        if pendingOAuthReload != nil { await oauth.invalidate() }
        let resolved = await oauth.resolve()
        guard oauthFetchIsCurrent(generation) else { return }
        guard let resolved else {
            pendingOAuthReload = nil
            os_log("ClaudeOAuth: no token available", log: log, type: .info)
            await handleOAuthFailure(reason: "no token", generation: generation)
            return
        }
        currentOAuthOwner = Self.oauthOwner(resolved.token)
        let owner = currentOAuthOwner
        if let previous = lastOAuthSnapshot, !snapshotIsCurrent(previous) { lastOAuthSnapshot = nil }

        guard oauthRetryState.beginRead(owner: oauthRetryOwner) else {
            retryScheduled = true
            scheduleOAuthRefresh(delay: max(1, oauthRateLimitRetryDeadline?.timeIntervalSinceNow ?? 0))
            return
        }
        // Credential lookup can be pre-empted by a wake. Only the request
        // that claims the transport lease consumes an explicit Retry.
        let userRetry = pendingOAuthReload == true
        pendingOAuthReload = nil
        let tokenHash = Self.tokenFingerprint(resolved.token)
        let wasRejected = oauthRetryState.hasRejection(tokenHash)
        let policy: ClaudeOAuthUsageClient.FetchPolicy = wasRejected
            ? (userRetry ? .networkOnly : .cacheOnly) : .cacheThenNetwork
        // Serialize client reads so a second automatic trigger cannot send
        // another request before the first response records a 401 or 429.
        let fetch = oauth.fetch
        let retryState = oauthRetryState
        let transportOwner = oauthRetryOwner
        let task = Task {
            // Record server guards on the transport lease. Its result can
            // arrive after the source manager has been retired by a toggle.
            do {
                try Task.checkCancellation()
                let reading = try await fetch(resolved.token, policy)
                retryState.finishRead(owner: transportOwner)
                return reading
            } catch {
                switch error {
                case ClaudeOAuthUsageClientError.unauthorized:
                    retryState.finishRead(owner: transportOwner, rejectedHash: tokenHash)
                case ClaudeOAuthUsageClientError.rateLimited(let retryAfter):
                    retryState.finishRead(owner: transportOwner, rateLimitUntil: Date().addingTimeInterval(retryAfter + 10))
                default:
                    retryState.finishRead(owner: transportOwner)
                }
                throw error
            }
        }
        oauthReadTask = task
        let result = await task.result
        guard oauthFetchIsCurrent(generation) else { return }
        // A usable network response owns its recovery through publication and
        // fallback teardown. Local cache or failure recovery can be superseded.
        switch result {
        case .success(let reading) where reading?.fromCache == false:
            break
        default:
            oauthReadTask = nil
        }

        do {
            guard let (raw, bodyHash, rawBody, fromCache, fetchedAt) = try result.get() else {
                os_log("ClaudeOAuth: skipping HTTP for previously rejected token", log: log, type: .info)
                await recoverRejectedOAuthToken(tokenHash, generation: generation, permitRotation: permitRotation)
                return
            }
            if wasRejected, fromCache {
                let cached = Self.normalizedOAuthSnapshot(raw, bodyHash: bodyHash, fromCache: true, fetchedAt: fetchedAt)
                await recoverRejectedOAuthToken(tokenHash, generation: generation,
                                                permitRotation: permitRotation, cached: cached)
                return
            }
            // Claim this verdict before any success-path suspension or state reset.
            // A newer failure/success that starts while normalization, persistence,
            // fallback teardown, or the CLI advisory awaits must win.
            let gen = nextAuthGeneration()
            lastRawOAuthPayload = rawBody
            guard var snapshot = Self.normalizedOAuthSnapshot(raw, bodyHash: bodyHash, fromCache: fromCache, fetchedAt: fetchedAt) else {
                os_log("ClaudeOAuth: normalizer returned nil (empty payload)", log: log, type: .error)
                await handleOAuthFailure(reason: "empty payload", generation: generation)
                return
            }
            guard owner == currentOAuthOwner else { return }
            snapshot.ownership = owner
            if !fromCache {
                // Commit the transport verdict before merging or saving can
                // suspend, so a newer trigger cannot revive rejection on cache hit.
                oauthRetryState.accept(tokenHash, owner: oauthRetryOwner)
            }
            servedRejectedCacheUntil = nil
            // The network response already proved recovery. Retire the old
            // publication-only timer before the merge's first await; otherwise
            // it can advance authGeneration while store.load() is suspended and
            // make this newer success drop itself as stale.
            cancelAccountUnavailableEscalation()
            snapshot = await mergeMissingFiveHourWindowIfNeeded(snapshot)
            guard oauthFetchIsCurrent(generation),
                  Self.verdictIsCurrent(captured: gen, current: authGeneration) else {
                os_log("ClaudeOAuth: dropping stale success before state reset", log: log, type: .info)
                return
            }

            // Success — reset all failure state
            let recoveredFromFailure = oauthFailureCount > 0
            oauthFailureCount = 0
            lastDelegatedRefreshAt = nil
            last401ImmediateRetryTokenHash = nil
            first401At = nil
            episodeFirst401TokenHash = nil
            cancelExpiredEscalationTimer()
            cancelAccountUnavailableEscalation()
            lastFailureFingerprint = nil
            credentialWatchTask?.cancel()
            credentialWatchTask = nil
            lastOAuthSnapshot = snapshot
            await store.save(snapshot)
            guard oauthFetchIsCurrent(generation) else { return }

            // F5: a failure→success transition may mean the user just re-logged in.
            // Drop the throttled CLI-status cache so the authoritative probe below
            // re-runs fresh instead of serving a stale `.signedOut`/`.expired` for
            // up to the reprobe-throttle window (15 min) after recovery.
            if recoveredFromFailure { cliStatusCache = nil }

            if !fromCache, usingWebFallback && mode != .webOnly {
                os_log("ClaudeOAuth: OAuth recovered, deactivating web API fallback", log: log, type: .info)
                usingWebFallback = false
                webRefreshTask?.cancel()
                webRefreshTask = nil
                webFailureCount = 0
            }
            if !fromCache, usingTmuxFallback {
                os_log("ClaudeOAuth: OAuth recovered, deactivating tmux fallback", log: log, type: .info)
                await deactivateTmuxFallback()
            }

            guard oauthFetchIsCurrent(generation) else { return }
            publish(snapshot)
            // The OAuth token still fetches, but the CLI may have been logged out
            // live. Consult the THROTTLED authoritative status probe — but a healthy
            // fetch NEVER alarms: a signed-out CLI becomes a gentle caption, never a
            // `.signedOut` verdict (which the HUD limits bar renders by REPLACING the
            // meters, blanking working runway). See `successAdvisory`.
            let cli = await throttledClaudeAuthStatus()
            // I2: if a newer verdict computation started while we were suspended on
            // the probe above, drop this now-stale write instead of clobbering it.
            // The newer computation owns the next-refresh scheduling too.
            guard oauthFetchIsCurrent(generation),
                  Self.verdictIsCurrent(captured: gen, current: authGeneration) else {
                os_log("ClaudeOAuth: dropping stale success-path auth verdict (newer computation started)",
                       log: log, type: .info)
                return
            }
            // A confirmed-good fetch proves the account works → verdict is ALWAYS
            // `.ok` (runway visible). Clear the classifier's debounce clock so a
            // stale firstMissAt can't survive a healthy poll and false-fire later.
            authClassifier.reset()
            currentAuthState = .ok
            lastPublishedAuthState = .ok
            let advisory = Self.successAdvisory(cli: cli)
            availabilityHandler?(ClaudeServiceAvailability(
                cliUnavailable: false, tmuxUnavailable: false,
                loginRequired: false, setupRequired: false, setupHint: nil,
                authState: .ok,
                transientReason: advisory,
                clearsTransientReason: advisory == nil))
            os_log("ClaudeOAuth: fetch succeeded, source=%{public}@", log: log, type: .info, resolved.source.rawValue)
            scheduleOAuthRefresh(delay: Self.refreshInterval)

        } catch ClaudeOAuthUsageClientError.unauthorized {
            guard oauthFetchIsCurrent(generation) else { return }
            await recoverRejectedOAuthToken(tokenHash, generation: generation, permitRotation: permitRotation)

        } catch ClaudeOAuthUsageClientError.rateLimited(let retryAfter) {
            guard oauthFetchIsCurrent(generation) else { return }
            let delay = retryAfter + 10
            os_log("ClaudeOAuth: rate limited, retrying in %.0fs", log: log, type: .info, delay)
            let replacedAccountUnavailable = endAccountUnavailableEpisodeForTransientFailure()
            if !replacedAccountUnavailable {
                // A cold-start Keychain miss may already be suspended inside the
                // auth classifier when this newer authenticated request returns
                // 429. Claim a generation even when there is no account episode
                // to clear, so that older classifier cannot resume afterward and
                // overwrite the precise rate-limit caption with "reconnecting".
                _ = nextAuthGeneration()
            }
            // Calm caption (captionOnly → banner AND legacy bools untouched). A rate
            // limit is transient and self-heals; it must never look like an auth
            // failure nor clobber an orthogonal setup/CLI state.
            availabilityHandler?(ClaudeServiceAvailability(cliUnavailable: false, tmuxUnavailable: false,
                                                           authState: replacedAccountUnavailable ? .unknown : nil,
                                                           transientReason: Self.rateLimitedReason,
                                                           captionOnly: !replacedAccountUnavailable))
            if var snap = lastOAuthSnapshot {
                snap.health = .stale
                publish(snap)
                if Self.shouldActivateWebFallbackDuringRateLimit(isAutoMode: mode == .auto,
                                                                 webApiEnabled: webApiEnabled,
                                                                 usingWebFallback: usingWebFallback) {
                    os_log("ClaudeOAuth: rate limited with cache — activating web API fallback for the window",
                           log: log, type: .info)
                    usingWebFallback = true
                    scheduleWebRefresh(delay: 0)
                }
                // Have cached data — just wait, don't fall back
                scheduleOAuthRefresh(delay: delay)
            } else if var persisted = await store.load(), oauthFetchIsCurrent(generation), snapshotIsCurrent(persisted),
                      Date().timeIntervalSince(persisted.fetchedAt) < Self.cacheHardExpire {
                // No in-memory snapshot but the persistent store has one within
                // the hard-expire window. Serve it as stale rather than falling
                // back to tmux (which also gets rate-limited).
                persisted.source = .cachedOAuth
                persisted.health = .stale
                lastOAuthSnapshot = persisted
                publish(persisted)
                os_log("ClaudeOAuth: rate limited — serving persisted snapshot (age %.0fs)",
                       log: log, type: .info, Date().timeIntervalSince(persisted.fetchedAt))
                if Self.shouldActivateWebFallbackDuringRateLimit(isAutoMode: mode == .auto,
                                                                 webApiEnabled: webApiEnabled,
                                                                 usingWebFallback: usingWebFallback) {
                    os_log("ClaudeOAuth: rate limited with cache — activating web API fallback for the window",
                           log: log, type: .info)
                    usingWebFallback = true
                    scheduleWebRefresh(delay: 0)
                }
                scheduleOAuthRefresh(delay: delay)
            } else if oauthFetchIsCurrent(generation), mode == .auto && !usingTmuxFallback {
                if webApiEnabled && !usingWebFallback {
                    os_log("ClaudeOAuth: no cached data during rate limit, activating web API fallback",
                           log: log, type: .info)
                    usingWebFallback = true
                    scheduleWebRefresh(delay: 0)
                } else if !usingWebFallback {
                    os_log("ClaudeOAuth: no cached data during rate limit, activating tmux fallback",
                           log: log, type: .info)
                    await activateTmuxFallback(reason: "rate limited with no cache")
                }
                if oauthFetchIsCurrent(generation) { scheduleOAuthRefresh(delay: delay) }
            } else if oauthFetchIsCurrent(generation) {
                scheduleOAuthRefresh(delay: delay)
            }

        } catch ClaudeOAuthUsageClientError.accountUnavailable {
            os_log("ClaudeOAuth: account access unavailable", log: log, type: .info)
            await handleOAuthFailure(reason: "account access unavailable", generation: generation, forcedAuthState: .accountUnavailable)
        } catch ClaudeOAuthUsageClientError.forbidden {
            os_log("ClaudeOAuth: usage permission denied; keeping fallback routes eligible", log: log, type: .info)
            await handleOAuthFailure(reason: "403 usage permission denied", generation: generation)
        } catch {
            os_log("ClaudeOAuth: fetch error: %{public}@", log: log, type: .error, error.localizedDescription)
            await handleOAuthFailure(reason: error.localizedDescription, generation: generation)
        }
    }

    private func finishOAuthFetch(_ generation: UInt64, drainPending: Bool) {
        guard oauthFetchIsCurrent(generation) else { return }
        oauthReadTask = nil
        guard drainPending, pendingOAuthReload != nil,
              !Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: Date()) else { return }
        Task { [weak self] in
            await self?.performPendingOAuthReload()
        }
    }

    private func recoverRejectedOAuthToken(_ failedHash: String, generation: UInt64,
                                           permitRotation: Bool, cached: ClaudeLimitSnapshot? = nil) async {
        await oauth.invalidate()
        let fresh = await oauth.resolve()
        guard oauthFetchIsCurrent(generation) else { return }
        if permitRotation, let fresh {
            let freshHash = Self.tokenFingerprint(fresh.token)
            if Self.shouldRetry401WithFreshToken(failedHash: failedHash,
                                                 freshHash: freshHash,
                                                 alreadyRetriedHash: last401ImmediateRetryTokenHash) {
                last401ImmediateRetryTokenHash = freshHash
                await retryWithFreshOAuthToken()
                return
            }
        }

        let now = Date()
        if delegatedRefreshTask == nil,
           Self.shouldAttemptDelegatedRefresh(lastAt: lastDelegatedRefreshAt, now: now,
                                              interval: Self.delegatedRefreshRetryInterval) {
            lastDelegatedRefreshAt = now
            let refresh = oauth.refreshCredential
            let task = Task { await refresh() }
            delegatedRefreshTask = task
            let result = await task.value
            delegatedRefreshTask = nil
            guard oauthFetchIsCurrent(generation) else { return }
            if permitRotation, case .refreshed = result {
                await oauth.invalidate()
                let replacement = await oauth.resolve()
                guard oauthFetchIsCurrent(generation) else { return }
                if let replacement, Self.tokenFingerprint(replacement.token) != failedHash {
                    await retryWithFreshOAuthToken()
                    return
                }
            }
        }

        // Local suppression continues the existing 401 recovery episode.
        // It must never clear a server-directed backoff or masquerade as transport.
        await handleOAuthFailure(reason: "401 unauthorized", generation: generation, failedTokenHash: failedHash,
                                 cached: cached)
    }

    private func retryWithFreshOAuthToken() async {
        await performOAuthFetch(permitRotation: false)
    }

    private func performPendingOAuthReload() async {
        guard pendingOAuthReload != nil else { return }
        await performOAuthFetch()
    }

    private func handleOAuthFailure(reason: String,
                                    generation: UInt64,
                                    failedTokenHash: String? = nil,
                                    forcedAuthState: UsageAuthState? = nil,
                                    cached: ClaudeLimitSnapshot? = nil) async {
        guard oauthFetchIsCurrent(generation),
              !Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: Date()) else { return }
        oauthFailureCount += 1
        os_log("ClaudeOAuth: failure #%d: %{public}@", log: log, type: .info, oauthFailureCount, reason)

        let now = Date()
        var cached = cached
        if cached == nil, failedTokenHash != nil, let previous = lastOAuthSnapshot,
           previous.source == .cachedOAuth, snapshotIsCurrent(previous),
           let expires = servedRejectedCacheUntil, expires > now {
            cached = previous
        }
        cached?.ownership = currentOAuthOwner
        servedRejectedCacheUntil = cached?.fetchedAt.addingTimeInterval(ClaudeOAuthUsageClient.cacheMaxAge)
        if let cached { lastOAuthSnapshot = cached }

        // Compute + publish the auth verdict FIRST (I1), before the switch below can
        // call `activateTmuxFallback`. This makes `currentAuthState` reflect THIS poll
        // so the activation guard sees the up-to-date verdict rather than a pre-classify
        // one. `was401` distinguishes an expired-but-present token from a truly absent one.
        if forcedAuthState == .accountUnavailable {
            guard await publishAccountUnavailable() else { return }
        } else {
            cancelAccountUnavailableEscalation()
            guard await classifyAndPublishAuthState(generation: generation,
                                                   was401: failedTokenHash != nil,
                                                   failedTokenHash: failedTokenHash) else {
                // The whole failed fetch is stale, not only its auth verdict.
                // Continuing here can start a fallback and replace a newer
                // server-directed 429 retry with the cold-start 10s schedule.
                return
            }
        }

        guard oauthFetchIsCurrent(generation) else { return }
        if forcedAuthState == .accountUnavailable {
            if var snap = lastOAuthSnapshot {
                snap.health = .degraded
                publish(snap)
            }
        } else {
            switch oauthFailureCount {
            case 1:
                if var snap = lastOAuthSnapshot {
                    snap.health = .degraded
                    publish(snap)
                } else if mode == .auto {
                    if webApiEnabled && !usingWebFallback {
                        os_log("ClaudeOAuth: no cache on first failure, activating web API fallback",
                               log: log, type: .info)
                        usingWebFallback = true
                        scheduleWebRefresh(delay: 0)
                    } else if !webApiEnabled && !usingTmuxFallback {
                        if Self.isWithinColdStartWindow(startedAt: startedAt, now: now) {
                            // Cold start: the OAuth path is almost always transiently
                            // not-ready (Keychain read racing launch, first-request
                            // hiccup). Retry OAuth via the cold-start schedule below
                            // instead of spawning the interactive CLI probe — which is
                            // what pops the browser auth page on a normal relaunch.
                            os_log("ClaudeOAuth: first failure with no cache during cold-start window — retrying OAuth, deferring tmux fallback",
                                   log: log, type: .info)
                        } else {
                            os_log("ClaudeOAuth: no cache on first failure, activating tmux fallback early",
                                   log: log, type: .info)
                            await activateTmuxFallback(reason: "first failure with no cache")
                        }
                    }
                }

            case 2:
                if let cached = lastOAuthSnapshot, now.timeIntervalSince(cached.fetchedAt) < Self.cacheStaleThreshold {
                    var serving = cached
                    serving.source = .cachedOAuth
                    serving.health = .stale
                    publish(serving)
                    os_log("ClaudeOAuth: serving %{public}@-old cache after failure #2", log: log, type: .info,
                           String(format: "%.0f", now.timeIntervalSince(cached.fetchedAt)))
                }

            default:
                if mode == .auto {
                    if webApiEnabled && !usingWebFallback {
                        os_log("ClaudeOAuth: activating web API fallback after failure #%d",
                               log: log, type: .info, oauthFailureCount)
                        usingWebFallback = true
                        scheduleWebRefresh(delay: 0)
                    } else if !webApiEnabled && !usingTmuxFallback {
                        if Self.isWithinColdStartWindow(startedAt: startedAt, now: now) {
                            // Still inside the cold-start window: keep retrying the
                            // working OAuth path rather than spawn the browser-popping
                            // CLI probe. Reaching failure #3 this fast means a genuinely
                            // persistent problem, which the post-window retries (or the
                            // auth banner) will surface without an interactive login.
                            os_log("ClaudeOAuth: OAuth failure #%d during cold-start window — deferring tmux fallback, continuing OAuth retries",
                                   log: log, type: .info, oauthFailureCount)
                        } else {
                            await activateTmuxFallback(reason: "OAuth failure #\(oauthFailureCount)")
                        }
                    }
                }
            }
        }

        guard oauthFetchIsCurrent(generation) else { return }
        if let cached { publish(cached) }
        if mode != .tmuxOnly && mode != .webOnly { scheduleOAuthRetry() }
    }

    /// The second (and only other) writer of `currentAuthState` besides the
    /// OAuth-success `.ok` path. Runs on failed/degraded polls: a verified 401
    /// while a token still exists is an `.expired` session; a 401 after the
    /// token vanished — or any other failure — defers to the stateful classifier.
    /// Then it publishes the verdict and tears down a live tmux fallback if the
    /// new state is one the probe must never run in (signed out / CLI missing).
    @discardableResult
    private func classifyAndPublishAuthState(generation: UInt64, was401: Bool,
                                             failedTokenHash: String?) async -> Bool {
        let gen = nextAuthGeneration()

        // Token evidence (cheap, no subprocess): keychain read + creds-file check.
        let keychain: KeychainRead
        let credsFilePresentToken: Bool
        let envTokenPresent: Bool
        if let tokenEvidence = oauth.tokenEvidence {
            keychain = await tokenEvidence()
            credsFilePresentToken = false
            envTokenPresent = false
        } else {
            keychain = await tokenResolver.resolveKeychainRead()
            credsFilePresentToken = await tokenResolver.credsFileHasToken()
            envTokenPresent = !(ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"] ?? "").isEmpty
        }
        // Include the env token: an expired env-token 401 must route to `.expired`,
        // not silently fall through to `.ok` (the env token is the resolver's source #1).
        let keychainFound: Bool = { if case .found = keychain { return true }; return false }()
        let hasToken = Self.hasAnyToken(keychainFound: keychainFound,
                                        credsFilePresentToken: credsFilePresentToken,
                                        envTokenPresent: envTokenPresent)

        guard oauthFetchIsCurrent(generation) else { return false }
        let state: UsageAuthState
        var cli401Status: CLIAuthStatus = .unknown
        if was401 && hasToken {
            // A verified 401 with a token still present = expired credentials.
            // A present token is not an absence, so clear the debounce clock —
            // this .expired verdict bypasses classify() and must not leave a
            // stale firstMissAt behind to false-fire .signedOut on a later miss.
            state = .expired
            authClassifier.reset()
            // The idle-aware presentation below needs the authoritative CLI
            // answer: signed-in + same failing token = calm idle lapse; anything
            // else keeps the alarming expired path. Throttled (15 min), and
            // awaited BEFORE the generation guard like every other await here.
            cli401Status = await throttledClaudeAuthStatus()
        } else {
            // Non-401 failure, or a 401 after the token vanished (really signed
            // out): run the full stateful classifier for a debounced verdict.
            let cliStatus = await oauth.probeCLI()
            guard oauthFetchIsCurrent(generation) else { return false }
            // Share this authoritative result with the throttled cache so the
            // immediate-suppression backstop in `activateTmuxFallback` (called just
            // below via the failure switch) reuses it instead of spawning a second
            // `claude auth status` subprocess in the same failure handler.
            cliStatusCache = (cliStatus, Date())
            // Deterministic disk existence check for the binary — never the flaky
            // login-shell/brew/npm probe, which can transiently return nil (e.g.
            // post-wake) and false-fire .cliNotInstalled for a signed-in user.
            let override = UserDefaults.standard.string(forKey: ClaudeResumeSettings.Keys.binaryPath)
            let binaryPresent = CLIBinaryPresence.claudeInstalled(overridePath: override)
            state = authClassifier.classify(
                ClaudeAuthInputs(cliStatus: cliStatus,
                                 keychain: keychain,
                                 credsFilePresentToken: credsFilePresentToken,
                                 binaryPresent: binaryPresent,
                                 envTokenPresent: envTokenPresent),
                now: Date()
            )
        }

        // I2: drop this write if a newer verdict computation started while we were
        // suspended on the keychain/creds/probe awaits above — never clobber a newer
        // verdict with this stale one.
        guard oauthFetchIsCurrent(generation),
              Self.verdictIsCurrent(captured: gen, current: authGeneration) else {
            os_log("ClaudeOAuth: dropping stale failure-path auth verdict (newer computation started)",
                   log: log, type: .info)
            return false
        }

        currentAuthState = state
        if Self.shouldSuppressTmuxFallback(state), usingTmuxFallback {
            await deactivateTmuxFallback()
            guard oauthFetchIsCurrent(generation) else { return false }
        }

        // Route the PUBLISHED verdict through the debounce/caption helpers. The
        // internal `currentAuthState` above is always immediate (protecting the
        // tmux-suppression guarantee); only what reaches the banner is shaped here.
        let published: (authState: UsageAuthState?, reason: String?)
        if was401 && hasToken {
            let now = Date()
            if first401At == nil {
                first401At = now
                episodeFirst401TokenHash = failedTokenHash
            }
            // A 401 from a DIFFERENT token than the one that opened the episode
            // means something external refreshed the credentials and the fresh
            // token is STILL rejected — genuinely broken, never a calm lapse.
            let freshTokenStill401s = failedTokenHash != nil
                && episodeFirst401TokenHash != nil
                && failedTokenHash != episodeFirst401TokenHash
            // A fresh token failing flips the episode from calm to genuine —
            // drop the idle latch NOW so the armed escalation one-shot can fire
            // on schedule (its guard bails while the latch reads `.idle`; the
            // pre-escalation publish below is caption-only and wouldn't clear it).
            if freshTokenStill401s, lastPublishedAuthState == .idle {
                lastPublishedAuthState = nil
            }
            let escalated = Self.shouldEscalateExpired(first401At: first401At, now: now,
                                                       threshold: Self.expiredEscalationThreshold)
            published = Self.expired401Publication(cli: cli401Status,
                                                   freshTokenStill401s: freshTokenStill401s,
                                                   escalated: escalated)
            if published.authState == .idle ||
                (escalated && Self.cachedRejectionDisplayState(.expired, cacheUntil: servedRejectedCacheUntil) == .expired) {
                // Idle: the calm verdict owns the surface — the one-shot must not
                // later replace it with the banner. Escalated: the one-shot is moot.
                cancelExpiredEscalationTimer()
            } else if let first401At {
                // Pre-escalation: arm the one-shot so the `.expired` banner fires
                // at `first401At + threshold` even if no poll lands before then
                // (the retry cadence is minutes, or credential-gated when hidden).
                scheduleExpiredEscalation(firstAt: first401At)
            }
        } else {
            // A different cause than an expired token (non-401, or the token
            // vanished) — the classifier's own debounce owns this path, so clear
            // the expiry clock.
            first401At = nil
            episodeFirst401TokenHash = nil
            cancelExpiredEscalationTimer()
            published = Self.failurePublication(verdict: state)
        }
        let shownState = Self.cachedRejectionDisplayState(published.authState, cacheUntil: servedRejectedCacheUntil)
        lastPublishedAuthState = shownState ?? lastPublishedAuthState

        // Legacy bools derive from the PUBLISHED authState (nil pre-escalation) so
        // "calm means calm". A pre-escalation emit (authState nil + reason) is
        // caption-only: it must not clobber orthogonal legacy state or the banner.
        availabilityHandler?(ClaudeServiceAvailability(
            cliUnavailable: shownState == .cliNotInstalled,
            tmuxUnavailable: false,
            loginRequired: shownState == .signedOut,
            setupRequired: false,
            setupHint: nil,
            authState: shownState,
            transientReason: published.reason,
            clearsTransientReason: shownState != nil && published.reason == nil,
            captionOnly: shownState == nil
        ))
        return true
    }

    static func cachedRejectionDisplayState(_ state: UsageAuthState?, cacheUntil: Date?, now: Date = Date()) -> UsageAuthState? {
        // A recent reading can carry the meter while auth recovery runs. Keep
        // the real auth state internally for fallback suppression and escalation.
        if state == .expired, let cacheUntil, cacheUntil > now { return .unknown }
        return state
    }

    // MARK: - Expired escalation timer (P2 follow-up)

    /// Arms the one-shot `.expired` escalation for the current 401 episode. Idempotent
    /// per episode: while a timer is armed, later pre-escalation polls are no-ops
    /// (`first401At` is fixed for the episode, so the fire time never moves).
    private func scheduleExpiredEscalation(firstAt: Date) {
        guard expiredEscalationTask == nil, shouldRun else { return }
        // +0.5s epsilon so `shouldEscalateExpired` is safely past the threshold at
        // fire time despite Task.sleep's tolerance.
        let deadline = max(firstAt.addingTimeInterval(Self.expiredEscalationThreshold), servedRejectedCacheUntil ?? .distantPast)
        let delay = max(0, deadline.timeIntervalSinceNow) + 0.5
        os_log("ClaudeOAuth: arming expired-escalation timer (fires in %.0fs)", log: log, type: .info, delay)
        expiredEscalationTask = Task {
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            self.fireExpiredEscalation()
        }
    }

    private func cancelExpiredEscalationTimer() {
        expiredEscalationTask?.cancel()
        expiredEscalationTask = nil
    }

    @discardableResult
    private func publishAccountUnavailable(now: Date = Date()) async -> Bool {
        let gen = nextAuthGeneration()
        currentAuthState = .accountUnavailable
        if usingTmuxFallback {
            await deactivateTmuxFallback()
        }
        guard Self.verdictIsCurrent(captured: gen, current: authGeneration) else {
            os_log("ClaudeOAuth: dropping stale account-unavailable verdict", log: log, type: .info)
            return false
        }
        if firstAccountUnavailableAt == nil { firstAccountUnavailableAt = now }
        let escalated = Self.shouldEscalateExpired(
            first401At: firstAccountUnavailableAt,
            now: now,
            threshold: Self.accountUnavailableEscalationThreshold
        )
        let publication = Self.accountUnavailablePublication(escalated: escalated)
        lastPublishedAuthState = publication.authState ?? lastPublishedAuthState
        availabilityHandler?(ClaudeServiceAvailability(
            cliUnavailable: false,
            tmuxUnavailable: false,
            loginRequired: false,
            setupRequired: false,
            setupHint: nil,
            authState: publication.authState,
            transientReason: publication.reason,
            clearsTransientReason: publication.authState != nil && publication.reason == nil,
            captionOnly: publication.authState == nil
        ))
        if escalated {
            cancelAccountUnavailableEscalation(clearEpisode: false)
        } else if let firstAccountUnavailableAt {
            scheduleAccountUnavailableEscalation(firstAt: firstAccountUnavailableAt)
        }
        return true
    }

    private func scheduleAccountUnavailableEscalation(firstAt: Date) {
        guard accountUnavailableEscalationTask == nil, shouldRun else { return }
        let delay = max(0, firstAt.addingTimeInterval(Self.accountUnavailableEscalationThreshold).timeIntervalSinceNow) + 0.5
        accountUnavailableEscalationTask = Task {
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            self.accountUnavailableEscalationTask = nil
            guard self.shouldRun,
                  self.currentAuthState == .accountUnavailable,
                  self.firstAccountUnavailableAt != nil else { return }
            await self.publishAccountUnavailable()
        }
    }

    /// A different, explicitly transient response breaks the consecutive
    /// account-unavailable episode. It also advances the verdict generation so
    /// an older account path suspended in fallback teardown cannot re-arm it.
    @discardableResult
    private func endAccountUnavailableEpisodeForTransientFailure() -> Bool {
        guard Self.transientFailureEndsAccountEpisode(
            currentState: currentAuthState,
            hasEpisodeStart: firstAccountUnavailableAt != nil
        ) else { return false }
        _ = nextAuthGeneration()
        currentAuthState = .unknown
        if lastPublishedAuthState == .accountUnavailable {
            lastPublishedAuthState = .unknown
        }
        cancelAccountUnavailableEscalation()
        return true
    }

    private func cancelAccountUnavailableEscalation(clearEpisode: Bool = true) {
        accountUnavailableEscalationTask?.cancel()
        accountUnavailableEscalationTask = nil
        if clearEpisode { firstAccountUnavailableAt = nil }
    }

    /// Fires at `first401At + expiredEscalationThreshold`: re-publishes the already
    /// verified `.expired` verdict so the banner escalates on schedule instead of
    /// waiting for the next (minutes-away, or credential-gated) failed poll. No
    /// network fetch, no CLI subprocess — publication only. Bails out silently if
    /// the episode closed (a success cleared `first401At`) or a newer classification
    /// replaced the internal `.expired` verdict while the timer slept.
    private func fireExpiredEscalation() {
        expiredEscalationTask = nil
        guard shouldRun, let first401At, currentAuthState == .expired else { return }
        if Self.cachedRejectionDisplayState(.expired, cacheUntil: servedRejectedCacheUntil) != .expired {
            scheduleExpiredEscalation(firstAt: first401At)
            return
        }
        // A poll that published the calm `.idle` verdict cancels this timer, but
        // guard against the armed-then-idled race: the idle surface must never be
        // clobbered by a late banner for the same lapsed token.
        guard lastPublishedAuthState != .idle else { return }
        guard Self.shouldEscalateExpired(first401At: first401At, now: Date(),
                                         threshold: Self.expiredEscalationThreshold) else { return }
        os_log("ClaudeOAuth: expired-escalation timer fired — publishing .expired banner",
               log: log, type: .info)
        // Mirrors the escalated `expiredPublication` emit in `classifyAndPublishAuthState`
        // exactly: authState `.expired`, no caption (the banner speaks for itself),
        // legacy bools all false, not caption-only.
        lastPublishedAuthState = .expired
        availabilityHandler?(ClaudeServiceAvailability(
            cliUnavailable: false,
            tmuxUnavailable: false,
            loginRequired: false,
            setupRequired: false,
            setupHint: nil,
            authState: .expired,
            transientReason: nil,
            clearsTransientReason: true,
            captionOnly: false
        ))
    }

    /// Throttled authoritative `claude auth status` probe for the SUCCESS path.
    /// Re-probes at most once per `cliStatusReprobeInterval` (15 min); between
    /// probes returns the cached value; `.unknown` until the first probe. The
    /// probe is subprocess-based but async/cooperative (never blocks the actor),
    /// and it never reports a confident `.signedOut` on ambiguity/timeout.
    private func throttledClaudeAuthStatus() async -> CLIAuthStatus {
        let now = Date()
        if Self.shouldReprobe(lastAt: cliStatusCache?.at, now: now, interval: Self.cliStatusReprobeInterval) {
            let status = await oauth.probeCLI()
            cliStatusCache = (status, now)
            return status
        }
        return cliStatusCache?.status ?? .unknown
    }

    private func scheduleOAuthRetry() {
        let now = Date()
        if Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: now) {
            os_log("ClaudeOAuth: preserving server-directed rate-limit retry schedule",
                   log: log, type: .info)
            return
        }
        let plan = Self.oauthRetryPlan(
            usingTmuxFallback: usingTmuxFallback,
            startedAt: startedAt,
            now: now,
            failureCount: oauthFailureCount,
            visible: visible
        )

        switch plan {
        case .coldStart(let delay):
            os_log("ClaudeOAuth: cold-start retry in %.0fs", log: log, type: .info, delay)
            scheduleOAuthRefresh(delay: delay)
        case .timed(let delay):
            os_log("ClaudeOAuth: visible failure retry in %.0fs", log: log, type: .info, delay)
            scheduleOAuthRefresh(delay: delay)
        case .credentialWatch:
            // Hidden surfaces avoid background network churn; they wake when credentials change
            // or when the strip/menu/Cockpit becomes visible again.
            os_log("ClaudeOAuth: entering credential-gated retry mode", log: log, type: .info)
            startCredentialWatch()
        }
    }

    static func shouldPreserveRateLimitRetry(deadline: Date?, now: Date) -> Bool {
        deadline.map { $0 > now } ?? false
    }

    static func oauthRetryPlan(usingTmuxFallback: Bool,
                               startedAt: Date?,
                               now: Date,
                               failureCount: Int,
                               visible: Bool) -> OAuthRetryPlan {
        if !usingTmuxFallback,
           let startedAt,
           now.timeIntervalSince(startedAt) < Self.coldStartWindow,
           failureCount > 0,
           failureCount <= Self.coldStartRetryDelays.count {
            return .coldStart(delay: Self.coldStartRetryDelays[failureCount - 1])
        }

        if visible {
            return .timed(delay: Self.visibleFailureRetryInterval)
        }

        return .credentialWatch
    }

    static func shouldRetryOAuthOnVisibleTransition(wasVisible: Bool,
                                                    visible: Bool,
                                                    mode: ClaudeUsageMode,
                                                    rateLimitRetryDeadline: Date? = nil,
                                                    now: Date = Date()) -> Bool {
        guard !wasVisible && visible else { return false }
        if let rateLimitRetryDeadline, rateLimitRetryDeadline > now {
            return false
        }
        switch mode {
        case .auto, .oauthOnly:
            return true
        case .tmuxOnly, .webOnly:
            return false
        }
    }

    private nonisolated static func normalizedOAuthSnapshot(_ raw: ClaudeOAuthRawUsageResponse,
                                                            bodyHash: String,
                                                            fromCache: Bool,
                                                            fetchedAt: Date) -> ClaudeLimitSnapshot? {
        guard var snapshot = ClaudeUsageNormalizer.normalize(raw, bodyHash: bodyHash, fetchedAt: fetchedAt) else {
            return nil
        }
        if fromCache { snapshot.source = .cachedOAuth }
        return snapshot
    }

    private nonisolated static func cachedSource(for source: ClaudeUsageSource) -> ClaudeUsageSource {
        switch source {
        case .oauthEndpoint, .cachedOAuth:
            return .cachedOAuth
        case .webEndpoint, .cachedWeb:
            return .cachedWeb
        case .tmuxUsage:
            return .tmuxUsage
        case .unavailable:
            return .unavailable
        }
    }

    private func wakeOAuthForVisibleTransition() {
        // Visibility should wake credential-gated failures, but not cancel a server-imposed 429 backoff.
        if let deadline = oauthRateLimitRetryDeadline, deadline > Date() {
            os_log("ClaudeOAuth: preserving rate-limit retry deadline while becoming visible", log: log, type: .info)
            return
        }
        credentialWatchTask?.cancel()
        credentialWatchTask = nil
        scheduleOAuthRefresh(delay: 0)
    }

    // MARK: - Credential Watch

    func oauthCredentialsChanged() async {
        await performOAuthFetch(reloadCredential: true)
    }

    private func startCredentialWatch() {
        credentialWatchTask?.cancel()
        guard shouldRun else { return }

        credentialWatchTask = Task {
            let fp = await self.credentialWatcher.capture()
            self.lastFailureFingerprint = fp

            while self.shouldRun {
                do {
                    try await Task.sleep(nanoseconds: UInt64(Self.credentialWatchInterval * 1_000_000_000))
                } catch { return }
                guard self.shouldRun else { return }

                if await self.credentialWatcher.hasChanged(since: fp) {
                    guard !Task.isCancelled, self.shouldRun else { return }
                    os_log("ClaudeOAuth: credential change detected, retrying OAuth", log: log, type: .info)
                    self.credentialWatchTask = nil
                    // Credentials changed on disk — drop the cached token so the
                    // retry uses the freshly written one (e.g. after re-auth).
                    await self.oauthCredentialsChanged()
                    return
                }

            }
        }
    }

    // MARK: - Web API Path

    private func scheduleWebRefresh(delay: TimeInterval) {
        webRefreshTask?.cancel()
        guard shouldRun else { return }

        webRefreshTask = refreshScheduler(delay) { [weak self] in
            await self?.performWebFetch()
        }
    }

    private func performWebFetch() async {
        guard shouldRun, usingWebFallback || mode == .webOnly else { return }
        let credentialOwner = ClaudeCredentialService.shared.currentOwner
        var requestOwner = credentialOwner
        let lifecycle = webLifecycleGeneration
        guard !webFetchInFlight else {
            webRefetchQueued = true
            return
        }
        let webOnlyMode = mode == .webOnly
        webLease = ClaudeCredentialRequestLease(owner: credentialOwner, isEnabled: {
            webOnlyMode || UserDefaults.standard.bool(forKey: PreferencesKey.claudeWebApiEnabled)
        })
        webFetchInFlight = true
        webFetchGeneration &+= 1
        let fetchGeneration = webFetchGeneration
        defer {
            if fetchGeneration == webFetchGeneration {
                webFetchInFlight = false
                if webRefetchQueued {
                    webRefetchQueued = false
                    scheduleWebRefresh(delay: 0)
                }
            }
        }

        // PRIMARY web source: the user's manually-pasted claude.ai session cookie.
        // It's the only durable option on macOS 14/15 (Safari no longer exposes the
        // live cookie to apps), needs no Full Disk Access, and never scrapes. The
        // Safari-file reader below is kept ONLY as a legacy fallback for anyone it
        // still works for.
        let sessionKey: String
        let usingManualCookie: Bool
        let credential: ClaudeCredentialService.Credential
        do { credential = try await ClaudeCredentialService.shared.read() }
        catch {
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            publishWebTransientReason("The saved cookie could not be read from Keychain.", owner: requestOwner)
            scheduleWebRefresh(delay: Self.refreshInterval)
            return
        }
        guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
        if let manual = credential.value {
            sessionKey = manual
            usingManualCookie = true
        } else {
            usingManualCookie = false
            let cookieOutcome = await webCookieResolver.resolveDetailed()
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            switch cookieOutcome {
            case .found(let resolved):
                sessionKey = resolved.sessionKey
            case .permissionDenied:
                // TCC blocked the Safari cookie read — retrying can't fix this; the
                // user must grant Full Disk Access. Say so on the surface (calm
                // caption, never an auth banner) instead of dying as a log line.
                os_log("ClaudeOAuth: web API — Safari cookie read denied (needs Full Disk Access)",
                       log: log, type: .info)
                publishWebTransientReason(Self.webNeedsFullDiskAccessReason, owner: requestOwner)
                await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: "cookie read permission denied")
                return
            case .cookieExpired:
                // A claude.ai sessionKey WAS present but has expired — the user must
                // sign in again (or paste a fresh cookie). Distinct remedy from a
                // missing session, so it gets its own caption.
                os_log("ClaudeOAuth: web API — Safari claude.ai session cookie expired", log: log, type: .info)
                publishWebTransientReason(Self.webSessionExpiredReason, owner: requestOwner)
                await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: "claude.ai session cookie expired")
                return
            case .storeMissing, .validStoreNoCookie, .unsupportedFormat, .malformedRecord:
                // No usable claude.ai session in Safari. On macOS 14/15 this is the
                // normal state even for a signed-in user (the live cookie moved to a
                // store apps can't read), so point the user at the durable path — a
                // pasted session cookie — rather than telling them to sign in again.
                os_log("ClaudeOAuth: web API — no readable claude.ai session (%{public}@)",
                       log: log, type: .info, String(describing: cookieOutcome))
                publishWebTransientReason(Self.webNoSafariSessionReason, owner: requestOwner)
                await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: "no claude.ai session available")
                return
            }
        }

        do {
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            let owner = usingManualCookie ? credential.owner
                : try ClaudeCredentialService.shared.registerLegacyCredential(sessionKey, after: credential.owner)
            requestOwner = owner
            let webOnly = mode == .webOnly
            let lease = ClaudeCredentialRequestLease(owner: owner, isEnabled: {
                webOnly || UserDefaults.standard.bool(forKey: PreferencesKey.claudeWebApiEnabled)
            })
            webLease = lease
            let (raw, bodyHash, fromCache, fetchedAt) = try await webUsageClient.fetch(sessionKey: sessionKey, owner: owner, lease: lease)
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            guard var snapshot = ClaudeWebUsageNormalizer.normalize(raw, bodyHash: bodyHash, fetchedAt: fetchedAt) else {
                os_log("ClaudeOAuth: web normalizer returned nil", log: log, type: .error)
                await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: "empty web payload")
                return
            }
            snapshot.ownership = owner
            snapshot.requestLease = lease
            if fromCache { snapshot.source = .cachedWeb }
            snapshot = await mergeMissingFiveHourWindowIfNeeded(snapshot)
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }

            webFailureCount = 0
            publish(snapshot)
            await store.save(snapshot)
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            // Clear any lingering cause caption on a healthy web fetch — in
            // webOnly mode no OAuth emit ever would, and in auto mode a serving
            // web fallback supersedes stale degradation captions (it MAY also
            // clear an unrelated OAuth-origin advisory; acceptable — data is
            // flowing). Caption-only: the auth banner and legacy bools are
            // someone else's state.
            availabilityHandler?(ClaudeServiceAvailability(
                cliUnavailable: false, tmuxUnavailable: false,
                transientReason: nil, clearsTransientReason: true, captionOnly: true,
                credentialOwner: owner, requestLease: lease))
            os_log("ClaudeOAuth: web API fetch succeeded (fromCache=%{public}@)",
                   log: log, type: .info, fromCache ? "true" : "false")
            scheduleWebRefresh(delay: Self.refreshInterval)

        } catch is CancellationError {
            return
        } catch ClaudeOAuthUsageClientError.rateLimited(let retryAfter) {
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle),
                  ClaudeCredentialService.shared.isCurrentWebOwner(requestOwner) else { return }
            let delay = retryAfter + 10
            os_log("ClaudeOAuth: web API rate limited, retry in %.0fs", log: log, type: .info, delay)
            scheduleWebRefresh(delay: delay)
        } catch ClaudeOAuthUsageClientError.unauthorized {
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle),
                  ClaudeCredentialService.shared.isCurrentWebOwner(requestOwner) else { return }
            os_log("ClaudeOAuth: web API 401, invalidating cookie and org caches", log: log, type: .info)
            await webUsageClient.invalidateOrgId()
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            if usingManualCookie {
                // The pasted cookie no longer authenticates — it can't be
                // refreshed, so tell the user to paste a fresh one rather than
                // silently retrying the dead token.
                publishWebTransientReason(Self.webSessionExpiredReason, owner: requestOwner)
            } else {
                await webCookieResolver.invalidateCache()
            }
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle) else { return }
            await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: "401 unauthorized")
        } catch {
            guard webRequestIsCurrent(credentialOwner, lifecycle: lifecycle),
                  ClaudeCredentialService.shared.isCurrentWebOwner(requestOwner) else { return }
            os_log("ClaudeOAuth: web API error: %{public}@", log: log, type: .error, error.localizedDescription)
            await handleWebFailure(owner: requestOwner, manualOwner: credentialOwner, lifecycle: lifecycle, reason: error.localizedDescription)
        }
    }

    private func webRequestIsCurrent(_ owner: String, lifecycle: UInt64) -> Bool {
        shouldRun && !Task.isCancelled && lifecycle == webLifecycleGeneration
            && ClaudeCredentialService.shared.isCurrent(owner)
            && (mode == .webOnly || (usingWebFallback && webApiEnabled))
    }

    private func handleWebFailure(owner: String, manualOwner: String, lifecycle: UInt64, reason: String) async {
        guard webRequestIsCurrent(manualOwner, lifecycle: lifecycle),
              ClaudeCredentialService.shared.isCurrentWebOwner(owner) else { return }
        webFailureCount += 1
        os_log("ClaudeOAuth: web failure #%d: %{public}@", log: log, type: .info, webFailureCount, reason)

        if webFailureCount >= 3, mode == .auto, !usingTmuxFallback {
            os_log("ClaudeOAuth: web API failed %d times, activating tmux fallback",
                   log: log, type: .info, webFailureCount)
            await activateTmuxFallback(reason: "web API failure #\(webFailureCount)", webOwner: owner, lifecycle: lifecycle)
            guard webRequestIsCurrent(manualOwner, lifecycle: lifecycle),
                  ClaudeCredentialService.shared.isCurrentWebOwner(owner) else { return }
        }
        // Keep the web loop alive unless tmux ACTUALLY took over (activation is
        // usually suppressed: auth-gated or opt-in OFF). The old code stopped
        // rescheduling after the tmux handoff attempt, stranding
        // `usingWebFallback` with no timer — the web path never retried again,
        // even after the user fixed the cause (granted Full Disk Access /
        // signed in at claude.ai). When tmux did take over, OAuth recovery
        // tears it down and web re-arms via the normal fallback activation.
        if !usingTmuxFallback {
            scheduleWebRefresh(delay: Self.refreshInterval)
        }
    }

    /// A non-serving fallback cannot replace the active OAuth 429 cause. Web
    /// recovery is authoritative only after it publishes a usable live snapshot;
    /// until then Quota Meter must keep the server-directed rate-limit episode.
    private func publishWebTransientReason(_ reason: String, owner: String) {
        guard ClaudeCredentialService.shared.isCurrentWebOwner(owner) else { return }
        if Self.shouldPreserveRateLimitRetry(deadline: oauthRateLimitRetryDeadline, now: Date()) {
            os_log("ClaudeOAuth: preserving OAuth rate-limit reason over failed web fallback",
                   log: log, type: .info)
            return
        }
        availabilityHandler?(ClaudeServiceAvailability(
            cliUnavailable: false,
            tmuxUnavailable: false,
            transientReason: reason,
            captionOnly: true,
            credentialOwner: owner, requestLease: webLease
        ))
    }

    // MARK: - Tmux Fallback

    /// Publish an auth verdict through the availability channel so a suppressed or
    /// aborted probe raises the banner instead of failing silently (P4 Task 12).
    private func emitAuthAvailability(_ state: UsageAuthState) {
        // Idle-aware remap — see `effectiveEmitState` (pure, tested).
        let verdict = Self.effectiveEmitState(state, lastPublished: lastPublishedAuthState)
        let effective = Self.cachedRejectionDisplayState(verdict, cacheUntil: servedRejectedCacheUntil) ?? verdict
        lastPublishedAuthState = effective
        availabilityHandler?(ClaudeServiceAvailability(
            cliUnavailable: effective == .cliNotInstalled,
            tmuxUnavailable: false,
            loginRequired: effective == .signedOut,
            setupRequired: false,
            setupHint: nil,
            authState: effective,
            clearsTransientReason: effective.isAlarming))
    }

    private func activateTmuxFallback(reason: String, webOwner: String? = nil, lifecycle: UInt64? = nil) async {
        let capturedLifecycle = lifecycle ?? lifecycleGeneration
        let isWebRequest = webOwner != nil
        guard shouldRun, capturedLifecycle == (isWebRequest ? webLifecycleGeneration : lifecycleGeneration), !Task.isCancelled,
              webOwner.map({ ClaudeCredentialService.shared.isCurrentWebOwner($0) }) ?? true else { return }
        if Self.shouldSuppressTmuxFallback(currentAuthState) {
            os_log("ClaudeOAuth: suppressing tmux fallback (auth state %{public}@)",
                   log: log, type: .info, String(describing: currentAuthState))
            if !Self.shouldPublishSuppressedTmuxAuth(
                currentAuthState,
                lastPublished: lastPublishedAuthState
            ) {
                // The internal state suppresses an interactive CLI probe from the
                // first failure, but the loud state is owned by the 90s timer.
                return
            }
            // Don't fail silently: publish the verdict so the banner explains why.
            // A .tmuxOnly signed-out/expired user would otherwise get no probe AND
            // no banner (P4 Task 12).
            emitAuthAvailability(currentAuthState)
            return
        }
        guard tmuxAdapter == nil else { return }
        // I1: at a signed-out cold start (no cached data) or during the transition
        // window, `currentAuthState` may still be `.unknown` because the classifier's
        // debounce hasn't flipped it to `.signedOut` yet — so the guard above passes and
        // the probe would spawn and hang on the login screen. Consult the throttled
        // AUTHORITATIVE status probe as an immediate backstop: it never false-fires
        // `.signedOut`, so suppressing on a definitive signed-out / cli-missing here is
        // safe. The debounce still governs only the loud banner.
        let cli = await throttledClaudeAuthStatus()
        guard shouldRun, capturedLifecycle == (isWebRequest ? webLifecycleGeneration : lifecycleGeneration), !Task.isCancelled,
              webOwner.map({ ClaudeCredentialService.shared.isCurrentWebOwner($0) }) ?? true else { return }
        if cli == .signedOut || cli == .cliMissing {
            os_log("ClaudeOAuth: suppressing tmux fallback (authoritative probe %{public}@)",
                   log: log, type: .info, String(describing: cli))
            emitAuthAvailability(cli == .signedOut ? .signedOut : .cliNotInstalled)
            return
        }
        // Re-check after the probe await: a concurrent (reentrant) activation may have
        // created the adapter while we were suspended above, and creating a second one
        // would leak the first. This is the actor-reentrancy sibling of the I2 guard.
        guard tmuxAdapter == nil else { return }
        // P4 Task 14: the auto-mode interactive fallback is opt-in (default OFF) —
        // it's the browser/ban-risk path. Checked AFTER the suppression guards above
        // so a signed-out/expired user still gets the banner emit (Task 12). tmuxOnly
        // mode and the manual double-click hard probe are unaffected.
        let optIn = UserDefaults.standard.bool(forKey: PreferencesKey.claudeTmuxAutoFallbackOptIn)
        guard Self.tmuxFallbackPermitted(mode: mode, optIn: optIn) else {
            os_log("ClaudeOAuth: auto-mode tmux fallback disabled (opt-in off)", log: log, type: .info)
            return
        }
        os_log("ClaudeOAuth: activating tmux fallback: %{public}@", log: log, type: .info, reason)
        usingTmuxFallback = true

        let adapter = ClaudeTmuxUsageFallbackAdapter()
        self.tmuxAdapter = adapter

        let handler = self.snapshotHandler
        let availHandler = self.availabilityHandler

        await adapter.start(
            handler: { snap in
                handler?(snap)
                Task { await self.recordExternalSnapshot(snap) }
            },
            availabilityHandler: { a in availHandler?(a) }
        )
        if tmuxAdapter === adapter {
            forwardTmuxVisibility()
        }
    }

    private func forwardTmuxVisibility() {
        guard let adapter = tmuxAdapter else { return }
        let context = visibilityContext
        let previousUpdate = tmuxVisibilityUpdateTask
        tmuxVisibilityUpdateTask = Task { [weak self] in
            await previousUpdate?.value
            guard await self?.tmuxAdapter === adapter else { return }
            await adapter.setVisibility(
                menuVisible: context.menuVisible,
                stripVisible: context.stripVisible,
                appIsActive: context.appIsActive
            )
        }
    }

    private func deactivateTmuxFallback() async {
        guard let adapter = tmuxAdapter else { return }
        os_log("ClaudeOAuth: deactivating tmux fallback", log: log, type: .info)
        await adapter.stop()
        tmuxAdapter = nil
        usingTmuxFallback = false
    }

    // MARK: - Diagnostics

    func currentSourceDescription() -> String {
        if usingTmuxFallback { return "tmux" }
        switch mode {
        case .tmuxOnly: return "tmux"
        case .oauthOnly: return "OAuth only"
        case .webOnly: return "Web API"
        case .auto:
            if usingWebFallback { return "Web API (OAuth fallback)" }
            if let snap = lastOAuthSnapshot { return "\(snap.source) / \(snap.health)" }
            return "OAuth (no data)"
        }
    }

    func currentHealthDescription() -> String {
        if usingTmuxFallback { return "fallback" }
        if usingWebFallback { return "web fallback" }
        if oauthFailureCount >= 1 { return "degraded" }
        return lastOAuthSnapshot != nil ? "live" : "pending"
    }

    func diagnosticsSnapshot() -> String {
        var lines = """
        mode: \(mode.rawValue)
        usingTmuxFallback: \(usingTmuxFallback)
        usingWebFallback: \(usingWebFallback)
        webApiEnabled: \(webApiEnabled)
        webFailureCount: \(webFailureCount)
        oauthFailureCount: \(oauthFailureCount)
        credentialWatchActive: \(credentialWatchTask != nil)
        lastOAuthSnapshotAge: \(lastOAuthSnapshot.map { String(format: "%.0fs", Date().timeIntervalSince($0.fetchedAt)) } ?? "n/a")
        visible: \(visible)
        """
        if let raw = lastRawOAuthPayload {
            lines += "\n\n--- raw OAuth payload ---\n\(raw)"
        }
        return lines
    }

    /// Persist a snapshot produced outside the normal OAuth/tmux loop (e.g., hard probe).
    func saveSnapshot(_ snapshot: ClaudeLimitSnapshot) async {
        await recordExternalSnapshot(snapshot)
    }

#if DEBUG
    nonisolated static func normalizedOAuthSnapshotForTesting(_ raw: ClaudeOAuthRawUsageResponse,
                                                              bodyHash: String,
                                                              fromCache: Bool,
                                                              fetchedAt: Date) -> ClaudeLimitSnapshot? {
        normalizedOAuthSnapshot(raw, bodyHash: bodyHash, fromCache: fromCache, fetchedAt: fetchedAt)
    }
#endif

    // MARK: - Private

    private func mergeMissingFiveHourWindowIfNeeded(_ snapshot: ClaudeLimitSnapshot) async -> ClaudeLimitSnapshot {
        if let merged = Self.mergeMissingFiveHourWindow(incoming: snapshot, previous: lastOAuthSnapshot, now: Date()) {
            return merged
        }
        guard let persisted = await store.load() else { return snapshot }
        return Self.mergeMissingFiveHourWindow(incoming: snapshot, previous: persisted, now: Date()) ?? snapshot
    }

    private func recordExternalSnapshot(_ snapshot: ClaudeLimitSnapshot) async {
        var snapshot = snapshot
        if snapshot.source == .tmuxUsage { snapshot.ownership = tmuxOwner }
        guard snapshotIsCurrent(snapshot) else { return }
        lastOAuthSnapshot = snapshot
        await store.save(snapshot)
    }

    private func publish(_ snapshot: ClaudeLimitSnapshot) {
        guard shouldRun, snapshotIsCurrent(snapshot) else { return }
        snapshotHandler?(snapshot)
    }

    nonisolated static func oauthOwner(_ token: String) -> String {
        "oauth:" + SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension ClaudeUsageSourceManager {
    nonisolated static func mergeMissingFiveHourWindow(incoming: ClaudeLimitSnapshot,
                                                       previous: ClaudeLimitSnapshot?,
                                                       now: Date = Date()) -> ClaudeLimitSnapshot? {
        guard incoming.fiveHourResetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard let previous,
              let owner = incoming.ownership, previous.ownership == owner,
              previous.fiveHourUsedRatio != nil,
              !previous.fiveHourResetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              previous.health != .failed,
              now.timeIntervalSince(previous.fetchedAt) < 30 * 60,
              let previousReset = UsageResetText.resetDate(
                kind: "5h",
                source: .claude,
                raw: previous.fiveHourResetText,
                now: previous.fetchedAt
              ),
              previousReset > now else {
            return nil
        }

        var merged = incoming
        merged.fiveHourUsedRatio = previous.fiveHourUsedRatio
        merged.fiveHourResetText = previous.fiveHourResetText
        return merged
    }
}
