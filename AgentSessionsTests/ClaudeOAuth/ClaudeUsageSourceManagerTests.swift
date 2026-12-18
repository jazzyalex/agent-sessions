import XCTest
@testable import AgentSessions

final class ClaudeUsageSourceManagerTests: XCTestCase {

    /// Shared temp-file store so no test manager falls back to the real
    /// ~/Library/Application Support path via `init(store:)`'s default argument.
    /// `start()` can persist a live fetch (save() at lines 401/876/1059), so a
    /// default-store manager would write real user data during the suite.
    private var tempStoreURL: URL!

    override func setUp() {
        super.setUp()
        tempStoreURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_claude_usage_mgr_\(UUID().uuidString).json")
    }

    override func tearDown() {
        if let url = tempStoreURL {
            try? FileManager.default.removeItem(at: url)
        }
        tempStoreURL = nil
        super.tearDown()
    }

    /// Build a manager backed by the per-test temp store (never the real path).
    private func makeManager(store: ClaudeUsageSnapshotStore? = nil) -> ClaudeUsageSourceManager {
        ClaudeUsageSourceManager(
            store: store ?? ClaudeUsageSnapshotStore(fileURL: tempStoreURL),
            oauthOwnerResolver: { "oauth:test-account" },
            refreshScheduler: { _, _ in nil }
        )
    }

    // MARK: - Mode switching

    func testInit_tmuxOnlyMode_doesNotAttemptOAuth() async {
        var deliveredSnapshots: [ClaudeLimitSnapshot] = []
        let mgr = makeManager()

        await mgr.start(
            mode: .tmuxOnly,
            handler: { snap in deliveredSnapshots.append(snap) },
            availabilityHandler: { _ in }
        )

        // tmuxOnly mode activates tmux adapter, not OAuth
        let diagnostics = await mgr.currentSourceDescription()
        XCTAssertEqual(diagnostics, "tmux")

        await mgr.stop()
    }

    func testDiagnosticsSnapshot_returnsNonEmpty() async {
        let mgr = makeManager()
        await mgr.start(
            mode: .auto,
            handler: { _ in },
            availabilityHandler: { _ in }
        )
        let diag = await mgr.diagnosticsSnapshot()
        XCTAssertFalse(diag.isEmpty)
        XCTAssertTrue(diag.contains("mode:"))
        await mgr.stop()
    }

    func testStop_canBeCalledMultipleTimes() async {
        let mgr = makeManager()
        await mgr.start(mode: .auto, handler: { _ in }, availabilityHandler: { _ in })
        await mgr.stop()
        await mgr.stop() // Should not crash
    }

    func testSetVisibility_doesNotCrash() async {
        let mgr = makeManager()
        await mgr.start(mode: .auto, handler: { _ in }, availabilityHandler: { _ in })
        await mgr.setVisibility(menuVisible: true, stripVisible: false, appIsActive: false)
        await mgr.setVisibility(menuVisible: false, stripVisible: true, appIsActive: true)
        await mgr.setVisibility(menuVisible: false, stripVisible: false, appIsActive: false)
        await mgr.stop()
    }

    // MARK: - Auto mode health description

    func testHealthDescription_noData_returnsPending() async {
        let mgr = makeManager()
        // Don't start — just check initial state directly
        let health = await mgr.currentHealthDescription()
        XCTAssertEqual(health, "pending")
    }

    func testCurrentSourceDescription_oauthOnlyMode() async {
        let mgr = makeManager()
        await mgr.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        let source = await mgr.currentSourceDescription()
        // oauthOnly without successful fetch
        XCTAssertTrue(source.contains("OAuth"))
        await mgr.stop()
    }

    // MARK: - Rate limit error

    /// The rateLimited error case must carry the retryAfter value through unchanged.
    /// This is the contract that ClaudeUsageSourceManager relies on to schedule
    /// the correct backoff delay without touching oauthFailureCount.
    func testRateLimitedError_preservesRetryAfterValue() {
        let err = ClaudeOAuthUsageClientError.rateLimited(retryAfter: 1255)
        if case .rateLimited(let t) = err {
            XCTAssertEqual(t, 1255, accuracy: 0.001)
        } else {
            XCTFail("Expected .rateLimited case")
        }
    }

    /// Distinct from generic httpError — source manager pattern-matches on the
    /// specific case, so it must not be conflated with other HTTP errors.
    func testRateLimitedError_isDistinctFromHttpError() {
        let rateLimited = ClaudeOAuthUsageClientError.rateLimited(retryAfter: 60)
        let httpError   = ClaudeOAuthUsageClientError.httpError(429)
        // They must be distinct cases (different behavior in source manager)
        if case .rateLimited = rateLimited {} else { XCTFail("Expected .rateLimited") }
        if case .httpError   = httpError   {} else { XCTFail("Expected .httpError") }
    }

    // MARK: - Web API mode

    func testWebOnlyMode_doesNotAttemptOAuth() async {
        let mgr = makeManager()
        await mgr.start(mode: .webOnly, handler: { _ in }, availabilityHandler: { _ in })
        let source = await mgr.currentSourceDescription()
        XCTAssertTrue(source.contains("Web API"), "webOnly mode should report Web API source, got: \(source)")
        await mgr.stop()
    }

    func testAutoMode_credentialGating_diagnosticsReflectWatchState() async {
        let mgr = makeManager()
        await mgr.start(mode: .auto, handler: { _ in }, availabilityHandler: { _ in })
        // Give a brief moment for OAuth attempt to fail and enter credential-gated mode
        try? await Task.sleep(nanoseconds: 200_000_000)
        let diag = await mgr.diagnosticsSnapshot()
        XCTAssertTrue(diag.contains("credentialWatchActive"))
        XCTAssertTrue(diag.contains("oauthFailureCount"))
        await mgr.stop()
    }

    func testOAuthRetryPlan_hiddenAfterColdStartUsesCredentialWatch() {
        let started = Date(timeIntervalSince1970: 1_000)
        let plan = ClaudeUsageSourceManager.oauthRetryPlan(
            usingTmuxFallback: false,
            startedAt: started,
            now: started.addingTimeInterval(120),
            failureCount: 1,
            visible: false
        )

        XCTAssertEqual(plan, .credentialWatch)
    }

    func testOAuthRetryPlan_visibleAfterColdStartKeepsTimedRetryAlive() {
        let started = Date(timeIntervalSince1970: 1_000)
        let plan = ClaudeUsageSourceManager.oauthRetryPlan(
            usingTmuxFallback: false,
            startedAt: started,
            now: started.addingTimeInterval(120),
            failureCount: 1,
            visible: true
        )

        XCTAssertEqual(plan, .timed(delay: 3 * 60))
    }

    func testOAuthRetryPlan_coldStartStillUsesFastRetry() {
        let started = Date(timeIntervalSince1970: 1_000)
        let plan = ClaudeUsageSourceManager.oauthRetryPlan(
            usingTmuxFallback: false,
            startedAt: started,
            now: started.addingTimeInterval(30),
            failureCount: 2,
            visible: true
        )

        XCTAssertEqual(plan, .coldStart(delay: 30))
    }

    func testVisibleTransitionRetriesOAuthForAutoModeEvenAfterTmuxFallback() {
        XCTAssertTrue(
            ClaudeUsageSourceManager.shouldRetryOAuthOnVisibleTransition(
                wasVisible: false,
                visible: true,
                mode: .auto
            )
        )
    }

    func testVisibleTransitionDoesNotRetryOAuthForTmuxOnlyMode() {
        XCTAssertFalse(
            ClaudeUsageSourceManager.shouldRetryOAuthOnVisibleTransition(
                wasVisible: false,
                visible: true,
                mode: .tmuxOnly
            )
        )
    }

    func testAlreadyVisibleTransitionDoesNotRetryOAuth() {
        XCTAssertFalse(
            ClaudeUsageSourceManager.shouldRetryOAuthOnVisibleTransition(
                wasVisible: true,
                visible: true,
                mode: .auto
            )
        )
    }

    func testVisibleTransitionDoesNotRetryOAuthDuringRateLimitBackoff() {
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertFalse(
            ClaudeUsageSourceManager.shouldRetryOAuthOnVisibleTransition(
                wasVisible: false,
                visible: true,
                mode: .auto,
                rateLimitRetryDeadline: now.addingTimeInterval(60),
                now: now
            )
        )
    }

    func testVisibleTransitionRetriesOAuthAfterRateLimitBackoffExpires() {
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertTrue(
            ClaudeUsageSourceManager.shouldRetryOAuthOnVisibleTransition(
                wasVisible: false,
                visible: true,
                mode: .auto,
                rateLimitRetryDeadline: now.addingTimeInterval(-1),
                now: now
            )
        )
    }

    func testAutoMode_webApiFallback_stateTrackedInDiagnostics() async {
        let mgr = makeManager()
        await mgr.start(mode: .auto, handler: { _ in }, availabilityHandler: { _ in })
        let diag = await mgr.diagnosticsSnapshot()
        XCTAssertTrue(diag.contains("usingWebFallback"))
        XCTAssertTrue(diag.contains("webApiEnabled"))
        XCTAssertTrue(diag.contains("webFailureCount"))
        await mgr.stop()
    }

    // MARK: - Cold-start restore

    /// On start, a recently-saved snapshot must be published immediately so the
    /// UI has data before the first live fetch completes.
    func testColdStart_restoresCachedSnapshotWithNonFailedHealth() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_claude_usage_\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: tempURL) }

        let store = ClaudeUsageSnapshotStore(fileURL: tempURL)
        let seed = ClaudeLimitSnapshot(
            fetchedAt: Date().addingTimeInterval(-30),
            source: .oauthEndpoint,
            health: .live,
            fiveHourUsedRatio: 0.4,
            fiveHourResetText: "",
            weeklyUsedRatio: 0.2,
            weeklyResetText: "",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: nil,
            ownership: "oauth:test-account"
        )
        await store.save(seed)

        var delivered: [ClaudeLimitSnapshot] = []
        let mgr = makeManager(store: store)
        await mgr.start(
            mode: .auto,
            handler: { snap in delivered.append(snap) },
            availabilityHandler: { _ in }
        )
        try? await Task.sleep(nanoseconds: 100_000_000)
        await mgr.stop()

        let restored = delivered.first
        XCTAssertNotNil(restored, "Cached snapshot should be published on cold start")
        XCTAssertEqual(restored?.source, .cachedOAuth)
        XCTAssertNotEqual(restored?.health, .failed)
        XCTAssertEqual(restored?.fetchedAt.timeIntervalSince1970 ?? 0, seed.fetchedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(restored?.fiveHourUsedRatio ?? 0, 0.4, accuracy: 0.001)
    }

    func testColdStart_rejectsUnownedTmuxSnapshot() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_claude_usage_\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: tempURL) }

        let store = ClaudeUsageSnapshotStore(fileURL: tempURL)
        let seed = ClaudeLimitSnapshot(
            fetchedAt: Date().addingTimeInterval(-30),
            source: .tmuxUsage,
            health: .live,
            fiveHourUsedRatio: 0.22,
            fiveHourResetText: "resets in 3h",
            weeklyUsedRatio: 0.03,
            weeklyResetText: "resets in 2d",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: nil
        )
        await store.save(seed)

        var delivered: [ClaudeLimitSnapshot] = []
        let mgr = makeManager(store: store)
        await mgr.start(
            mode: .auto,
            handler: { snap in delivered.append(snap) },
            availabilityHandler: { _ in }
        )
        try? await Task.sleep(nanoseconds: 100_000_000)
        await mgr.stop()

        XCTAssertTrue(delivered.isEmpty, "A legacy tmux snapshot without ownership must not be restored.")
    }

    func testColdStart_rejectsUnownedOAuthSnapshot() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_claude_usage_\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: tempURL) }

        let store = ClaudeUsageSnapshotStore(fileURL: tempURL)
        let seed = ClaudeLimitSnapshot(
            fetchedAt: Date().addingTimeInterval(-30),
            source: .oauthEndpoint,
            health: .live,
            fiveHourUsedRatio: 0.4,
            fiveHourResetText: "",
            weeklyUsedRatio: 0.2,
            weeklyResetText: "",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: nil
        )
        await store.save(seed)

        var delivered: [ClaudeLimitSnapshot] = []
        let mgr = makeManager(store: store)
        await mgr.start(mode: .auto, handler: { snap in delivered.append(snap) }, availabilityHandler: { _ in })
        await mgr.stop()

        XCTAssertTrue(delivered.isEmpty, "A legacy OAuth snapshot without ownership must not be restored.")
    }

    func testColdStart_rejectsWrongOAuthOwnerSnapshot() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_claude_usage_\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: tempURL) }

        let store = ClaudeUsageSnapshotStore(fileURL: tempURL)
        let seed = ClaudeLimitSnapshot(
            fetchedAt: Date().addingTimeInterval(-30),
            source: .oauthEndpoint,
            health: .live,
            fiveHourUsedRatio: 0.4,
            fiveHourResetText: "",
            weeklyUsedRatio: 0.2,
            weeklyResetText: "",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: nil,
            ownership: "oauth:other-account"
        )
        await store.save(seed)

        var delivered: [ClaudeLimitSnapshot] = []
        let mgr = makeManager(store: store)
        await mgr.start(mode: .auto, handler: { snap in delivered.append(snap) }, availabilityHandler: { _ in })
        await mgr.stop()

        XCTAssertTrue(delivered.isEmpty, "A snapshot from a different OAuth owner must not be restored.")
    }

    func testMergeMissingFiveHourWindowPreservesFreshSameOwnerWindow() {
        let now = ISO8601DateFormatter().date(from: "2026-06-23T01:31:00Z")!
        let owner = "oauth:test-account"
        let incoming = mergeIncomingSnapshot(now: now, owner: owner)
        let previous = mergePreviousSnapshot(fetchedAt: now.addingTimeInterval(-60), owner: owner)

        let merged = ClaudeUsageSourceManager.mergeMissingFiveHourWindow(
            incoming: incoming,
            previous: previous,
            now: now
        )

        XCTAssertEqual(merged?.fiveHourUsedRatio ?? 0, 0.24, accuracy: 0.001)
        XCTAssertEqual(merged?.fiveHourResetText, "11:20pm (America/Los_Angeles)")
        XCTAssertEqual(merged?.weeklyUsedRatio ?? 0, incoming.weeklyUsedRatio ?? -1, accuracy: 0.001)
        XCTAssertEqual(merged?.weeklyResetText, incoming.weeklyResetText)
    }

    func testMergeMissingFiveHourWindowRejectsExpiredSameOwnerWindow() {
        let now = ISO8601DateFormatter().date(from: "2026-06-23T01:31:00Z")!
        let owner = "oauth:test-account"
        let incoming = mergeIncomingSnapshot(now: now, owner: owner)
        let previous = mergePreviousSnapshot(fetchedAt: now.addingTimeInterval(-(31 * 60)), owner: owner)

        let merged = ClaudeUsageSourceManager.mergeMissingFiveHourWindow(
            incoming: incoming,
            previous: previous,
            now: now
        )

        XCTAssertNil(merged)
    }

    func testMergeMissingFiveHourWindowRejectsCrossOwnerWindow() {
        let now = ISO8601DateFormatter().date(from: "2026-06-23T01:31:00Z")!
        let incoming = mergeIncomingSnapshot(now: now, owner: "oauth:test-account")
        let previous = mergePreviousSnapshot(
            fetchedAt: now.addingTimeInterval(-60),
            owner: "oauth:other-account"
        )

        let merged = ClaudeUsageSourceManager.mergeMissingFiveHourWindow(
            incoming: incoming,
            previous: previous,
            now: now
        )

        XCTAssertNil(merged)
    }

    func testMergeMissingFiveHourWindowRejectsUnownedSnapshots() {
        let now = ISO8601DateFormatter().date(from: "2026-06-23T01:31:00Z")!
        let incoming = mergeIncomingSnapshot(now: now, owner: "oauth:test-account")
        let unownedPrevious = mergePreviousSnapshot(fetchedAt: now.addingTimeInterval(-60), owner: nil)
        let ownedPrevious = mergePreviousSnapshot(fetchedAt: now.addingTimeInterval(-60), owner: "oauth:test-account")
        let unownedIncoming = mergeIncomingSnapshot(now: now, owner: nil)

        let rejectedPrevious = ClaudeUsageSourceManager.mergeMissingFiveHourWindow(
            incoming: incoming,
            previous: unownedPrevious,
            now: now
        )
        let rejectedIncoming = ClaudeUsageSourceManager.mergeMissingFiveHourWindow(
            incoming: unownedIncoming,
            previous: ownedPrevious,
            now: now
        )

        XCTAssertNil(rejectedPrevious)
        XCTAssertNil(rejectedIncoming)
    }

    private func mergeIncomingSnapshot(now: Date, owner: String?) -> ClaudeLimitSnapshot {
        ClaudeLimitSnapshot(
            fetchedAt: now,
            source: .oauthEndpoint,
            health: .live,
            fiveHourUsedRatio: 0.0,
            fiveHourResetText: "",
            weeklyUsedRatio: 0.03,
            weeklyResetText: "2027-01-19T09:00:00Z",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: "oauth-weekly-only",
            ownership: owner
        )
    }

    private func mergePreviousSnapshot(fetchedAt: Date, owner: String?) -> ClaudeLimitSnapshot {
        ClaudeLimitSnapshot(
            fetchedAt: fetchedAt,
            source: .oauthEndpoint,
            health: .live,
            fiveHourUsedRatio: 0.24,
            fiveHourResetText: "11:20pm (America/Los_Angeles)",
            weeklyUsedRatio: 0.05,
            weeklyResetText: "Jun 28 at 5am (America/Los_Angeles)",
            weekOpusUsedRatio: nil,
            weekOpusResetText: nil,
            rawPayloadHash: nil,
            ownership: owner
        )
    }

    // MARK: - Success-path authoritative override (pure helpers)

    /// A healthy fetch NEVER alarms (verdict is always `.ok`): a signed-out CLI
    /// becomes a gentle caption — never a runway-hiding `.signedOut` — and every
    /// other status carries no caption.
    func testSuccessAdvisory() {
        XCTAssertEqual(ClaudeUsageSourceManager.successAdvisory(cli: .signedOut),
                       ClaudeUsageSourceManager.cliSignedOutAdvisory)
        XCTAssertNil(ClaudeUsageSourceManager.successAdvisory(cli: .signedIn))
        XCTAssertNil(ClaudeUsageSourceManager.successAdvisory(cli: .unknown))
        XCTAssertNil(ClaudeUsageSourceManager.successAdvisory(cli: .cliMissing))
    }

    /// Throttle predicate: never-probed (nil) → probe; older-than-interval →
    /// probe; within the interval → reuse cache.
    func testShouldReprobeThrottle() {
        let now = Date()
        XCTAssertTrue(ClaudeUsageSourceManager.shouldReprobe(lastAt: nil, now: now, interval: 120))
        XCTAssertTrue(ClaudeUsageSourceManager.shouldReprobe(lastAt: now.addingTimeInterval(-120), now: now, interval: 120))
        XCTAssertTrue(ClaudeUsageSourceManager.shouldReprobe(lastAt: now.addingTimeInterval(-121), now: now, interval: 120))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldReprobe(lastAt: now.addingTimeInterval(-119), now: now, interval: 120))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldReprobe(lastAt: now, now: now, interval: 120))
    }

    /// Regression for the wedge that only an app relaunch could clear: delegated
    /// CLI token refresh used to be a one-shot boolean latch, set on the first
    /// 401 and reset ONLY by a subsequent OAuth success. With an expired token +
    /// FDA-blocked web fallback, OAuth never succeeded, so the latch stayed true
    /// and the refresh that would have recovered the token (from a valid CLI) was
    /// never retried — for 9 hours, until relaunch built a fresh manager.
    ///
    /// The throttle must re-permit a refresh once the interval elapses, which a
    /// boolean latch structurally cannot express — that is the whole fix.
    func testDelegatedRefreshRethrottles_doesNotLatchOffUntilRelaunch() {
        let now = Date()
        let interval = ClaudeUsageSourceManager.delegatedRefreshRetryInterval

        // Never attempted this cycle → permitted (first 401).
        XCTAssertTrue(ClaudeUsageSourceManager.shouldAttemptDelegatedRefresh(lastAt: nil, now: now, interval: interval))
        // Just attempted → suppressed (don't hammer `claude auth status`).
        XCTAssertFalse(ClaudeUsageSourceManager.shouldAttemptDelegatedRefresh(lastAt: now, now: now, interval: interval))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldAttemptDelegatedRefresh(lastAt: now.addingTimeInterval(-interval + 1), now: now, interval: interval))
        // The bug's core: after the interval, a still-401 token re-attempts the
        // refresh instead of latching off forever.
        XCTAssertTrue(ClaudeUsageSourceManager.shouldAttemptDelegatedRefresh(lastAt: now.addingTimeInterval(-interval), now: now, interval: interval))
        XCTAssertTrue(ClaudeUsageSourceManager.shouldAttemptDelegatedRefresh(lastAt: now.addingTimeInterval(-interval - 1), now: now, interval: interval))

        // A sane, non-hammering cadence: minutes, not seconds, not never.
        XCTAssertGreaterThanOrEqual(interval, 60)
        XCTAssertLessThanOrEqual(interval, 30 * 60)
    }

    // MARK: - Cold-start window (defers tmux/browser fallback)

    /// The cold-start window predicate gates whether a transient OAuth failure
    /// retries the (working) OAuth path or immediately spawns the tmux CLI probe
    /// that can pop a browser login. Inside the window → defer the fallback.
    func testColdStartWindow_boundaries() {
        let started = Date(timeIntervalSince1970: 1_000)
        // Just launched → inside the window.
        XCTAssertTrue(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: started, now: started))
        XCTAssertTrue(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: started, now: started.addingTimeInterval(10)))
        // 89s in (< 90s window) → still inside.
        XCTAssertTrue(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: started, now: started.addingTimeInterval(89)))
        // At/after the 90s window → outside; the fallback is allowed.
        XCTAssertFalse(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: started, now: started.addingTimeInterval(90)))
        XCTAssertFalse(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: started, now: started.addingTimeInterval(120)))
    }

    /// A nil `startedAt` (never started) is not a cold start — must not defer.
    func testColdStartWindow_nilStartIsNotColdStart() {
        XCTAssertFalse(ClaudeUsageSourceManager.isWithinColdStartWindow(
            startedAt: nil, now: Date()))
    }

    // MARK: - Reentrancy generation guard (I2)

    /// A verdict computation commits only while it is still the latest: captured
    /// generation must equal the current one. A newer computation (higher current)
    /// means the captured one is stale and its write must be dropped.
    func testVerdictIsCurrentGuard() {
        XCTAssertTrue(ClaudeUsageSourceManager.verdictIsCurrent(captured: 1, current: 1))
        XCTAssertTrue(ClaudeUsageSourceManager.verdictIsCurrent(captured: 7, current: 7))
        XCTAssertFalse(ClaudeUsageSourceManager.verdictIsCurrent(captured: 1, current: 2))
        XCTAssertFalse(ClaudeUsageSourceManager.verdictIsCurrent(captured: 5, current: 6))
    }

    /// Even if another failure path reaches retry planning, it must not replace
    /// the server's Retry-After schedule with a 10-second cold-start retry.
    func testActiveRateLimitDeadlineDominatesGenericRetryPlanning() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(ClaudeUsageSourceManager.shouldPreserveRateLimitRetry(
            deadline: now.addingTimeInterval(3_000),
            now: now
        ))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldPreserveRateLimitRetry(
            deadline: now.addingTimeInterval(-1),
            now: now
        ))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldPreserveRateLimitRetry(
            deadline: nil,
            now: now
        ))
    }

    // MARK: - Failure-path token routing (env-token `.expired`)

    /// Any token source — keychain, creds-file, OR the env token — counts as token
    /// evidence for the `was401 && hasToken` → `.expired` fast-path. Without env-token
    /// inclusion an expired env-token 401 would fall through to `.ok` (silent stall).
    func testHasAnyTokenIncludesEnvToken() {
        XCTAssertTrue(ClaudeUsageSourceManager.hasAnyToken(keychainFound: true, credsFilePresentToken: false, envTokenPresent: false))
        XCTAssertTrue(ClaudeUsageSourceManager.hasAnyToken(keychainFound: false, credsFilePresentToken: true, envTokenPresent: false))
        XCTAssertTrue(ClaudeUsageSourceManager.hasAnyToken(keychainFound: false, credsFilePresentToken: false, envTokenPresent: true))
        XCTAssertFalse(ClaudeUsageSourceManager.hasAnyToken(keychainFound: false, credsFilePresentToken: false, envTokenPresent: false))
    }

    // MARK: - 401 fresh-token immediate retry (2026-07-19 stale-cached-token race)

    func testShouldRetry401_freshTokenDiffers_retries() {
        XCTAssertTrue(ClaudeUsageSourceManager.shouldRetry401WithFreshToken(
            failedHash: "aaaa1111", freshHash: "bbbb2222", alreadyRetriedHash: nil))
    }

    func testShouldRetry401_sameToken_doesNotRetry() {
        XCTAssertFalse(ClaudeUsageSourceManager.shouldRetry401WithFreshToken(
            failedHash: "aaaa1111", freshHash: "aaaa1111", alreadyRetriedHash: nil))
    }

    func testShouldRetry401_freshTokenAlreadyRetried_doesNotLoop() {
        // The same "fresh" token must only earn ONE immediate retry per episode,
        // otherwise a token that is new-but-still-invalid retries forever.
        XCTAssertFalse(ClaudeUsageSourceManager.shouldRetry401WithFreshToken(
            failedHash: "aaaa1111", freshHash: "bbbb2222", alreadyRetriedHash: "bbbb2222"))
    }

    func testShouldRetry401_missingHashes_doesNotRetry() {
        XCTAssertFalse(ClaudeUsageSourceManager.shouldRetry401WithFreshToken(
            failedHash: nil, freshHash: "bbbb2222", alreadyRetriedHash: nil))
        XCTAssertFalse(ClaudeUsageSourceManager.shouldRetry401WithFreshToken(
            failedHash: "aaaa1111", freshHash: nil, alreadyRetriedHash: nil))
    }

    // MARK: - Web fallback during 429 windows (edge rate limit can last ~47 min)

    func testRateLimitWebFallback_autoModeEnabledNotRunning_activates() {
        XCTAssertTrue(ClaudeUsageSourceManager.shouldActivateWebFallbackDuringRateLimit(
            isAutoMode: true, webApiEnabled: true, usingWebFallback: false))
    }

    func testRateLimitWebFallback_alreadyRunning_doesNotReactivate() {
        XCTAssertFalse(ClaudeUsageSourceManager.shouldActivateWebFallbackDuringRateLimit(
            isAutoMode: true, webApiEnabled: true, usingWebFallback: true))
    }

    func testRateLimitWebFallback_webDisabled_staysOff() {
        XCTAssertFalse(ClaudeUsageSourceManager.shouldActivateWebFallbackDuringRateLimit(
            isAutoMode: true, webApiEnabled: false, usingWebFallback: false))
    }

    func testRateLimitWebFallback_nonAutoMode_staysOff() {
        XCTAssertFalse(ClaudeUsageSourceManager.shouldActivateWebFallbackDuringRateLimit(
            isAutoMode: false, webApiEnabled: true, usingWebFallback: false))
    }

    // MARK: - Rejected OAuth token recovery

    private final class OAuthSchedule: @unchecked Sendable {
        struct Entry {
            let delay: TimeInterval
            let operation: @Sendable () async -> Void
        }

        private let lock = NSLock()
        private var entries: [Entry] = []

        func append(_ delay: TimeInterval, _ operation: @escaping @Sendable () async -> Void) {
            lock.withLock { entries.append(Entry(delay: delay, operation: operation)) }
        }

        func take() throws -> Entry {
            try lock.withLock { try XCTUnwrap(entries.isEmpty ? nil : entries.removeFirst()) }
        }

        var delays: [TimeInterval] { lock.withLock { entries.map(\.delay) } }
    }

    private final class OAuthCachePublications: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func record(_ snapshot: ClaudeLimitSnapshot) {
            if snapshot.source == .cachedOAuth, snapshot.health == .live {
                lock.withLock { count += 1 }
            }
        }

        var liveCount: Int { lock.withLock { count } }
    }

    private actor OAuthFixture {
        var token = "synthetic-A"
        var requests: [String] = []
        var outcomes: [Result<ClaudeOAuthUsageClient.Reading, ClaudeOAuthUsageClientError>] = []
        var cached: ClaudeOAuthUsageClient.Reading?
        var delegatedAttempts = 0
        var pauseNextInvalidation: XCTestExpectation?
        var invalidation: CheckedContinuation<Void, Never>?
        var pauseNextRead: XCTestExpectation?
        var read: CheckedContinuation<Void, Never>?
        var onNetworkRequest: XCTestExpectation?

        func resolve() -> ClaudeOAuthTokenResolver.ResolvedToken {
            .init(token: token, source: .credentialsFile)
        }

        func changeToken(_ value: String) { token = value }

        func enqueue(_ outcome: Result<ClaudeOAuthUsageClient.Reading, ClaudeOAuthUsageClientError>) {
            outcomes.append(outcome)
        }

        func cache(_ reading: ClaudeOAuthUsageClient.Reading?) { cached = reading }

        func fetch(_ token: String, _ policy: ClaudeOAuthUsageClient.FetchPolicy) async throws -> ClaudeOAuthUsageClient.Reading? {
            if let expectation = pauseNextRead {
                pauseNextRead = nil
                await withCheckedContinuation { continuation in
                    read = continuation
                    expectation.fulfill()
                }
            }
            if policy != .networkOnly, token == "synthetic-A", let cached { return cached }
            guard policy != .cacheOnly else { return nil }
            requests.append(token)
            onNetworkRequest?.fulfill()
            onNetworkRequest = nil
            return try XCTUnwrap(outcomes.isEmpty ? nil : outcomes.removeFirst()).get()
        }

        func refreshCredential() -> ClaudeDelegatedTokenRefresh.RefreshResult {
            delegatedAttempts += 1
            return .noChange
        }

        func pauseRead(_ expectation: XCTestExpectation) { pauseNextRead = expectation }

        func resumeRead() {
            read?.resume()
            read = nil
        }

        func expectNetworkRequest(_ expectation: XCTestExpectation) { onNetworkRequest = expectation }

        func pauseInvalidation(_ expectation: XCTestExpectation) { pauseNextInvalidation = expectation }

        func invalidate() async {
            guard let expectation = pauseNextInvalidation else { return }
            pauseNextInvalidation = nil
            await withCheckedContinuation { continuation in
                invalidation = continuation
                expectation.fulfill()
            }
        }

        func resumeInvalidation() {
            invalidation?.resume()
            invalidation = nil
        }
    }

    private func makeOAuthManager(
        _ fixture: OAuthFixture, _ schedule: OAuthSchedule,
        retryState: ClaudeUsageSourceManager.OAuthRetryState = .init()
    ) -> ClaudeUsageSourceManager {
        ClaudeUsageSourceManager(
            store: ClaudeUsageSnapshotStore(fileURL: tempStoreURL),
            refreshScheduler: { delay, operation in
                schedule.append(delay, operation)
                return nil
            },
            oauth: .init(
                resolve: { await fixture.resolve() },
                invalidate: { await fixture.invalidate() },
                fetch: { try await fixture.fetch($0, $1) },
                refreshCredential: { await fixture.refreshCredential() },
                probeCLI: { .signedIn },
                tokenEvidence: { .found(await fixture.resolve().token) }
            ),
            oauthRetryState: retryState
        )
    }

    private func oauthReading(cached: Bool = false) throws -> ClaudeOAuthUsageClient.Reading {
        let body = #"{"five_hour":{"utilization":12,"resets_at":"2030-01-01T00:00:00Z"}}"#
        return (try JSONDecoder().decode(ClaudeOAuthRawUsageResponse.self, from: Data(body.utf8)),
                "synthetic-hash", body, cached, Date())
    }

    func testRejectedTokenSkipsAutomaticTransportAndExplicitRetryRechecksOnce() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.failure(.unauthorized))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        await manager.setVisibility(menuVisible: true, stripVisible: false, appIsActive: true)
        // The initial start and visibility transition each queue a callback in
        // the fake scheduler. In production the latter cancels the former.
        _ = try schedule.take()
        try await schedule.take().operation()
        XCTAssertEqual(schedule.delays, [10])
        try await schedule.take().operation()
        XCTAssertEqual(schedule.delays, [30])
        try await schedule.take().operation()
        XCTAssertEqual(schedule.delays, [180])
        await manager.refreshNow(userInitiated: false)
        let automaticRequests = await fixture.requests
        let automaticDelegatedAttempts = await fixture.delegatedAttempts
        XCTAssertEqual(automaticRequests, ["synthetic-A"])
        XCTAssertEqual(automaticDelegatedAttempts, 1)

        await manager.refreshNow()
        await manager.refreshNow(userInitiated: false)
        let finalRequests = await fixture.requests
        let finalDelegatedAttempts = await fixture.delegatedAttempts
        XCTAssertEqual(finalRequests, ["synthetic-A", "synthetic-A"])
        XCTAssertEqual(finalDelegatedAttempts, 2)
        await manager.stop()
    }

    func testRejectedTokenCanServeMatchingCacheAndRotationRecovers() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        let cachedPublished = OAuthCachePublications()
        await fixture.enqueue(.failure(.unauthorized))
        await manager.start(mode: .oauthOnly, handler: { cachedPublished.record($0) }, availabilityHandler: { _ in })
        try await schedule.take().operation()

        await fixture.cache(try oauthReading(cached: true))
        try await schedule.take().operation()
        XCTAssertEqual(cachedPublished.liveCount, 1)
        await fixture.cache(nil)
        try await schedule.take().operation()
        let beforeRotation = await fixture.requests
        XCTAssertEqual(beforeRotation, ["synthetic-A"])

        await fixture.changeToken("synthetic-B")
        await fixture.enqueue(.success(try oauthReading()))
        await manager.oauthCredentialsChanged()
        let afterRotation = await fixture.requests
        XCTAssertEqual(afterRotation, ["synthetic-A", "synthetic-B"])
        await manager.stop()
    }

    func testStalled401CannotRestoreRejectionAfterNewerSuccess() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        let stalled = expectation(description: "401 waiting to invalidate the credential cache")
        await fixture.pauseInvalidation(stalled)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.success(try oauthReading()))
        await fixture.enqueue(.success(try oauthReading()))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        let initial = try schedule.take()
        let oldPoll = Task { await initial.operation() }
        await fulfillment(of: [stalled], timeout: 2)

        await manager.refreshNow()
        await fixture.resumeInvalidation()
        await oldPoll.value
        try await schedule.take().operation()
        let requests = await fixture.requests
        let delegatedAttempts = await fixture.delegatedAttempts
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-A", "synthetic-A"])
        XCTAssertEqual(delegatedAttempts, 0)
        await manager.stop()
    }

    func testRejectedTokensSurviveRotationThroughSuccessAndFailure() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.success(try oauthReading()))
        await fixture.enqueue(.failure(.unauthorized))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        for token in ["synthetic-B", "synthetic-A", "synthetic-B", "synthetic-A"] {
            await fixture.changeToken(token)
            await manager.oauthCredentialsChanged()
        }
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-B", "synthetic-B"])
        await manager.stop()
    }

    func testManagerReplacementPreservesRejectionAndBackoff() async throws {
        let fixture = OAuthFixture()
        let state = ClaudeUsageSourceManager.OAuthRetryState()
        let firstSchedule = OAuthSchedule()
        let first = makeOAuthManager(fixture, firstSchedule, retryState: state)
        await fixture.enqueue(.failure(.unauthorized))
        await first.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await firstSchedule.take().operation()
        await first.stop()

        let secondSchedule = OAuthSchedule()
        let second = makeOAuthManager(fixture, secondSchedule, retryState: state)
        await fixture.enqueue(.failure(.rateLimited(retryAfter: 3600)))
        await second.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await secondSchedule.take().operation()
        let afterReplacement = await fixture.requests
        XCTAssertEqual(afterReplacement, ["synthetic-A"])
        await fixture.changeToken("synthetic-B")
        await second.oauthCredentialsChanged()
        await second.stop()

        let thirdSchedule = OAuthSchedule()
        let third = makeOAuthManager(fixture, thirdSchedule, retryState: state)
        await third.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        let delay = try thirdSchedule.take().delay
        XCTAssertEqual(delay, 3610, accuracy: 2)
        await third.refreshNow()
        let duringBackoff = await fixture.requests
        XCTAssertEqual(duringBackoff, ["synthetic-A", "synthetic-B"])
        await third.stop()
    }

    func testManagerHandoffRecordsServerVerdictsFromRetiredRead() async throws {
        for result in [ClaudeOAuthUsageClientError.unauthorized, .rateLimited(retryAfter: 3600)] {
            let fixture = OAuthFixture()
            let state = ClaudeUsageSourceManager.OAuthRetryState()
            let oldSchedule = OAuthSchedule()
            let old = makeOAuthManager(fixture, oldSchedule, retryState: state)
            await fixture.enqueue(.failure(result))
            let paused = expectation(description: "old read began")
            await fixture.pauseRead(paused)
            await old.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
            let oldPoll = try oldSchedule.take()
            let running = Task { await oldPoll.operation() }
            await fulfillment(of: [paused], timeout: 2)
            await old.stop()

            let newSchedule = OAuthSchedule()
            let replacement = makeOAuthManager(fixture, newSchedule, retryState: state)
            await replacement.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
            try await newSchedule.take().operation()
            XCTAssertEqual(newSchedule.delays, [1])
            await fixture.resumeRead()
            await running.value
            try await newSchedule.take().operation()
            let requests = await fixture.requests
            XCTAssertEqual(requests, ["synthetic-A"])
            if case .rateLimited = result {
                XCTAssertEqual(try newSchedule.take().delay, 3610, accuracy: 2)
            }
            await replacement.stop()
        }
    }

    func testExplicitRetryQueuedDuringCacheReadStillRechecksRejectedToken() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.success(try oauthReading()))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        let stalled = expectation(description: "cache read suspended")
        await fixture.pauseRead(stalled)
        let poll = try schedule.take()
        let running = Task { await poll.operation() }
        await fulfillment(of: [stalled], timeout: 2)

        let rechecked = expectation(description: "explicit Retry reached transport")
        await fixture.expectNetworkRequest(rechecked)
        await manager.refreshNow()
        await fixture.resumeRead()
        await running.value
        await fulfillment(of: [rechecked], timeout: 2)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-A"])
        await manager.stop()
    }

    func testCredentialChangeQueuedDuringCacheReadStillChecksFreshToken() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.success(try oauthReading()))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        let stalled = expectation(description: "cache read suspended")
        await fixture.pauseRead(stalled)
        let poll = try schedule.take()
        let running = Task { await poll.operation() }
        await fulfillment(of: [stalled], timeout: 2)

        await fixture.cache(try oauthReading(cached: true))
        await fixture.changeToken("synthetic-B")
        let checked = expectation(description: "replacement reached transport")
        await fixture.expectNetworkRequest(checked)
        await manager.oauthCredentialsChanged()
        await fixture.resumeRead()
        await running.value
        await fulfillment(of: [checked], timeout: 2)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-B"])
        await manager.stop()
    }

    func testQueuedExplicitRetryRunsAfterRateLimitedReadDeadline() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        // The manager adds ten seconds; use a short synthetic effective wait.
        await fixture.enqueue(.failure(.rateLimited(retryAfter: -9)))
        await fixture.enqueue(.success(try oauthReading()))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        _ = try schedule.take()

        await fixture.changeToken("synthetic-B")
        let stalled = expectation(description: "replacement transport suspended")
        await fixture.pauseRead(stalled)
        let running = Task { await manager.oauthCredentialsChanged() }
        await fulfillment(of: [stalled], timeout: 2)
        await fixture.changeToken("synthetic-A")
        await manager.refreshNow()
        await fixture.resumeRead()
        await running.value

        let deadline = try schedule.take()
        XCTAssertEqual(deadline.delay, 1)
        let beforeDeadline = await fixture.requests
        XCTAssertEqual(beforeDeadline, ["synthetic-A", "synthetic-B"])
        try await Task.sleep(for: .seconds(1.1))
        let resolving = expectation(description: "deadline reload suspended")
        await fixture.pauseInvalidation(resolving)
        let retry = Task { await deadline.operation() }
        await fulfillment(of: [resolving], timeout: 2)
        await manager.refreshNow(userInitiated: false)
        await fixture.resumeInvalidation()
        await retry.value
        let afterDeadline = await fixture.requests
        XCTAssertEqual(afterDeadline, ["synthetic-A", "synthetic-B", "synthetic-A"])
        await manager.stop()
    }

    func testExplicit401KeepsServingAnAlreadyVerifiedMatchingCache() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        let served = OAuthCachePublications()
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.failure(.unauthorized))
        await manager.start(mode: .oauthOnly, handler: { served.record($0) }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        await fixture.cache(try oauthReading(cached: true))
        try await schedule.take().operation()
        XCTAssertEqual(served.liveCount, 1)
        await fixture.cache(nil)
        await manager.refreshNow()
        XCTAssertEqual(served.liveCount, 2)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-A"])
        await manager.stop()
    }

    func testRetryAfterParsesDeltaSecondsAndHTTPDate() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "1994-11-06T08:49:37Z"))
        let endpoint = URL(string: "https://example.invalid")!
        for value in ["3600", "Sun, 06 Nov 1994 09:49:37 GMT"] {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: endpoint, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": value]
            ))
            XCTAssertEqual(ClaudeOAuthUsageClient.retryDelay(for: response, now: now), 3600)
        }
    }

    private final class RateLimitURLProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let retryAfter: String
            if request.value(forHTTPHeaderField: "User-Agent") == "synthetic-date" {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                retryAfter = formatter.string(from: Date().addingTimeInterval(3600))
            } else {
                retryAfter = "3600"
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 429, httpVersion: nil,
                headerFields: ["Retry-After": retryAfter]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testUsageClientHonorsBothRetryAfterFormatsFrom429() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RateLimitURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for agent in ["synthetic-date", "synthetic-seconds"] {
            let client = ClaudeOAuthUsageClient(session: session, userAgent: agent)
            do {
                _ = try await client.fetch(token: "synthetic-token", policy: .networkOnly)
                XCTFail("expected a rate limit")
            } catch ClaudeOAuthUsageClientError.rateLimited(let delay) {
                XCTAssertEqual(delay, 3600, accuracy: 2)
            }
        }
    }

    func testExpiredVerdictYieldsToMatchingCacheOnlyUntilExpiry() {
        let now = Date()
        XCTAssertEqual(ClaudeUsageSourceManager.cachedRejectionDisplayState(
            .expired, cacheUntil: now.addingTimeInterval(1), now: now), .unknown)
        XCTAssertEqual(ClaudeUsageSourceManager.cachedRejectionDisplayState(
            .expired, cacheUntil: now, now: now), .expired)
    }

    func testSuppressedPollsStillActivateWebFallbackWithAnExistingReading() async throws {
        let defaults = UserDefaults.standard
        let preference = PreferencesKey.claudeWebApiEnabled
        let original = defaults.object(forKey: preference)
        defaults.set(true, forKey: preference)
        defer { defaults.set(original, forKey: preference) }

        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.success(try oauthReading()))
        await fixture.enqueue(.failure(.unauthorized))
        await manager.start(mode: .auto, handler: { _ in }, availabilityHandler: { _ in })
        await manager.setVisibility(menuVisible: true, stripVisible: false, appIsActive: true)
        _ = try schedule.take()
        try await schedule.take().operation()
        try await schedule.take().operation()
        XCTAssertEqual(schedule.delays, [10])
        await fixture.cache(try oauthReading(cached: true))
        try await schedule.take().operation()
        XCTAssertEqual(schedule.delays, [30])
        try await schedule.take().operation()
        // The fake scheduler records the fallback without invoking its web client.
        XCTAssertEqual(schedule.delays, [0, 180])
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-A"])
        await manager.stop()
    }

    func testCredentialWatchAndWakePreserveServerBackoff() async throws {
        let fixture = OAuthFixture()
        let schedule = OAuthSchedule()
        let manager = makeOAuthManager(fixture, schedule)
        await fixture.enqueue(.failure(.unauthorized))
        await fixture.enqueue(.failure(.rateLimited(retryAfter: 3600)))
        await manager.start(mode: .oauthOnly, handler: { _ in }, availabilityHandler: { _ in })
        try await schedule.take().operation()
        _ = try schedule.take()
        await fixture.changeToken("synthetic-B")
        await manager.oauthCredentialsChanged()
        XCTAssertEqual(schedule.delays, [3610])

        await fixture.changeToken("synthetic-A")
        await manager.oauthCredentialsChanged()
        await manager.refreshNow(userInitiated: false)
        await manager.refreshNow()
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["synthetic-A", "synthetic-B"])
        XCTAssertEqual(schedule.delays, [3610])
        await manager.stop()
    }
}
