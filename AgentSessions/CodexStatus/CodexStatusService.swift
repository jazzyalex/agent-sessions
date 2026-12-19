import Foundation
import Darwin
import SwiftUI
import AppKit
@preconcurrency import UserNotifications
import os.log
#if os(macOS)
import IOKit.ps
#endif

private let log = OSLog(subsystem: "com.triada.AgentSessions", category: "CodexStatus")

// MARK: - Codex Usage Tracking Architecture Documentation
//
// This service implements a three-tier system for tracking Codex API rate limit usage:
//
// ## Data Sources (Priority Order)
//
// 1. **PRIMARY: JSONL Log Parsing** (Passive, Free)
//    - Scans ~/.codex/sessions/YYYY/MM/DD/*.jsonl files for rate_limit events
//    - Extracts 5-hour and weekly limit percentages from log events
//    - Zero token cost (reads existing logs, no API calls)
//    - Frequency: Every 60 seconds while visible (3-minute ceiling on battery/background)
//    - Limitation: Only reflects usage from recent local Codex sessions
//
// 2. **SECONDARY: Auto /status Probe** (Active, 1-2 messages)
//    - Triggers when: no recent sessions OR data looks stale AND visible AND user opted-in
//    - Uses tmux to run `codex` CLI and send `/status` command
//    - Token cost: 1-2 messages
//    - Gated by: `CodexAllowStatusProbe` preference + 10min cooldown
//    - Purpose: Fetch current usage when user hasn't used Codex recently
//
// 3. **TERTIARY: Hard Probe (Manual)** (Active, 1-2 messages)
//    - User-triggered via Preferences → Usage Probes → "Run hard Codex /status probe now"
//    - Always available regardless of staleness or auto-probe settings
//    - Returns full diagnostics (success/failure, script output, etc.)
//    - Sets 1-hour "freshness" TTL to prevent immediate re-staleness
//
// ## Current Data Model
//
// Stores usage as "percent remaining" (0-100%) to match server-side semantics (Nov 24, 2025).
//
// - CodexUsageSnapshot.fiveHourRemainingPercent: Stores "% remaining"
// - CodexUsageSnapshot.weekRemainingPercent: Stores "% remaining"
// - UI displays use helper methods to convert between used/remaining as needed
//
// Future Work — Quota Tracking:
// - Absolute quota tracking (e.g., "127 of 500 requests remaining")
// - "Buy credits" feature detection and UI
// - Mobile subscription quota display
//
// ## Staleness Semantics
//
// "Stale" means "data is old" NOT "data is inaccurate" (server data is fresh since Nov 2025).
//
// Staleness thresholds:
// - 5-hour window: 30 minutes since last event
// - Weekly window: 4 hours since last event
//
// Staleness triggers:
// - UI display: Shows "Last updated Xh ago" instead of reset time
// - Auto-probe: May trigger if no recent sessions + visible + opted-in
// - Freshness TTL: Manual probes set 1-hour "fresh" window to smooth UI
//
// ## Key Files
//
// - CodexStatusService.swift (this file): Main service, JSONL parsing, probe orchestration
// - Resources/codex_status_capture.sh: Bash script for tmux-based /status probing
// - CodexProbeConfig.swift: Probe session identification logic
// - CodexProbeProject.swift: Probe session cleanup/deletion logic
// - UsageStaleCheck.swift: Staleness detection logic (thresholds, event age)
// - UsageFreshness.swift: Freshness TTL management (1-hour grace period)
//
// ILLUSTRATIVE: Minimal model + service for Codex usage parsing with optional CLI /status probe.

// Snapshot of parsed values from Codex /status or banner
struct CodexUsageSnapshot: Equatable {
    var quotaFetchIssue: CodexQuotaFetchIssue? = nil
    var fiveHourRemainingPercent: Int = 0
    var fiveHourResetText: String = ""
    var hasFiveHourRateLimit: Bool = false
    var fiveHourLimitsSource: CodexLimitsSource? = nil
    var weekRemainingPercent: Int = 0
    var weekResetText: String = ""
    var hasWeekRateLimit: Bool = false
    var weekLimitsSource: CodexLimitsSource? = nil
    var limitsSource: CodexLimitsSource? = nil
    /// Durable account provenance for an OAuth response. This is the hash of
    /// the account ID used on the request, not a later read of auth.json.
    var limitsAccountHash: String? = nil
    /// True when the provider sent rate-limit data we could not confidently
    /// interpret (an unclassifiable window, an out-of-range percentage, or two
    /// windows of the same class). Drives the UI "can't verify" state so an empty
    /// slot never shows a guessed number. See `CodexRateLimitWindowClassifier`.
    var usageFormatSuspect: Bool = false
    var usageLine: String? = nil
    var accountLine: String? = nil
    var modelLine: String? = nil
    var eventTimestamp: Date? = nil
    /// Observation time for the five-hour quota value. Kept separate from the
    /// latest transcript event so JSONL activity cannot freshen or stale a live
    /// OAuth/CLI-RPC reading.
    var fiveHourEventTimestamp: Date? = nil
    /// Observation time for the weekly quota value. This stays attached to an
    /// authoritative OAuth/CLI-RPC reading when a later JSONL usage record updates
    /// `eventTimestamp`, so calibration never prices activity after that reading.
    var weekEventTimestamp: Date? = nil
    // New: surfaced usage (latest turn or snapshot)
    var lastInputTokens: Int? = nil
    var lastCachedInputTokens: Int? = nil
    var lastOutputTokens: Int? = nil
    var lastReasoningOutputTokens: Int? = nil
    var lastTotalTokens: Int? = nil

    // MARK: - Helper Methods for UI Display
    // Server now reports "remaining" but UI may want to show "used" (e.g., progress bars)

    func fiveHourPercentUsed() -> Int {
        return 100 - fiveHourRemainingPercent
    }

    func weekPercentUsed() -> Int {
        return 100 - weekRemainingPercent
    }
}

struct CodexProbeDiagnostics {
    let success: Bool
    let exitCode: Int32
    let scriptPath: String
    let workdir: String
    let codexBin: String?
    let tmuxBin: String?
    let timeoutSecs: String?
    let stdout: String
    let stderr: String
}

enum CodexLimitsSource: String, Equatable {
    case oauth
    case cliRPC = "cli_rpc"
    case jsonlFallback = "jsonl_fallback"
    case statusProbe = "status_probe"

    var displayName: String {
        switch self {
        case .oauth:
            return "OAuth"
        case .cliRPC:
            return "CLI RPC"
        case .jsonlFallback:
            return "JSONL fallback"
        case .statusProbe:
            return "/status probe"
        }
    }
}

@MainActor
final class CodexUsageModel: ObservableObject {
    static let shared = CodexUsageModel()
    /// Task 10: shared one-shot signed-out notifier (see `AuthStatusNotifier.swift`).
    static let authNotifier = AuthStatusNotifier.shared

    @Published var fiveHourRemainingPercent: Int = 0
    @Published var fiveHourResetText: String = ""
    @Published var weekRemainingPercent: Int = 0
    @Published var weekResetText: String = ""
    /// Whether each display line has a classified window this snapshot. When a
    /// line has no window and `usageFormatSuspect` is false, the UI shows a calm
    /// "no limit" state (the provider intentionally omitted it, e.g. OpenAI
    /// pausing the 5h window); when suspect is true it shows "can't verify".
    @Published var hasFiveHourRateLimit: Bool = false
    @Published var hasWeekRateLimit: Bool = false
    /// Provider sent rate-limit data we couldn't confidently interpret. See
    /// `CodexRateLimitWindowClassifier`.
    @Published var usageFormatSuspect: Bool = false
    /// The window sessions currently draw down — the 5h window when present, else
    /// the weekly window. The runway/projection follow this, so the runway keeps
    /// showing sessions (now consuming the weekly cap) when the 5h window is
    /// dropped. `windowMinutes` scales the m/h yardstick (300 = 5h, 10080 = weekly).
    @Published var activeLimitRemainingPercent: Int = 0
    @Published var activeLimitResetText: String = ""
    @Published var activeLimitWindowMinutes: Int = 300
    @Published var hasActiveLimit: Bool = false
    @Published var limitsSource: CodexLimitsSource? = nil
    @Published var quotaFetchIssue: CodexQuotaFetchIssue? = nil
    @Published var usageLine: String? = nil
    @Published var accountLine: String? = nil
    @Published var modelLine: String? = nil
    @Published var lastUpdate: Date? = nil
    @Published var lastEventTimestamp: Date? = nil
    @Published var cliUnavailable: Bool = false
    // New: surfaced usage (latest turn)
    @Published var lastInputTokens: Int? = nil
    @Published var lastCachedInputTokens: Int? = nil
    @Published var lastOutputTokens: Int? = nil
    @Published var lastReasoningOutputTokens: Int? = nil
    @Published var lastTotalTokens: Int? = nil
    @Published var isUpdating: Bool = false
    @Published var lastSuccessAt: Date? = nil
    @Published var fiveHourProjectedRunoutAt: Date? = nil
    @Published var fiveHourProjectionObservedAt: Date? = nil
    /// Set while a measured burn projects run-out at/after reset ("on track,
    /// fits the 5h window"); drives the smile glyph in the Quota Meter row.
    @Published var fiveHourOnTrackObservedAt: Date? = nil
    /// Recent same-reset weekly quota tick. Session Runway uses this instead of
    /// the historical average since the weekly window opened.
    @Published var weeklyBurnRateEstimate: UsageLimitBurnRateEstimate? = nil
    // Reset credits (free "reset your usage now" grants). Display-only.
    // Count + expiry are derived from `resetCredits` by CodexResetCredits.*,
    // so the raw available_count is intentionally not mirrored here.
    @Published var resetCredits: [CodexResetCredit] = []
    @Published var resetCreditsLastFetch: Date? = nil

    // MARK: - Auth health (Task 9b)
    /// Published Codex auth verdict. `nil` until the first poll computes one.
    /// Drives the sign-in / expired / not-installed banner copy. Every live
    /// surface (usage strip, menu bar, cockpit footer/HUD) reads
    /// `authStatus?.state.isAlarming` directly, so this is the single published
    /// auth surface — the old `showAuthBanner` mirror was dead and was removed.
    @Published var authStatus: UsageAuthStatus?

    private var service: CodexStatusService?
    private var visibilityUpdateTask: Task<Void, Never>?
    private var weeklyCalibrationInput: (snapshot: CodexUsageSnapshot, observedAt: Date,
                                         accountHash: String, priceRevision: Int?)?
    /// Single long-lived Codex auth classifier. STATEFUL (debounces the
    /// signed-out verdict), so it MUST be exactly one instance living in one
    /// isolation domain — the main actor. `classify` runs here; the async/IO
    /// inputs are gathered off-main first (see `gatherAuthInputs`).
    private let authClassifier = CodexAuthClassifier()

    /// Throttle for the success-path authoritative status probe. Holds the last
    /// `CLIAuthStatus` and when it was taken; re-probed at most every
    /// `cliStatusReprobeInterval` (15 min). Kept long to minimize auth-endpoint
    /// traffic — the failure path detects a genuinely-unusable token promptly;
    /// this only adds the "signed out but cached token still fetches" warning.
    /// `nil` until the first success-path probe (→ `.unknown` → `.ok`).
    private var cliStatusCache: (status: CLIAuthStatus, at: Date)?
    private static let cliStatusReprobeInterval: TimeInterval = 15 * 60

    /// Monotonic verdict generation for the reentrancy guard (I2). Bumped at the
    /// start of each `handleAuthFetchResult`; the captured value gates the
    /// publish + `updateAuthState`, so a slower older poll can never clobber a
    /// verdict from a newer one that started later.
    private var authGeneration: UInt64 = 0
    /// Whether the PREVIOUS poll's fetch was `.ok`. A failure→success transition
    /// invalidates `cliStatusCache` so a stale `.signedOut` can't linger up to
    /// `cliStatusReprobeInterval` (120s) after a re-login (F5).
    private var previousAuthFetchWasOK: Bool = false
    /// One silent clean retry is allowed before an OAuth rejection reaches the
    /// UI. Duplicate overlapping 401 callbacks are dropped while that retry is
    /// running so they cannot flash the Fix banner first.
    private var silentAuthRecoveryInFlight = false

    private let limitNotifier = UsageLimitNotifier.shared
    private var fiveHourProjectionTracker = UsageLimitProjectionTracker()
    private var weeklyBurnRateTracker = UsageLimitBurnRateTracker()
    private var weeklyBurnRateSource: CodexLimitsSource?
    private let calibrationStore: WeeklyQuotaCalibrationStore
    private let calibrationDefaults: UserDefaults
    private let calibrationPrices: RunwayPriceTable
    private let calibrationAccountID: (Date) -> String?
    private var isEnabled: Bool = false
    private var refreshGeneration: UInt64 = 0
    private var stripVisible: Bool = false
    private var menuVisible: Bool = false
    private var cockpitVisible: Bool = false
    private var cockpitPinned: Bool = false
    // Avoid touching NSApp during singleton initialization at app launch.
    // NSApp is an IUO and can be nil this early in startup.
    private var appIsActive: Bool = false

    init(calibrationStore: WeeklyQuotaCalibrationStore = .shared,
         calibrationDefaults: UserDefaults = .standard,
         calibrationPrices: RunwayPriceTable = .shared,
         calibrationAccountID: @escaping (Date) -> String? = { CodexCalibrationAccountScope.accountId(now: $0) }) {
        self.calibrationStore = calibrationStore
        self.calibrationDefaults = calibrationDefaults
        self.calibrationPrices = calibrationPrices
        self.calibrationAccountID = calibrationAccountID
    }

#if DEBUG
    static var projectionDiagnosticsDefaultsForTesting: UserDefaults?
#endif

    private static var projectionDiagnosticsDefaults: UserDefaults {
#if DEBUG
        if let projectionDiagnosticsDefaultsForTesting {
            return projectionDiagnosticsDefaultsForTesting
        }
#endif
        return .standard
    }

    func setEnabled(_ enabled: Bool) {
        if AppRuntime.isRunningTests {
            if !enabled { stop() }
            return
        }
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    #if DEBUG
    /// Test seam: the public setEnabled() deliberately no-ops under tests so
    /// suites never spawn services; entry-point contract tests still need to
    /// exercise the enabled guard ordering. Sets the flag only — no start().
    func setEnabledForTesting(_ enabled: Bool) { isEnabled = enabled }
    #endif

    func setVisible(_ visible: Bool) {
        // Back-compat shim: treat as strip visibility
        setStripVisible(visible)
    }

    func setStripVisible(_ visible: Bool) {
        stripVisible = visible
        propagateVisibility()
    }

    func setMenuVisible(_ visible: Bool) {
        menuVisible = visible
        propagateVisibility()
    }

    func setAppActive(_ active: Bool) {
        guard !AppRuntime.isRunningTests else { return }
        appIsActive = active
        propagateVisibility()
    }

    /// When `pinned`, keep polling behind other apps at the menu bar cadence.
    func setCockpitVisible(_ visible: Bool, pinned: Bool) {
        cockpitVisible = visible
        cockpitPinned = visible && pinned
        propagateVisibility()
    }

    private func propagateVisibility() {
        // Treat the in-app strip as non-visible while the app is inactive to avoid
        // background polling. Menu bar visibility should remain effective even when
        // the app is inactive so the user can still read live usage in the menu bar.
        // A cockpit surface asking for background polling uses the same cadence.
        let menuVisible = self.menuVisible || self.cockpitPinned
        let stripVisible = self.stripVisible || self.cockpitVisible
        let appIsActive = self.appIsActive
        guard let service else { return }
        // Deliver visibility changes in order across the actor hop.
        let previousUpdate = visibilityUpdateTask
        visibilityUpdateTask = Task { [weak self] in
            await previousUpdate?.value
            guard self?.service === service else { return }
            await service.setVisibility(menuVisible: menuVisible, stripVisible: stripVisible, appIsActive: appIsActive)
        }
    }

    func refreshNow() {
        guard !AppRuntime.isRunningTests else { return }
        guard isEnabled else { return }
        refreshResetCredits()
        if isUpdating { return }
        isUpdating = true
        refreshGeneration &+= 1
        let generation = refreshGeneration
        // The refresh can include a slow tmux /status probe. Never leave Retry
        // disabled for longer than this, even if that probe is still running.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 65 * 1_000_000_000)
            guard let self, self.refreshGeneration == generation else { return }
            self.isUpdating = false
        }
        Task { [weak self] in
            guard let self = self else { return }
            if let svc = self.service {
                await svc.refreshNow()
                if self.refreshGeneration == generation { self.isUpdating = false }
                return
            }
            // Fallback: one-shot refresh if the long-lived service isn't running.
            let handler: @Sendable (CodexUsageSnapshot) -> Void = { snapshot in
                Task { @MainActor in self.apply(snapshot) }
            }
            let availability: @Sendable (Bool) -> Void = { unavailable in
                Task { @MainActor in self.cliUnavailable = unavailable }
            }
            let svc = CodexStatusService(updateHandler: handler, availabilityHandler: availability)
            await svc.refreshNow()
            if self.refreshGeneration == generation { self.isUpdating = false }
        }
    }

    /// Performs the Fix dialog's authoritative recovery attempt. Unlike the
    /// ordinary refresh action, this deliberately clears process-local auth and
    /// failure caches first, matching the recovery previously achieved only by
    /// relaunching Agent Sessions.
    func recheckAuthNow() async -> CodexAuthRecheckOutcome {
        guard isEnabled else { return .unavailable }
        cliStatusCache = nil
        refreshResetCredits()

        let result: CodexUsageFetchResult
        if let service {
            result = await service.recheckAuthNow()
        } else {
            let handler: @Sendable (CodexUsageSnapshot) -> Void = { [weak self] snapshot in
                Task { @MainActor in self?.apply(snapshot) }
            }
            let availability: @Sendable (Bool) -> Void = { [weak self] unavailable in
                Task { @MainActor in self?.cliUnavailable = unavailable }
            }
            let oneShot = CodexStatusService(updateHandler: handler, availabilityHandler: availability)
            result = await oneShot.recheckAuthNow()
        }

        await handleAuthFetchResult(result, allowSilentRecovery: false)
        switch result {
        case .ok:
            return .recovered
        case .unauthorized:
            return .authenticationRequired
        case .skippedCooldown, .transient:
            return .unavailable
        }
    }

    // MARK: - Reset credits

    private let resetCreditsFetcher = CodexResetCreditsFetcher(credentials: CodexOAuthCredentials())

    /// Applies a fetched credits snapshot to the published state.
    func applyResetCredits(_ snapshot: CodexResetCreditsSnapshot) {
        resetCredits = snapshot.credits
        resetCreditsLastFetch = Date()
    }

    /// Kicks a reset-credits fetch if Codex usage tracking is enabled. The
    /// fetcher's own long cooldown gates how often the network is actually hit,
    /// so this is safe to call from every refresh path.
    func refreshResetCredits() {
        guard !AppRuntime.isRunningTests else { return }
        guard UserDefaults.standard.bool(forKey: PreferencesKey.codexUsageEnabled) else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let snapshot = await self.resetCreditsFetcher.fetch() else { return }
            await MainActor.run { self.applyResetCredits(snapshot) }
        }
    }

    // Hard-probe from Preferences pane: forces a /status tmux probe, shows result via callback
    @discardableResult
    func hardProbeNow(completion: @escaping (Bool) -> Void) -> Bool {
        if isUpdating { return false }
        guard isEnabled else {
            completion(false)   // disabled = accepted, completes synchronously (existing UX)
            return true
        }
        refreshResetCredits()
        isUpdating = true
        Task { [weak self] in
            guard let self = self else { return }
            if let svc = self.service {
                let diag = await svc.forceProbeNow()
                await MainActor.run {
                    if diag.success {
                        self.lastSuccessAt = Date()
                        setFreshUntil(for: .codex, until: Date().addingTimeInterval(UsageFreshnessTTL.probeFreshness))
                    }
                    self.isUpdating = false
                    completion(diag.success)
                }
                return
            }
            // Create a short-lived service for the probe
            let handler: @Sendable (CodexUsageSnapshot) -> Void = { snapshot in
                Task { @MainActor in self.apply(snapshot) }
            }
            let availability: @Sendable (Bool) -> Void = { unavailable in
                Task { @MainActor in self.cliUnavailable = unavailable }
            }
            let svc = CodexStatusService(updateHandler: handler, availabilityHandler: availability)
            let diag = await svc.forceProbeNow()
            await MainActor.run {
                if diag.success {
                    self.lastSuccessAt = Date()
                    setFreshUntil(for: .codex, until: Date().addingTimeInterval(UsageFreshnessTTL.probeFreshness))
                }
                self.isUpdating = false
                completion(diag.success)
            }
        }
        return true
    }

    // Hard-probe variant that returns full diagnostics for UI display
    @discardableResult
    func hardProbeNowDiagnostics(completion: @escaping (CodexProbeDiagnostics) -> Void) -> Bool {
        if isUpdating { return false }
        guard isEnabled else {
            let diag = CodexProbeDiagnostics(
                success: false,
                exitCode: 125,
                scriptPath: "(not run)",
                workdir: CodexProbeConfig.probeWorkingDirectory(),
                codexBin: nil,
                tmuxBin: nil,
                timeoutSecs: nil,
                stdout: "",
                stderr: "Codex usage tracking is disabled"
            )
            completion(diag)
            return true
        }
        isUpdating = true
        Task { [weak self] in
            guard let self = self else { return }
            if let svc = self.service {
                let diag = await svc.forceProbeNow()
                await MainActor.run {
                    if diag.success {
                        self.lastSuccessAt = Date()
                        setFreshUntil(for: .codex, until: Date().addingTimeInterval(UsageFreshnessTTL.probeFreshness))
                    }
                    self.isUpdating = false
                    completion(diag)
                }
                return
            }
            let handler: @Sendable (CodexUsageSnapshot) -> Void = { snapshot in
                Task { @MainActor in self.apply(snapshot) }
            }
            let availability: @Sendable (Bool) -> Void = { unavailable in
                Task { @MainActor in self.cliUnavailable = unavailable }
            }
            let svc = CodexStatusService(updateHandler: handler, availabilityHandler: availability)
            let diag = await svc.forceProbeNow()
            await MainActor.run {
                if diag.success {
                    self.lastSuccessAt = Date()
                    setFreshUntil(for: .codex, until: Date().addingTimeInterval(UsageFreshnessTTL.probeFreshness))
                }
                self.isUpdating = false
                completion(diag)
            }
        }
        return true
    }

    private func start() {
        guard !AppRuntime.isRunningTests else { return }
        let model = self
        let handler: @Sendable (CodexUsageSnapshot) -> Void = { snapshot in
            Task { @MainActor in
                model.apply(snapshot)
            }
        }
        let availabilityHandler: @Sendable (Bool) -> Void = { unavailable in
            Task { @MainActor in
                model.cliUnavailable = unavailable
            }
        }
        // Fired once per poll with that poll's fetch result. Hops to the main
        // actor to run the single classifier + publish, then feeds the verdict
        // back to the service (short-circuit) — see `handleAuthFetchResult`.
        let authFetchResultHandler: @Sendable (CodexUsageFetchResult) -> Void = { result in
            Task { @MainActor in
                await model.handleAuthFetchResult(result)
            }
        }
        let service = CodexStatusService(updateHandler: handler,
                                         availabilityHandler: availabilityHandler,
                                         authFetchResultHandler: authFetchResultHandler)
        self.service = service
        Task.detached {
            await service.start()
        }
        propagateVisibility()
    }

    private func stop() {
        Task.detached { [service] in
            await service?.stop()
        }
        service = nil
        weeklyCalibrationInput = nil
        fiveHourProjectionTracker.reset()
        fiveHourProjectedRunoutAt = nil
        fiveHourProjectionObservedAt = nil
        fiveHourOnTrackObservedAt = nil
        weeklyBurnRateTracker.reset()
        weeklyBurnRateEstimate = nil
        weeklyBurnRateSource = nil
        Self.recordProjectionDiagnostics(fiveHourProjectionTracker.lastDiagnostics, estimate: nil, provider: .codex)
    }

#if DEBUG
    func applySnapshotForTesting(_ snapshot: CodexUsageSnapshot) {
        apply(snapshot)
    }
#endif

    /// The window sessions currently draw down: the 5h window when present, else
    /// the weekly window. Returns the canonical window length (300 = 5h,
    /// 10080 = weekly) so the runway m/h keeps its absolute yardstick.
    /// `hasLimit` is false when neither window classified.
    private static func activeLimit(for s: CodexUsageSnapshot) -> (remainingPercent: Int, resetText: String, windowMinutes: Int, hasLimit: Bool) {
        if s.hasFiveHourRateLimit {
            return (s.fiveHourRemainingPercent, s.fiveHourResetText, 300, true)
        }
        if s.hasWeekRateLimit {
            return (s.weekRemainingPercent, s.weekResetText, 10080, true)
        }
        return (0, "", 300, false)
    }

    private func apply(_ s: CodexUsageSnapshot) {
        let now = Date()
        quotaFetchIssue = s.quotaFetchIssue
        let eventObservedAt = s.eventTimestamp ?? now
        let fiveHourObservedAt = s.fiveHourEventTimestamp ?? eventObservedAt
        let weeklyObservedAt = s.weekEventTimestamp ?? eventObservedAt
        let observedAt = s.hasFiveHourRateLimit ? fiveHourObservedAt : weeklyObservedAt
        let fiveHourFreshness = s.quotaFetchIssue == nil
            ? Self.alertFreshness(source: s.fiveHourLimitsSource, eventTimestamp: fiveHourObservedAt, now: now) : .stale
        let weeklyFreshness = s.quotaFetchIssue == nil
            ? Self.alertFreshness(source: s.weekLimitsSource, eventTimestamp: weeklyObservedAt, now: now) : .stale
        fiveHourRemainingPercent = clampPercent(s.fiveHourRemainingPercent)
        weekRemainingPercent = clampPercent(s.weekRemainingPercent)
        fiveHourResetText = s.fiveHourResetText
        weekResetText = s.weekResetText
        hasFiveHourRateLimit = s.hasFiveHourRateLimit
        hasWeekRateLimit = s.hasWeekRateLimit
        usageFormatSuspect = s.usageFormatSuspect
        // The active limit is the window sessions currently draw down: the 5h
        // window when present, else the weekly window (OpenAI dropped the 5h
        // window on 2026-07-13). The runway/projection follow it while the 5h/Wk
        // display lines stay literal.
        let active = Self.activeLimit(for: s)
        activeLimitRemainingPercent = clampPercent(active.remainingPercent)
        activeLimitResetText = active.resetText
        activeLimitWindowMinutes = active.windowMinutes
        hasActiveLimit = active.hasLimit
        let activeFreshness = s.hasFiveHourRateLimit ? fiveHourFreshness : weeklyFreshness
        limitsSource = s.limitsSource
        usageLine = s.usageLine
        accountLine = s.accountLine
        modelLine = s.modelLine
        lastUpdate = now
        lastEventTimestamp = s.eventTimestamp
        lastInputTokens = s.lastInputTokens
        lastCachedInputTokens = s.lastCachedInputTokens
        lastOutputTokens = s.lastOutputTokens
        lastReasoningOutputTokens = s.lastReasoningOutputTokens
        lastTotalTokens = s.lastTotalTokens
        // Projection tracks the active limit (5h when present, else weekly), so a
        // running session's projected run-out follows the window it actually
        // draws down. Fields stay named `fiveHour*` for continuity.
        let projectionEstimate = fiveHourProjectionTracker.update(with: UsageLimitProjectionSample(
            source: .codex,
            remainingPercent: active.remainingPercent,
            resetText: active.resetText,
            hasRateLimit: active.hasLimit,
            freshness: activeFreshness,
            observedAt: observedAt
        ), now: now)
        fiveHourProjectedRunoutAt = projectionEstimate?.runoutAt
        fiveHourProjectionObservedAt = projectionEstimate?.observedAt
        fiveHourOnTrackObservedAt = fiveHourProjectionTracker.lastOnTrackObservedAt
        // Codex limits sources (OAuth, CLI-RPC, status probe, JSONL fallback)
        // compute the weekly percent through different paths and can flip
        // between polls; never turn a source transition into an apparent tick.
        if weeklyBurnRateSource != s.weekLimitsSource {
            weeklyBurnRateTracker.reset()
            weeklyBurnRateEstimate = nil
            weeklyBurnRateSource = s.weekLimitsSource
        }
        weeklyBurnRateEstimate = weeklyBurnRateTracker.update(with: UsageLimitProjectionSample(
            source: .codex,
            remainingPercent: s.weekRemainingPercent,
            resetText: s.weekResetText,
            hasRateLimit: s.hasWeekRateLimit,
            freshness: weeklyFreshness,
            observedAt: weeklyObservedAt
        ), now: now)
        updateWeeklyCalibration(from: s, observedAt: weeklyObservedAt, now: now)
        Self.recordProjectionDiagnostics(fiveHourProjectionTracker.lastDiagnostics, estimate: projectionEstimate, provider: .codex)
        limitNotifier.handle(snapshot: UsageLimitSnapshot(
            provider: .codex,
            fiveHourRemainingPercent: s.fiveHourRemainingPercent,
            fiveHourResetText: s.fiveHourResetText,
            hasFiveHourRateLimit: s.hasFiveHourRateLimit,
            weeklyRemainingPercent: s.weekRemainingPercent,
            weeklyResetText: s.weekResetText,
            hasWeeklyRateLimit: s.hasWeekRateLimit,
            fiveHourFreshness: fiveHourFreshness,
            weeklyFreshness: weeklyFreshness,
            observedAt: observedAt,
            fiveHourObservedAt: fiveHourObservedAt,
            weeklyObservedAt: weeklyObservedAt,
            sourceDescription: s.limitsSource?.displayName,
            fiveHourSourceDescription: s.fiveHourLimitsSource?.displayName,
            weeklySourceDescription: s.weekLimitsSource?.displayName
        ))
        // Any snapshot means we received data; clear updating if set
        if isUpdating { isUpdating = false }
        // Steady-state trigger for reset credits: apply() is the canonical
        // "usage updated" hook and runs on every poll. The fetcher's own long
        // cooldown gates the network, so calling it here is cheap.
        refreshResetCredits()
    }

    func refreshWeeklyCalibrationForNewPrices(now: Date) {
        guard let input = weeklyCalibrationInput,
              calibrationPrices.rateRevision(forProvider: "codex") != input.priceRevision,
              now.timeIntervalSince(input.observedAt) <= 10 * 60 else { return }
        updateWeeklyCalibration(from: input.snapshot, observedAt: input.observedAt,
                                now: now, matchingAccountHash: input.accountHash)
    }

    private func updateWeeklyCalibration(from s: CodexUsageSnapshot, observedAt: Date, now: Date,
                                         matchingAccountHash: String? = nil) {
        let priceRevision = calibrationPrices.rateRevision(forProvider: "codex")
        // Weekly %/h calibration. Separate from the burn-rate tracker above: that
        // one measures a short-lived account rate and must stay fresh, while this
        // learns a near-static pp-per-API-dollar conversion and therefore tolerates
        // a much longer interval (Codex weekly percent moves in whole points, so a
        // 30-minute cap would make it unacquirable on ordinary days).
        let currentAccountID = calibrationAccountID(now)
        let weeklyAccountHash = Self.weeklyCalibrationAccountHash(
            snapshot: s,
            currentAccountID: currentAccountID
        )
        if s.hasWeekRateLimit,
           s.quotaFetchIssue == nil,
           Self.canCalibrateWeeklyQuota(source: s.weekLimitsSource),
           Self.alertFreshness(source: s.weekLimitsSource,
                               eventTimestamp: s.weekEventTimestamp ?? s.eventTimestamp,
                               now: now).allowsProjectedDisplay,
           // Anchor, not display — same rule as the Claude path. Codex's OAuth text
           // is ISO-8601 today, but a legacy or fallback source supplying a relative
           // countdown would silently key the cache by `now`.
           let weekResetAt = UsageResetText.resetAnchorDate(kind: "Wk",
                                                            source: .codex,
                                                            raw: s.weekResetText,
                                                            now: observedAt),
           weekResetAt > max(now, observedAt),
           let weeklyAccountHash,
           matchingAccountHash.map({ $0 == weeklyAccountHash }) ?? true {
            // Bootstrap from existing transcripts while the live tracker
            // gathers a compatible quota interval.
            CodexWeeklyQuotaBootstrapScanner.debugLog("gate PASSED weekRemaining=\(s.weekRemainingPercent) resetText=\(s.weekResetText) parsedReset=\(weekResetAt.timeIntervalSince1970) source=\(s.weekLimitsSource?.rawValue ?? "none")")
            let bootstrapScopeIsCurrent = calibrationStore.ensureBootstrap(
                provider: "codex",
                root: CodexRunwayRecentSessionScanner.defaultRoot(),
                resetsAt: weekResetAt,
                windowMinutes: 10080,
                usedPercentPoints: Double(100 - s.weekRemainingPercent),
                accountHash: weeklyAccountHash,
                limitShape: s.hasFiveHourRateLimit ? "5h+weekly" : "weekly",
                sourceFamily: s.weekLimitsSource?.rawValue ?? "unknown",
                matchingPriceRevision: priceRevision,
                quotaObservedAt: observedAt,
                now: now,
                defaults: calibrationDefaults
            )
            calibrationStore.observeQuota(
                provider: "codex",
                remainingPercent: Double(s.weekRemainingPercent),
                // Codex supplies only an integer percent, so a 1pp quantum is the
                // smallest trustworthy drop.
                hasExactPercent: false,
                resetAt: weekResetAt,
                observedAt: observedAt,
                scope: WeeklyQuotaCalibrationScope(
                    provider: "codex",
                    accountHash: weeklyAccountHash,
                    sourceFamily: s.weekLimitsSource?.rawValue ?? "unknown",
                    limitShape: s.hasFiveHourRateLimit ? "5h+weekly" : "weekly",
                    priceRevision: priceRevision
                ),
                now: now,
                defaults: calibrationDefaults
            )
            weeklyCalibrationInput = (s, observedAt, weeklyAccountHash,
                                      bootstrapScopeIsCurrent ? priceRevision : nil)
        } else {
            weeklyCalibrationInput = nil
        }
    }

    /// OAuth quota data may only condition the account that was used for the
    /// request. This join also rejects an in-flight account switch: an A response
    /// completing after auth.json changes to B cannot be stamped under B.
    nonisolated static func weeklyCalibrationAccountHash(
        snapshot: CodexUsageSnapshot,
        currentAccountID: String?
    ) -> String? {
        let current = WeeklyQuotaCalibrationScope.hashAccount(currentAccountID)
        guard snapshot.weekLimitsSource == .oauth else { return current }
        guard let observed = snapshot.limitsAccountHash, observed == current else { return nil }
        return observed
    }

    nonisolated static func canCalibrateWeeklyQuota(source: CodexLimitsSource?) -> Bool {
        source == .oauth || source == .cliRPC
    }

    nonisolated static func oauthSnapshotMatchesCurrentAccount(
        _ snapshot: CodexUsageSnapshot,
        currentAccountID: String?
    ) -> Bool {
        guard snapshot.limitsSource == .oauth else { return true }
        let current = WeeklyQuotaCalibrationScope.hashAccount(currentAccountID)
        return snapshot.limitsAccountHash != nil && snapshot.limitsAccountHash == current
    }

    // MARK: - Auth health computation (Task 9b)

    private struct AuthInputs {
        let cliStatus: CLIAuthStatus
        let creds: CodexCredentialRead
        let binaryPresent: Bool
    }

    /// Computes and publishes the Codex auth verdict for one completed poll,
    /// using that poll's `CodexUsageFetchResult`. Async/IO inputs are gathered
    /// OFF the main actor; the stateful, single-instance `classify` and the
    /// publishing both run here on the main actor; then the verdict is pushed to
    /// the service so it can short-circuit the /status tmux probe when signed
    /// out. Invoked once per poll by the service's `authFetchResultHandler`.
    func handleAuthFetchResult(_ fetchResult: CodexUsageFetchResult,
                               allowSilentRecovery: Bool = true) async {
        if allowSilentRecovery, Self.shouldSilentlyRecheckAuth(fetchResult) {
            // A relaunch fixing the same saved login proves a process-local cache
            // can make the first rejection stale. Retry once before publishing an
            // alarming verdict; only the clean retry may reach the Fix surface.
            guard !silentAuthRecoveryInFlight else { return }
            guard let service else { return }
            silentAuthRecoveryInFlight = true
            let recoveredResult = await service.recheckAuthNow()
            silentAuthRecoveryInFlight = false
            await handleAuthFetchResult(recoveredResult, allowSilentRecovery: false)
            return
        }

        // Reentrancy guard (I2): overlapping polls (periodic + manual /
        // hidden→visible) can finish out of order across the `await`s below, and a
        // stale verdict could clobber a newer one. Capture a monotonic generation
        // up front; drop the publish + `updateAuthState` at the end if a newer
        // computation has since started. Only the newest-started poll can publish.
        authGeneration &+= 1
        let generation = authGeneration

        // F5 recovery: on a fetch failure→success transition, drop the throttled
        // CLI-status cache so a stale `.signedOut` can't linger up to
        // `cliStatusReprobeInterval` (120s) after a re-login. Done synchronously
        // before any `await`, so it is atomic w.r.t. other main-actor code.
        let fetchIsOK: Bool = { if case .ok = fetchResult { return true } else { return false } }()
        if fetchIsOK, !previousAuthFetchWasOK { cliStatusCache = nil }
        previousAuthFetchWasOK = fetchIsOK

        let inputs = await Self.gatherAuthInputs(fetchResult: fetchResult)
        var state = authClassifier.classify(cliStatus: inputs.cliStatus,
                                            creds: inputs.creds,
                                            lastFetch: fetchResult,
                                            binaryPresent: inputs.binaryPresent,
                                            now: Date())
        // Success-path authoritative override. A healthy fetch resolves to `.ok`
        // via the classifier (and resets its debounce), but the CLI may have been
        // logged out live while a cached token still fetches. Consult the
        // THROTTLED authoritative probe so a live logout surfaces within one poll
        // instead of after the cached token stops working. Only a DEFINITIVE
        // `.signedOut` overrides; ambiguous/`.unknown` stays `.ok`. The non-`.ok`
        // fetch path already runs the full stateful classifier — leave it alone.
        //
        // Credential-agreement gate (I7b): a working fetch proves the account is
        // usable, so a fragile probe `.signedOut` must NOT flip it on its own.
        // Require corroboration from on-disk credentials — override to
        // `.signedOut` only when the probe says signed-out AND the OAuth creds
        // are actually absent. A present token + a parser hiccup stays `.ok`.
        // The creds read is a synchronous FileManager read; it runs OFF the main
        // actor via `readCodexCredentials` (this repo is main-thread-stall
        // sensitive), preserving the two-signal (probe `.signedOut` AND creds
        // `.absent`) override semantics.
        if case .ok = fetchResult, state == .ok {
            let cli = await throttledCodexAuthStatus()
            if Self.successPathState(cli: cli) == .signedOut,
               await Self.readCodexCredentials() == .absent {
                state = .signedOut
            }
        }
        // Credentials are fine but no usage figures have ever landed — say so,
        // rather than spinning "reconnecting…" at a state that will never resolve
        // on its own. `.idle` renders the calm "no active session" cell.
        //
        // Every term here is load-bearing; none is defensive padding.
        //
        //   `!fetchIsOK` — a successful fetch must never be promoted. `apply()`
        //   and this handler are separate main-actor hops with no guaranteed
        //   order, so on success `lastUpdate` may still be nil here. Omitting
        //   this announced "no active session" at the instant data arrived;
        //   testHandleAuthFetchResultOkPublishesSilentOk pins it.
        //
        //   `!isUpdating` — a manual refresh is in flight (set by `refreshNow`,
        //   cleared by `apply()` or a 65s timeout). Do not declare a terminal
        //   state while an attempt is still running.
        //
        //   `lastUpdate == nil` — nothing has ever been applied. Note this is
        //   narrower than "no usage figures ever landed": `apply()` stamps it for
        //   any snapshot, including account/model fragments and
        //   rate-limits-unavailable markers. That errs toward staying on
        //   "reconnecting…" rather than falsely claiming idle, which is the safe
        //   direction.
        if state == .ok, !fetchIsOK, lastUpdate == nil, !isUpdating {
            state = .idle
        }

        // Drop a stale verdict: a newer poll began while we awaited above.
        guard generation == authGeneration else { return }
        applyAuthState(state)
        await service?.updateAuthState(state, generation: generation)
    }

    nonisolated static func shouldSilentlyRecheckAuth(_ result: CodexUsageFetchResult) -> Bool {
        if case .unauthorized = result { return true }
        return false
    }

    /// Throttled authoritative `codex login status` probe for the SUCCESS path.
    /// Re-probes at most once per `cliStatusReprobeInterval` (120s); between
    /// probes returns the cached value; `.unknown` until the first probe. The
    /// subprocess runs via the nonisolated static probe (off-main); the cache
    /// read/write happens here on the main actor.
    private func throttledCodexAuthStatus() async -> CLIAuthStatus {
        let now = Date()
        if Self.shouldReprobe(lastAt: cliStatusCache?.at, now: now, interval: Self.cliStatusReprobeInterval) {
            let status = await CLIAuthStatusProbe.probeCodexLoginStatus()
            cliStatusCache = (status, now)
            return status
        }
        return cliStatusCache?.status ?? .unknown
    }

    /// Pure success-path mapping from the authoritative CLI status alone: only a
    /// DEFINITIVE `.signedOut` maps to signed-out; every other status
    /// (`.signedIn` / `.unknown` / `.cliMissing`) stays `.ok`. NOTE: on its own
    /// this is necessary but NOT sufficient to flip a working account — the call
    /// site (`handleAuthFetchResult`, I7b) additionally requires the on-disk
    /// OAuth creds to be `.absent` before actually overriding a healthy fetch.
    nonisolated static func successPathState(cli: CLIAuthStatus) -> UsageAuthState {
        cli == .signedOut ? .signedOut : .ok
    }

    /// Pure throttle predicate: re-probe when never probed (`nil`) or when the
    /// last probe is at least `interval` old; otherwise reuse the cached value.
    nonisolated static func shouldReprobe(lastAt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAt else { return true }
        return now.timeIntervalSince(lastAt) >= interval
    }

    /// Pure mapping from an auth verdict to the two published surfaces. Kept
    /// separate and internal so it is unit-testable with no subprocess/network.
    func applyAuthState(_ state: UsageAuthState) {
        let s = UsageAuthStatus.make(provider: .codex, state: state)
        // F7: `applyAuthState` runs every poll but the verdict rarely changes.
        // Guard the publish so an unchanged status doesn't fire a needless
        // `objectWillChange` (and the SwiftUI invalidation it triggers) each
        // poll. The notifier call stays OUTSIDE the guard: it is a stateful
        // one-shot that dedupes internally, so its per-poll semantics are
        // preserved regardless of whether the published surface changed.
        if authStatus != s {
            authStatus = s
        }
        if !AppRuntime.isRunningTests {
            Task { await Self.authNotifier.onStatus(s, provider: .codex) }
        }
    }

    /// Gathers the classifier's IO inputs off the main actor. A successful
    /// fetch is authoritative on its own: `classify` returns `.ok` from the
    /// `lastFetch == .ok` path *before* it reads creds/binary/cliStatus, so on a
    /// healthy poll we skip ALL IO — no auth-file read, no `which` login-shell,
    /// and no (up to 5s) `codex login status` subprocess. The placeholder inputs
    /// below are never consulted by `classify` in the `.ok` case.
    private nonisolated static func gatherAuthInputs(fetchResult: CodexUsageFetchResult) async -> AuthInputs {
        if case .ok = fetchResult {
            return AuthInputs(cliStatus: .unknown, creds: .absent, binaryPresent: false)
        }
        let creds = CodexOAuthCredentials().resolveRead()
        let override = UserDefaults.standard.string(forKey: CodexResumeSettings.Keys.binaryOverride)
        // Deterministic, subprocess-free disk check (see `CLIBinaryPresence`).
        // The old `resolveBinary` path spawns a login shell + brew/npm probes
        // with no timeout, so a transient flake (cold shell after wake, fork
        // failure under memory pressure) could report "not installed" for an
        // installed CLI and drive a false alarm. A FileManager check never flakes.
        let binaryPresent = CLIBinaryPresence.codexInstalled(overridePath: override)
        let cliStatus = await CLIAuthStatusProbe.probeCodexLoginStatus()
        return AuthInputs(cliStatus: cliStatus, creds: creds, binaryPresent: binaryPresent)
    }

    /// Off-main result-typed read of the on-disk Codex auth file for the
    /// success-path override's credential-agreement gate (I7b). `resolveRead()`
    /// is a synchronous FileManager read; running it inside this `nonisolated
    /// async` helper keeps it off the main actor (this repo is main-thread-stall
    /// sensitive), mirroring how `gatherAuthInputs` reads creds off-main.
    private nonisolated static func readCodexCredentials() async -> CodexCredentialRead {
        CodexOAuthCredentials().resolveRead()
    }

    private static func alertFreshness(source: CodexLimitsSource?, eventTimestamp: Date?, now: Date = Date()) -> UsageLimitAlertFreshness {
        switch source {
        case .oauth, .cliRPC, .statusProbe:
            guard let eventTimestamp, now.timeIntervalSince(eventTimestamp) <= 3 * 60 else {
                return .stale
            }
            return .fresh
        case .jsonlFallback:
            guard let eventTimestamp else { return .stale }
            let age = now.timeIntervalSince(eventTimestamp)
            if age <= 3 * 60 { return .fresh }
            if age <= 10 * 60 { return .recentCached }
            return .stale
        case nil:
            return .stale
        }
    }

    private static func recordProjectionDiagnostics(_ value: String,
                                                    estimate: UsageLimitProjectionEstimate?,
                                                    provider: UsageLimitAlertProvider) {
        let defaults = projectionDiagnosticsDefaults
        let textKey: String
        let runoutKey: String
        let observedKey: String
        switch provider {
        case .codex:
            textKey = PreferencesKey.usageLimitDiagnosticsCodexProjection
            runoutKey = PreferencesKey.usageLimitDiagnosticsCodexProjectionRunoutAt
            observedKey = PreferencesKey.usageLimitDiagnosticsCodexProjectionObservedAt
        case .claude:
            textKey = PreferencesKey.usageLimitDiagnosticsClaudeProjection
            runoutKey = PreferencesKey.usageLimitDiagnosticsClaudeProjectionRunoutAt
            observedKey = PreferencesKey.usageLimitDiagnosticsClaudeProjectionObservedAt
        }
        defaults.set(value, forKey: textKey)
        defaults.set(estimate?.runoutAt.timeIntervalSince1970 ?? 0, forKey: runoutKey)
        defaults.set(estimate?.observedAt.timeIntervalSince1970 ?? 0, forKey: observedKey)
    }

}

enum UsageLimitAlertProvider: String {
    case codex
    case claude

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        }
    }

    var resetSource: UsageTrackingSource {
        switch self {
        case .codex: return .codex
        case .claude: return .claude
        }
    }
}

struct UsageLimitSnapshot: Equatable {
    let provider: UsageLimitAlertProvider
    let fiveHourRemainingPercent: Int
    let fiveHourRemainingPercentExact: Double?
    let fiveHourResetText: String
    let hasFiveHourRateLimit: Bool
    let weeklyRemainingPercent: Int
    let weeklyRemainingPercentExact: Double?
    let weeklyResetText: String
    let hasWeeklyRateLimit: Bool
    let fiveHourFreshness: UsageLimitAlertFreshness
    let weeklyFreshness: UsageLimitAlertFreshness
    let observedAt: Date?
    let fiveHourObservedAt: Date?
    let weeklyObservedAt: Date?
    let sourceDescription: String?
    let fiveHourSourceDescription: String?
    let weeklySourceDescription: String?

    init(provider: UsageLimitAlertProvider,
         fiveHourRemainingPercent: Int,
         fiveHourRemainingPercentExact: Double? = nil,
         fiveHourResetText: String,
         hasFiveHourRateLimit: Bool,
         weeklyRemainingPercent: Int,
         weeklyRemainingPercentExact: Double? = nil,
         weeklyResetText: String,
         hasWeeklyRateLimit: Bool,
         freshness: UsageLimitAlertFreshness = .fresh,
         fiveHourFreshness: UsageLimitAlertFreshness? = nil,
         weeklyFreshness: UsageLimitAlertFreshness? = nil,
         observedAt: Date? = nil,
         fiveHourObservedAt: Date? = nil,
         weeklyObservedAt: Date? = nil,
         sourceDescription: String? = nil,
         fiveHourSourceDescription: String? = nil,
         weeklySourceDescription: String? = nil) {
        self.provider = provider
        self.fiveHourRemainingPercent = fiveHourRemainingPercent
        self.fiveHourRemainingPercentExact = fiveHourRemainingPercentExact
        self.fiveHourResetText = fiveHourResetText
        self.hasFiveHourRateLimit = hasFiveHourRateLimit
        self.weeklyRemainingPercent = weeklyRemainingPercent
        self.weeklyRemainingPercentExact = weeklyRemainingPercentExact
        self.weeklyResetText = weeklyResetText
        self.hasWeeklyRateLimit = hasWeeklyRateLimit
        self.fiveHourFreshness = fiveHourFreshness ?? freshness
        self.weeklyFreshness = weeklyFreshness ?? freshness
        self.observedAt = observedAt
        self.fiveHourObservedAt = fiveHourObservedAt ?? observedAt
        self.weeklyObservedAt = weeklyObservedAt ?? observedAt
        self.sourceDescription = sourceDescription
        self.fiveHourSourceDescription = fiveHourSourceDescription ?? sourceDescription
        self.weeklySourceDescription = weeklySourceDescription ?? sourceDescription
    }
}

enum UsageLimitAlertFreshness: Equatable {
    case fresh
    case recentCached
    case stale

    var allowsImmediateAlerts: Bool {
        self != .stale
    }

    /// Display-only burn projections can use recent cache; notification projections remain fresh-only.
    var allowsProjectedDisplay: Bool {
        self != .stale
    }

    var allowsProjectedAlerts: Bool {
        self == .fresh
    }

    var diagnosticsLabel: String {
        switch self {
        case .fresh: return "fresh"
        case .recentCached: return "recent cache"
        case .stale: return "stale"
        }
    }
}

enum UsageLimitAlertWindow: String {
    case fiveHour
    case weekly

    var title: String {
        switch self {
        case .fiveHour: return "5h"
        case .weekly: return "weekly"
        }
    }

}

enum UsageLimitAlertKind {
    case approaching
    case projectedExhaustion
    case exhausted
    case resetComplete
}

struct UsageLimitAlertEvent: Equatable {
    let provider: UsageLimitAlertProvider
    let kind: UsageLimitAlertKind
    let window: UsageLimitAlertWindow
    let remainingPercent: Int
    let resetDate: Date?
    let identifier: String
    let projectedSecondsUntilEmpty: TimeInterval?

    init(provider: UsageLimitAlertProvider,
         kind: UsageLimitAlertKind,
         window: UsageLimitAlertWindow,
         remainingPercent: Int,
         resetDate: Date?,
         identifier: String,
         projectedSecondsUntilEmpty: TimeInterval? = nil) {
        self.provider = provider
        self.kind = kind
        self.window = window
        self.remainingPercent = remainingPercent
        self.resetDate = resetDate
        self.identifier = identifier
        self.projectedSecondsUntilEmpty = projectedSecondsUntilEmpty
    }

    var title: String {
        switch kind {
        case .approaching:
            return localizedWindowTitle(
                fiveHour: LocalizedStringResource(
                    "\(provider.title) 5h usage is low",
                    comment: "Notification title for a provider five-hour usage window approaching its alert threshold."
                ),
                weekly: LocalizedStringResource(
                    "\(provider.title) weekly usage is low",
                    comment: "Notification title for a provider weekly usage window approaching its alert threshold."
                )
            )
        case .projectedExhaustion:
            return localizedWindowTitle(
                fiveHour: LocalizedStringResource(
                    "\(provider.title) 5h usage is burning fast",
                    comment: "Notification title for a provider five-hour usage window projected to exhaust soon."
                ),
                weekly: LocalizedStringResource(
                    "\(provider.title) weekly usage is burning fast",
                    comment: "Notification title for a provider weekly usage window projected to exhaust soon."
                )
            )
        case .exhausted:
            return localizedWindowTitle(
                fiveHour: LocalizedStringResource(
                    "\(provider.title) 5h limit is exhausted",
                    comment: "Notification title for an exhausted provider five-hour usage window."
                ),
                weekly: LocalizedStringResource(
                    "\(provider.title) weekly limit is exhausted",
                    comment: "Notification title for an exhausted provider weekly usage window."
                )
            )
        case .resetComplete:
            return String(
                localized: "\(provider.title) 5h is back again",
                comment: "Notification title shown when a provider five-hour usage window resets."
            )
        }
    }

    private func localizedWindowTitle(
        fiveHour: LocalizedStringResource,
        weekly: LocalizedStringResource
    ) -> String {
        String(localized: window == .fiveHour ? fiveHour : weekly)
    }

    var body: String {
        switch kind {
        case .approaching:
            return Self.limitPressureBody(
                remainingPercent: remainingPercent,
                window: window,
                resetDate: resetDate,
                projectedSecondsUntilEmpty: projectedSecondsUntilEmpty
            )
        case .projectedExhaustion:
            return Self.limitPressureBody(
                remainingPercent: remainingPercent,
                window: window,
                resetDate: resetDate,
                projectedSecondsUntilEmpty: projectedSecondsUntilEmpty
            )
        case .exhausted:
            if let resetDuration = Self.resetDuration(resetDate) {
                return String(
                    localized: "0% remaining. Reset in \(resetDuration).",
                    comment: "Notification body shown for an exhausted usage window with a reset estimate."
                )
            }
            return String(
                localized: "0% remaining.",
                comment: "Notification body shown for an exhausted usage window without a reset estimate."
            )
        case .resetComplete:
            return String(
                localized: "The 5h limit window has reset.",
                comment: "Notification body shown when a provider five-hour usage window resets."
            )
        }
    }

    private static func limitPressureBody(remainingPercent: Int,
                                          window: UsageLimitAlertWindow,
                                          resetDate: Date?,
                                          projectedSecondsUntilEmpty: TimeInterval?) -> String {
        let resetDuration = resetDuration(resetDate)
        switch (projectedSecondsUntilEmpty, resetDuration) {
        case let (.some(projectedSeconds), .some(resetDuration)):
            return String(
                localized: "\(remainingPercent)% remaining, burning to empty in about \(formatDuration(projectedSeconds)), reset in \(resetDuration).",
                comment: "Complete notification body for a usage window with a burn projection and reset estimate."
            )
        case let (.some(projectedSeconds), .none):
            return String(
                localized: "\(remainingPercent)% remaining, burning to empty in about \(formatDuration(projectedSeconds)).",
                comment: "Complete notification body for a usage window with a burn projection and no reset estimate."
            )
        case let (.none, .some(resetDuration)):
            switch window {
            case .fiveHour:
                return String(
                    localized: "\(remainingPercent)% remaining, for the 5h limit, reset in \(resetDuration).",
                    comment: "Complete notification body for a five-hour usage window with a reset estimate and no burn projection."
                )
            case .weekly:
                return String(
                    localized: "\(remainingPercent)% remaining, for the weekly limit, reset in \(resetDuration).",
                    comment: "Complete notification body for a weekly usage window with a reset estimate and no burn projection."
                )
            }
        case (.none, .none):
            switch window {
            case .fiveHour:
                return String(
                    localized: "\(remainingPercent)% remaining, for the 5h limit.",
                    comment: "Complete notification body for a five-hour usage window with no projection or reset estimate."
                )
            case .weekly:
                return String(
                    localized: "\(remainingPercent)% remaining, for the weekly limit.",
                    comment: "Complete notification body for a weekly usage window with no projection or reset estimate."
                )
            }
        }
    }

    private static func resetDuration(_ resetDate: Date?) -> String? {
        guard let resetDate else { return nil }
        let seconds = resetDate.timeIntervalSince(Date())
        guard seconds > 0 else { return nil }
        return formatDuration(seconds)
    }

    static func formatDuration(
        _ seconds: TimeInterval,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        let style = Duration.UnitsFormatStyle(
            allowedUnits: [.days, .hours, .minutes],
            width: .abbreviated,
            maximumUnitCount: 2
        )
        .locale(locale)
        return Duration.seconds(Double(minutes * 60)).formatted(style)
    }
}

struct UsageLimitAlertDiagnosticsStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func recordSnapshot(_ snapshot: UsageLimitSnapshot, now: Date = Date()) {
        defaults.set(sourceSummary(for: snapshot), forKey: keys(for: snapshot.provider).source)
        defaults.set(freshnessSummary(for: snapshot), forKey: keys(for: snapshot.provider).freshness)
        defaults.set((snapshot.observedAt ?? now).timeIntervalSince1970, forKey: keys(for: snapshot.provider).observedAt)
    }

    func recordImmediateAlert(_ event: UsageLimitAlertEvent, now: Date = Date()) {
        defaults.set(alertSummary(for: event), forKey: keys(for: event.provider).lastAlertSummary)
        defaults.set(now.timeIntervalSince1970, forKey: keys(for: event.provider).lastAlertAt)
    }

    func recordDelivery(_ summary: String, provider: UsageLimitAlertProvider, now: Date = Date()) {
        defaults.set(summary, forKey: keys(for: provider).delivery)
        defaults.set(now.timeIntervalSince1970, forKey: keys(for: provider).deliveryAt)
    }

    func recordScheduledReset(_ event: UsageLimitAlertEvent) {
        guard let resetDate = event.resetDate else {
            clearScheduledReset(provider: event.provider)
            return
        }
        defaults.set(resetDate.timeIntervalSince1970, forKey: keys(for: event.provider).nextResetReminderAt)
    }

    func clearScheduledReset(provider: UsageLimitAlertProvider) {
        defaults.removeObject(forKey: keys(for: provider).nextResetReminderAt)
    }

    private func sourceSummary(for snapshot: UsageLimitSnapshot) -> String {
        let fiveHour = clean(snapshot.fiveHourSourceDescription) ?? "none"
        let weekly = clean(snapshot.weeklySourceDescription) ?? "none"
        if fiveHour == weekly { return fiveHour }
        return "5h \(fiveHour) / Wk \(weekly)"
    }

    private func freshnessSummary(for snapshot: UsageLimitSnapshot) -> String {
        let fiveHour = snapshot.fiveHourFreshness.diagnosticsLabel
        let weekly = snapshot.weeklyFreshness.diagnosticsLabel
        if fiveHour == weekly { return fiveHour }
        return "5h \(fiveHour) / Wk \(weekly)"
    }

    private func alertSummary(for event: UsageLimitAlertEvent) -> String {
        switch event.kind {
        case .approaching:
            if let seconds = event.projectedSecondsUntilEmpty {
                return "\(event.window.title) low, \(event.remainingPercent)% left, empty in \(Self.formatDuration(seconds))"
            }
            return "\(event.window.title) low, \(event.remainingPercent)% left"
        case .projectedExhaustion:
            if let seconds = event.projectedSecondsUntilEmpty {
                return "\(event.window.title) projected empty in \(Self.formatDuration(seconds)), \(event.remainingPercent)% left"
            }
            return "\(event.window.title) projected empty, \(event.remainingPercent)% left"
        case .exhausted:
            return "\(event.window.title) exhausted"
        case .resetComplete:
            return "5h reset complete"
        }
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        let days = minutes / (24 * 60)
        if days > 0 {
            let hours = (minutes % (24 * 60)) / 60
            if hours == 0 { return "\(days)d" }
            return "\(days)d \(hours)h"
        }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if remainingMinutes == 0 { return "\(hours)h" }
        return "\(hours)h \(remainingMinutes)m"
    }

    private func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func keys(for provider: UsageLimitAlertProvider) -> Keys {
        switch provider {
        case .codex:
            return Keys(
                source: PreferencesKey.usageLimitDiagnosticsCodexSource,
                freshness: PreferencesKey.usageLimitDiagnosticsCodexFreshness,
                observedAt: PreferencesKey.usageLimitDiagnosticsCodexObservedAt,
                lastAlertSummary: PreferencesKey.usageLimitDiagnosticsCodexLastAlertSummary,
                lastAlertAt: PreferencesKey.usageLimitDiagnosticsCodexLastAlertAt,
                delivery: PreferencesKey.usageLimitDiagnosticsCodexDelivery,
                deliveryAt: PreferencesKey.usageLimitDiagnosticsCodexDeliveryAt,
                nextResetReminderAt: PreferencesKey.usageLimitDiagnosticsCodexNextResetReminderAt
            )
        case .claude:
            return Keys(
                source: PreferencesKey.usageLimitDiagnosticsClaudeSource,
                freshness: PreferencesKey.usageLimitDiagnosticsClaudeFreshness,
                observedAt: PreferencesKey.usageLimitDiagnosticsClaudeObservedAt,
                lastAlertSummary: PreferencesKey.usageLimitDiagnosticsClaudeLastAlertSummary,
                lastAlertAt: PreferencesKey.usageLimitDiagnosticsClaudeLastAlertAt,
                delivery: PreferencesKey.usageLimitDiagnosticsClaudeDelivery,
                deliveryAt: PreferencesKey.usageLimitDiagnosticsClaudeDeliveryAt,
                nextResetReminderAt: PreferencesKey.usageLimitDiagnosticsClaudeNextResetReminderAt
            )
        }
    }

    private struct Keys {
        let source: String
        let freshness: String
        let observedAt: String
        let lastAlertSummary: String
        let lastAlertAt: String
        let delivery: String
        let deliveryAt: String
        let nextResetReminderAt: String
    }
}

final class UsageLimitAlertEvaluator {
    private var previousSnapshots: [UsageLimitAlertProvider: UsageLimitSnapshot] = [:]
    private let defaults: UserDefaults
    private var previousSnapshotTimes: [UsageLimitAlertProvider: Date] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func evaluate(snapshot: UsageLimitSnapshot, now: Date = Date()) -> [UsageLimitAlertEvent] {
        guard alertsEnabled, providerEnabled(snapshot.provider) else {
            previousSnapshots[snapshot.provider] = snapshot
            previousSnapshotTimes[snapshot.provider] = snapshot.observedAt ?? now
            return []
        }

        var events: [UsageLimitAlertEvent] = []
        let previous = previousSnapshots[snapshot.provider]
        let fallbackPreviousTime = previous?.observedAt ?? previousSnapshotTimes[snapshot.provider]
        let fiveHourPreviousTime = previous?.fiveHourObservedAt ?? fallbackPreviousTime
        let weeklyPreviousTime = previous?.weeklyObservedAt ?? fallbackPreviousTime
        let fiveHourCurrentTime = snapshot.fiveHourObservedAt ?? snapshot.observedAt ?? now
        let weeklyCurrentTime = snapshot.weeklyObservedAt ?? snapshot.observedAt ?? now
        events.append(contentsOf: projectedExhaustionEvents(snapshot: snapshot, now: now))
        events.append(contentsOf: pressureEvents(
            window: .fiveHour,
            provider: snapshot.provider,
            remainingPercent: snapshot.fiveHourRemainingPercent,
            resetText: snapshot.fiveHourResetText,
            hasRateLimit: snapshot.hasFiveHourRateLimit,
            freshness: snapshot.fiveHourFreshness,
            previousRemainingPercent: previous?.fiveHourRemainingPercent,
            previousFreshness: previous?.fiveHourFreshness,
            previousTime: fiveHourPreviousTime,
            currentTime: fiveHourCurrentTime,
            now: now
        ))
        events.append(contentsOf: pressureEvents(
            window: .weekly,
            provider: snapshot.provider,
            remainingPercent: snapshot.weeklyRemainingPercent,
            resetText: snapshot.weeklyResetText,
            hasRateLimit: snapshot.hasWeeklyRateLimit,
            freshness: snapshot.weeklyFreshness,
            previousRemainingPercent: previous?.weeklyRemainingPercent,
            previousFreshness: previous?.weeklyFreshness,
            previousTime: weeklyPreviousTime,
            currentTime: weeklyCurrentTime,
            now: now
        ))

        if let resetEvent = fiveHourResetCompleteEvent(snapshot: snapshot, now: now) {
            events.append(resetEvent)
        }

        previousSnapshots[snapshot.provider] = snapshot
        previousSnapshotTimes[snapshot.provider] = snapshot.observedAt ?? now
        return events
    }

    func scheduledFiveHourReset(snapshot: UsageLimitSnapshot, now: Date = Date()) -> UsageLimitAlertEvent? {
        guard alertsEnabled,
              providerEnabled(snapshot.provider),
              resetCompleteEnabled,
              snapshot.fiveHourFreshness.allowsImmediateAlerts,
              snapshot.hasFiveHourRateLimit,
              let resetDate = UsageResetText.resetDate(kind: "5h", source: snapshot.provider.resetSource, raw: snapshot.fiveHourResetText, now: now),
              resetDate.timeIntervalSince(now) > 1 else {
            return nil
        }
        let key = resetKey(raw: snapshot.fiveHourResetText, date: resetDate)
        return UsageLimitAlertEvent(
            provider: snapshot.provider,
            kind: .resetComplete,
            window: .fiveHour,
            remainingPercent: snapshot.fiveHourRemainingPercent,
            resetDate: resetDate,
            identifier: "\(snapshot.provider.rawValue)-limit-reset-five-hour-\(key)"
        )
    }

    private var alertsEnabled: Bool {
        if let value = defaults.object(forKey: PreferencesKey.usageLimitNotificationsEnabled) as? Bool {
            return value
        }
        return defaults.object(forKey: PreferencesKey.codexLimitNotificationsEnabled) as? Bool ?? true
    }

    private func providerEnabled(_ provider: UsageLimitAlertProvider) -> Bool {
        switch provider {
        case .codex:
            return defaults.object(forKey: PreferencesKey.usageLimitNotificationCodexEnabled) as? Bool ?? true
        case .claude:
            return defaults.object(forKey: PreferencesKey.usageLimitNotificationClaudeEnabled) as? Bool ?? true
        }
    }

    private var approachingEnabled: Bool {
        defaults.object(forKey: PreferencesKey.usageLimitNotificationApproachingEnabled) as? Bool ?? true
    }

    private var projectedEnabled: Bool {
        if let value = defaults.object(forKey: PreferencesKey.usageLimitNotificationProjectedEnabled) as? Bool {
            return value
        }
        return approachingEnabled
    }

    private var exhaustedEnabled: Bool {
        defaults.object(forKey: PreferencesKey.usageLimitNotificationExhaustedEnabled) as? Bool ?? true
    }

    private var resetCompleteEnabled: Bool {
        defaults.object(forKey: PreferencesKey.usageLimitNotificationFiveHourResetEnabled) as? Bool ?? true
    }

    private var thresholdPercent: Int {
        let stored = defaults.object(forKey: PreferencesKey.usageLimitNotificationThresholdPercent) as? Int
            ?? defaults.object(forKey: PreferencesKey.codexLimitNotificationThresholdPercent) as? Int
            ?? 10
        return min(max(stored, 1), 50)
    }

    private var predictionHorizonSeconds: TimeInterval { 60 * 60 }

    private func projectedExhaustionEvents(snapshot: UsageLimitSnapshot, now: Date) -> [UsageLimitAlertEvent] {
        guard projectedEnabled,
              let previous = previousSnapshots[snapshot.provider] else {
            return []
        }
        let fallbackPreviousTime = previous.observedAt ?? previousSnapshotTimes[snapshot.provider]
        let fiveHourPreviousTime = previous.fiveHourObservedAt ?? fallbackPreviousTime
        let weeklyPreviousTime = previous.weeklyObservedAt ?? fallbackPreviousTime
        let fiveHourCurrentTime = snapshot.fiveHourObservedAt ?? snapshot.observedAt ?? now
        let weeklyCurrentTime = snapshot.weeklyObservedAt ?? snapshot.observedAt ?? now

        return [
            projectedExhaustionEvent(
                window: .fiveHour,
                provider: snapshot.provider,
                previousRemainingPercent: previous.fiveHourRemainingPercent,
                previousRemainingPercentExact: previous.fiveHourRemainingPercentExact,
                currentRemainingPercent: snapshot.fiveHourRemainingPercent,
                currentRemainingPercentExact: snapshot.fiveHourRemainingPercentExact,
                resetText: snapshot.fiveHourResetText,
                hasRateLimit: snapshot.hasFiveHourRateLimit,
                currentFreshness: snapshot.fiveHourFreshness,
                previousFreshness: previous.fiveHourFreshness,
                previousTime: fiveHourPreviousTime ?? fiveHourCurrentTime,
                currentTime: fiveHourCurrentTime,
                now: now
            ),
            projectedExhaustionEvent(
                window: .weekly,
                provider: snapshot.provider,
                previousRemainingPercent: previous.weeklyRemainingPercent,
                previousRemainingPercentExact: previous.weeklyRemainingPercentExact,
                currentRemainingPercent: snapshot.weeklyRemainingPercent,
                currentRemainingPercentExact: snapshot.weeklyRemainingPercentExact,
                resetText: snapshot.weeklyResetText,
                hasRateLimit: snapshot.hasWeeklyRateLimit,
                currentFreshness: snapshot.weeklyFreshness,
                previousFreshness: previous.weeklyFreshness,
                previousTime: weeklyPreviousTime ?? weeklyCurrentTime,
                currentTime: weeklyCurrentTime,
                now: now
            )
        ].compactMap { $0 }
    }

    private func projectedExhaustionEvent(window: UsageLimitAlertWindow,
                                          provider: UsageLimitAlertProvider,
                                          previousRemainingPercent: Int,
                                          previousRemainingPercentExact: Double?,
                                          currentRemainingPercent: Int,
                                          currentRemainingPercentExact: Double?,
                                          resetText: String,
                                          hasRateLimit: Bool,
                                          currentFreshness: UsageLimitAlertFreshness,
                                          previousFreshness: UsageLimitAlertFreshness,
                                          previousTime: Date,
                                          currentTime: Date,
                                          now: Date) -> UsageLimitAlertEvent? {
        guard hasRateLimit else { return nil }
        guard currentFreshness.allowsProjectedAlerts, previousFreshness.allowsProjectedAlerts else { return nil }
        let elapsed = currentTime.timeIntervalSince(previousTime)
        guard elapsed >= 60 else { return nil }

        let previousRemaining = Self.remainingPercent(exact: previousRemainingPercentExact, fallback: previousRemainingPercent)
        let currentRemaining = Self.remainingPercent(exact: currentRemainingPercentExact, fallback: currentRemainingPercent)
        guard currentRemaining > Double(thresholdPercent),
              previousRemaining > currentRemaining else {
            return nil
        }

        let percentBurned = previousRemaining - currentRemaining
        let secondsUntilEmpty = currentRemaining / (percentBurned / elapsed)
        guard secondsUntilEmpty > 0,
              secondsUntilEmpty <= predictionHorizonSeconds else {
            return nil
        }

        let resetDate = UsageResetText.resetDate(
            kind: window == .fiveHour ? "5h" : "Wk",
            source: provider.resetSource,
            raw: resetText,
            now: currentTime
        )
        let projectedRunoutAt = currentTime.addingTimeInterval(secondsUntilEmpty)
        guard let resetDate,
              resetDate > now,
              projectedRunoutAt > now,
              projectedRunoutAt < resetDate else {
            return nil
        }

        let key = resetKey(raw: resetText, date: resetDate)
        let urgencyBucket = projectionUrgencyBucket(secondsUntilEmpty: secondsUntilEmpty)
        let dedupeKey = "\(provider.rawValue)-limit-alert-\(window.rawValue)-projectedExhaustion-\(urgencyBucket)-\(key)"
        guard !defaults.bool(forKey: dedupeKey) else { return nil }
        defaults.set(true, forKey: dedupeKey)

        return UsageLimitAlertEvent(
            provider: provider,
            kind: .projectedExhaustion,
            window: window,
            remainingPercent: clampPercent(currentRemainingPercent),
            resetDate: resetDate,
            identifier: dedupeKey,
            projectedSecondsUntilEmpty: secondsUntilEmpty
        )
    }

    private static func remainingPercent(exact: Double?, fallback: Int) -> Double {
        guard let exact, exact.isFinite else { return Double(clampPercent(fallback)) }
        return max(0, min(100, exact))
    }

    private func projectionUrgencyBucket(secondsUntilEmpty: TimeInterval) -> String {
        if secondsUntilEmpty <= 10 * 60 { return "10m" }
        if secondsUntilEmpty <= 30 * 60 { return "30m" }
        return "60m"
    }

    private func pressureEvents(window: UsageLimitAlertWindow,
                                provider: UsageLimitAlertProvider,
                                remainingPercent: Int,
                                resetText: String,
                                hasRateLimit: Bool,
                                freshness: UsageLimitAlertFreshness,
                                previousRemainingPercent: Int?,
                                previousFreshness: UsageLimitAlertFreshness?,
                                previousTime: Date?,
                                currentTime: Date,
                                now: Date) -> [UsageLimitAlertEvent] {
        guard hasRateLimit else { return [] }
        guard freshness.allowsImmediateAlerts else { return [] }
        let remaining = clampPercent(remainingPercent)
        guard remaining <= thresholdPercent else { return [] }

        let resetDate = UsageResetText.resetDate(kind: window == .fiveHour ? "5h" : "Wk", source: provider.resetSource, raw: resetText, now: now)
        let projectedSecondsUntilEmpty = pressureProjectionSecondsUntilEmpty(
            currentRemainingPercent: remaining,
            resetDate: resetDate,
            currentFreshness: freshness,
            previousRemainingPercent: previousRemainingPercent,
            previousFreshness: previousFreshness,
            previousTime: previousTime,
            currentTime: currentTime,
            now: now
        )
        let key = resetKey(raw: resetText, date: resetDate)
        let kind: UsageLimitAlertKind = remaining <= 0 ? .exhausted : .approaching
        guard (kind == .approaching && approachingEnabled) || (kind == .exhausted && exhaustedEnabled) else { return [] }
        let dedupeKey = "\(provider.rawValue)-limit-alert-\(window.rawValue)-\(kind)-\(key)"
        guard !defaults.bool(forKey: dedupeKey) else { return [] }
        defaults.set(true, forKey: dedupeKey)

        return [
            UsageLimitAlertEvent(
                provider: provider,
                kind: kind,
                window: window,
                remainingPercent: remaining,
                resetDate: resetDate,
                identifier: dedupeKey,
                projectedSecondsUntilEmpty: projectedSecondsUntilEmpty
            )
        ]
    }

    private func pressureProjectionSecondsUntilEmpty(currentRemainingPercent: Int,
                                                     resetDate: Date?,
                                                     currentFreshness: UsageLimitAlertFreshness,
                                                     previousRemainingPercent: Int?,
                                                     previousFreshness: UsageLimitAlertFreshness?,
                                                     previousTime: Date?,
                                                     currentTime: Date,
                                                     now: Date) -> TimeInterval? {
        guard currentRemainingPercent > 0,
              let resetDate,
              resetDate > now,
              currentFreshness.allowsProjectedAlerts,
              previousFreshness?.allowsProjectedAlerts == true,
              let previousRemainingPercent,
              let previousTime else {
            return nil
        }
        let elapsed = currentTime.timeIntervalSince(previousTime)
        guard elapsed >= 60 else { return nil }
        let previousRemaining = clampPercent(previousRemainingPercent)
        guard previousRemaining > currentRemainingPercent else { return nil }
        let percentBurned = Double(previousRemaining - currentRemainingPercent)
        let secondsUntilEmpty = Double(currentRemainingPercent) / (percentBurned / elapsed)
        let projectedRunoutAt = currentTime.addingTimeInterval(secondsUntilEmpty)
        guard secondsUntilEmpty > 0,
              projectedRunoutAt > now,
              projectedRunoutAt < resetDate else {
            return nil
        }
        return secondsUntilEmpty
    }

    private func fiveHourResetCompleteEvent(snapshot: UsageLimitSnapshot, now: Date) -> UsageLimitAlertEvent? {
        guard resetCompleteEnabled,
              snapshot.fiveHourFreshness.allowsImmediateAlerts,
              let previousSnapshot = previousSnapshots[snapshot.provider],
              previousSnapshot.fiveHourFreshness.allowsImmediateAlerts,
              previousSnapshot.hasFiveHourRateLimit,
              snapshot.hasFiveHourRateLimit,
              let previousReset = UsageResetText.resetDate(kind: "5h", source: snapshot.provider.resetSource, raw: previousSnapshot.fiveHourResetText, now: now),
              previousReset <= now else {
            return nil
        }
        let currentReset = UsageResetText.resetDate(kind: "5h", source: snapshot.provider.resetSource, raw: snapshot.fiveHourResetText, now: now)
        let resetMovedForward = currentReset.map { $0 > previousReset } ?? false
        let recoveredFromLow = previousSnapshot.fiveHourRemainingPercent <= thresholdPercent
            && snapshot.fiveHourRemainingPercent > previousSnapshot.fiveHourRemainingPercent
        guard resetMovedForward || recoveredFromLow else { return nil }

        let key = resetKey(raw: previousSnapshot.fiveHourResetText, date: previousReset)
        let dedupeKey = "\(snapshot.provider.rawValue)-limit-alert-fiveHour-resetComplete-\(key)"
        guard !defaults.bool(forKey: dedupeKey) else { return nil }
        defaults.set(true, forKey: dedupeKey)

        return UsageLimitAlertEvent(
            provider: snapshot.provider,
            kind: .resetComplete,
            window: .fiveHour,
            remainingPercent: snapshot.fiveHourRemainingPercent,
            resetDate: previousReset,
            identifier: dedupeKey
        )
    }

    private func resetKey(raw: String, date: Date?) -> String {
        if let date {
            return String(Int(date.timeIntervalSince1970))
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed.unicodeScalars.map { String(format: "%02X", $0.value) }.joined()
        }
        return "unknown"
    }

}

@MainActor
final class UsageLimitNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UsageLimitNotifier()

    private let evaluator: UsageLimitAlertEvaluator
    private let defaults: UserDefaults
    private let center: UNUserNotificationCenter
    private let diagnosticsStore: UsageLimitAlertDiagnosticsStore

    init(defaults: UserDefaults = .standard,
         center: UNUserNotificationCenter = .current()) {
        self.defaults = defaults
        self.center = center
        self.evaluator = UsageLimitAlertEvaluator(defaults: defaults)
        self.diagnosticsStore = UsageLimitAlertDiagnosticsStore(defaults: defaults)
        super.init()
        center.delegate = self
    }

    func handle(snapshot: UsageLimitSnapshot, now: Date = Date()) {
        guard !AppRuntime.isRunningTests else { return }
        diagnosticsStore.recordSnapshot(snapshot, now: now)
        let events = evaluator.evaluate(snapshot: snapshot, now: now)
        for event in events {
            if deliver(event) {
                diagnosticsStore.recordImmediateAlert(event, now: now)
            }
        }
        if let resetEvent = evaluator.scheduledFiveHourReset(snapshot: snapshot, now: now) {
            scheduleFiveHourReset(resetEvent)
        } else {
            cancelScheduledFiveHourReset(provider: snapshot.provider)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification,
                                             withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    private var visualAlertsEnabled: Bool {
        if let value = defaults.object(forKey: PreferencesKey.usageLimitNotificationVisualEnabled) as? Bool {
            return value
        }
        return defaults.object(forKey: PreferencesKey.codexLimitNotificationVisualEnabled) as? Bool ?? true
    }

    private var soundEnabled: Bool {
        if let value = defaults.object(forKey: PreferencesKey.usageLimitNotificationSoundEnabled) as? Bool {
            return value
        }
        return defaults.object(forKey: PreferencesKey.codexLimitNotificationSoundEnabled) as? Bool ?? true
    }

    private func deliver(_ event: UsageLimitAlertEvent) -> Bool {
        var attemptedDelivery = false
        if soundEnabled {
            NSSound(named: "Glass")?.play()
            attemptedDelivery = true
        }
        guard visualAlertsEnabled else {
            let summary = attemptedDelivery ? "Sound only; banners off" : "Delivery off"
            diagnosticsStore.recordDelivery(summary, provider: event.provider)
            return attemptedDelivery
        }

        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        if soundEnabled { content.sound = .default }
        let request = UNNotificationRequest(identifier: event.identifier, content: content, trigger: nil)
        enqueueNotificationRequest(
            request,
            provider: event.provider,
            soundAttempted: attemptedDelivery,
            queuedSummary: "Banner queued",
            failedPrefix: "Banner failed"
        )
        return true
    }

    private func scheduleFiveHourReset(_ event: UsageLimitAlertEvent) {
        guard visualAlertsEnabled, let resetDate = event.resetDate else {
            cancelScheduledFiveHourReset(provider: event.provider)
            return
        }

        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        if soundEnabled { content.sound = .default }
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: resetDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: event.identifier, content: content, trigger: trigger)
        enqueueNotificationRequest(
            request,
            provider: event.provider,
            soundAttempted: false,
            queuedSummary: "Reset reminder queued",
            failedPrefix: "Reset reminder failed",
            recordDeliveryStatus: false
        )
        removePendingFiveHourResetRequests(provider: event.provider, excluding: event.identifier)
        diagnosticsStore.recordScheduledReset(event)
    }

    func cancelScheduledFiveHourReset(provider: UsageLimitAlertProvider) {
        diagnosticsStore.clearScheduledReset(provider: provider)
        removePendingFiveHourResetRequests(provider: provider)
    }

    private func removePendingFiveHourResetRequests(provider: UsageLimitAlertProvider, excluding retainedIdentifier: String? = nil) {
        let prefix = Self.fiveHourResetIdentifierPrefix(provider: provider)
        let center = self.center
        center.getPendingNotificationRequests { requests in
            let identifiers = requests
                .map(\.identifier)
                .filter { $0.hasPrefix(prefix) && $0 != retainedIdentifier }
            guard !identifiers.isEmpty else { return }
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
        }
    }

    private static func fiveHourResetIdentifierPrefix(provider: UsageLimitAlertProvider) -> String {
        "\(provider.rawValue)-limit-reset-five-hour-"
    }

    private func enqueueNotificationRequest(_ request: UNNotificationRequest,
                                            provider: UsageLimitAlertProvider,
                                            soundAttempted: Bool,
                                            queuedSummary: String,
                                            failedPrefix: String,
                                            recordDeliveryStatus: Bool = true) {
        let center = self.center
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                center.add(request) { [weak self] error in
                    guard recordDeliveryStatus else { return }
                    let summary: String
                    if let error {
                        summary = "\(soundAttempted ? "Sound played; " : "")\(failedPrefix): \(error.localizedDescription)"
                    } else {
                        summary = soundAttempted ? "Sound + \(queuedSummary.lowercased())" : queuedSummary
                    }
                    Task { @MainActor in
                        self?.diagnosticsStore.recordDelivery(summary, provider: provider)
                    }
                }
            case .denied:
                guard recordDeliveryStatus else { return }
                let summary = soundAttempted ? "Sound played; banners denied" : "Banners denied"
                Task { @MainActor in
                    self.diagnosticsStore.recordDelivery(summary, provider: provider)
                }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                    if let error {
                        guard recordDeliveryStatus else { return }
                        let summary = "\(soundAttempted ? "Sound played; " : "")Authorization failed: \(error.localizedDescription)"
                        Task { @MainActor in
                            self?.diagnosticsStore.recordDelivery(summary, provider: provider)
                        }
                        return
                    }
                    guard granted else {
                        guard recordDeliveryStatus else { return }
                        let summary = soundAttempted ? "Sound played; banners denied" : "Banners denied"
                        Task { @MainActor in
                            self?.diagnosticsStore.recordDelivery(summary, provider: provider)
                        }
                        return
                    }
                    center.add(request) { [weak self] error in
                        guard recordDeliveryStatus else { return }
                        let summary: String
                        if let error {
                            summary = "\(soundAttempted ? "Sound played; " : "")\(failedPrefix): \(error.localizedDescription)"
                        } else {
                            summary = soundAttempted ? "Sound + \(queuedSummary.lowercased())" : queuedSummary
                        }
                        Task { @MainActor in
                            self?.diagnosticsStore.recordDelivery(summary, provider: provider)
                        }
                    }
                }
            @unknown default:
                guard recordDeliveryStatus else { return }
                let summary = soundAttempted ? "Sound played; banner status unknown" : "Banner status unknown"
                Task { @MainActor in
                    self.diagnosticsStore.recordDelivery(summary, provider: provider)
                }
            }
        }
    }
}

// MARK: - Rate-limit models (log probe)

struct RateLimitWindowInfo {
    var remainingPercent: Int?
    var resetAt: Date?
    var windowMinutes: Int?
}

struct RateLimitSummary {
    var fiveHour: RateLimitWindowInfo
    var weekly: RateLimitWindowInfo
    var eventTimestamp: Date?
    var stale: Bool
    var sourceFile: URL?
    var missingRateLimits: Bool = false
    /// Set when length-based routing saw uninterpretable window data (see
    /// `CodexRateLimitWindowClassifier.route`). Propagated to the snapshot's
    /// `usageFormatSuspect`.
    var suspect: Bool = false
}

// MARK: - Service

actor CodexStatusService {
    enum VisibilityMode: Sendable {
        case hidden
        case menuBackground
        case active
    }

    struct VisibilityContext: Sendable, Equatable {
        var menuVisible: Bool
        var stripVisible: Bool
        var appIsActive: Bool

        var effectiveVisible: Bool { menuVisible || (stripVisible && appIsActive) }
        var mode: VisibilityMode {
            if effectiveVisible {
                if appIsActive { return .active }
                if menuVisible { return .menuBackground }
            }
            return .hidden
        }
    }

    private enum State { case idle, starting, running, stopping }
    private static let probeSessionName = "status"
    private static let probeLabelPrefix = "as-cx-"
    private static let probeLabelLength = 12

    private static func makeRegex(
        pattern: String,
        options: NSRegularExpression.Options = [],
        label: String
    ) -> NSRegularExpression? {
        if let regex = try? NSRegularExpression(pattern: pattern, options: options) {
            return regex
        }
        #if DEBUG
        print("[CodexStatus] Regex compile failed for \(label); using never-match fallback.")
        #endif
        return try? NSRegularExpression(pattern: "(?!)", options: [])
    }

#if DEBUG
    nonisolated static func buildRegexForTesting(
        pattern: String,
        options: NSRegularExpression.Options = [],
        label: String = "test"
    ) -> NSRegularExpression? {
        makeRegex(pattern: pattern, options: options, label: label)
    }

    func parseTokenCountTailForTesting(url: URL) -> RateLimitSummary? {
        parseTokenCountTail(url: url)
    }

    func parseStatusJSONForTesting(_ json: String) -> CodexUsageSnapshot? {
        parseStatusJSON(json)
    }

    func setSnapshotForTesting(_ snapshot: CodexUsageSnapshot) {
        self.snapshot = snapshot
    }

    func refreshLiveLimitsForTesting(retry: Bool = false) async -> CodexUsageSnapshot {
        if retry { await resetForUserRetry() }
        _ = await refreshPreferredLiveLimits(visibleFastPath: true)
        return snapshot
    }

    func mergeRateLimitSnapshotForTesting(_ source: CodexUsageSnapshot, requirePositivePercent: Bool = false, replacesMissingWindows: Bool = false) -> CodexUsageSnapshot {
        var merged = snapshot
        mergeRateLimitSnapshot(source, into: &merged, requirePositivePercent: requirePositivePercent, replacesMissingWindows: replacesMissingWindows)
        return self.snapshot
    }

    func applyJSONLFallbackSummaryForTesting(_ summary: RateLimitSummary) -> CodexUsageSnapshot {
        var merged = snapshot
        applyJSONLFallbackSummary(summary, into: &merged)
        return self.snapshot
    }

    var lastFiveHourResetDateForTesting: Date? {
        lastFiveHourResetDate
    }

    var hasAuthoritativeLimitsSnapshotForTesting: Bool {
        hasAuthoritativeLimitsSnapshot
    }
#endif

    // Regex helpers
    private let percentRegex = CodexStatusService.makeRegex(
        pattern: "(\\d{1,3})\\s*%\\b",
        options: [.caseInsensitive],
        label: "percentRegex"
    )
    private let resetParenRegex = CodexStatusService.makeRegex(
        pattern: #"\((?:reset|resets)\s+([^)]+)\)"#,
        options: [.caseInsensitive],
        label: "resetParenRegex"
    )
    private let resetLineRegex = CodexStatusService.makeRegex(
        pattern: #"(?:reset|resets)\s*:?\s*(?:at:?\s*)?(.+)$"#,
        options: [.caseInsensitive],
        label: "resetLineRegex"
    )
    private let missingRateLimitsUsageLine = "Recent Codex logs omitted rate limits"

    private nonisolated let updateHandler: @Sendable (CodexUsageSnapshot) -> Void
    private nonisolated let availabilityHandler: @Sendable (Bool) -> Void
    /// Fired exactly once per poll with that poll's OAuth fetch result so the
    /// auth classifier (owned by `CodexUsageModel`) can compute a verdict. Defaults
    /// to a no-op for the short-lived/fallback services that don't drive UI state.
    private nonisolated let authFetchResultHandler: @Sendable (CodexUsageFetchResult) -> Void

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var state: State = .idle
    private var tmuxProbeInFlight: Bool = false
    private var activeProbeLabel: String? = nil
    private var bufferOut = Data()
    private var bufferErr = Data()
    private var snapshot = CodexUsageSnapshot()
    private var lastFiveHourResetDate: Date?
    private var shouldRun: Bool = true
    private var visible: Bool = false
    private var visibilityContext = VisibilityContext(menuVisible: false, stripVisible: false, appIsActive: false)
    private var visibilityMode: VisibilityMode { visibilityContext.mode }
    private var backoffSeconds: UInt64 = 1
    private var refresherTask: Task<Void, Never>?
    private var deferredTmuxCleanupTask: Task<Void, Never>?
    private let codexOAuthFetcher: CodexOAuthUsageFetcher
    private let codexRPCProbe: CodexCLIRPCProbe
    private var preferredFetchGeneration: UInt64 = 0
    private var preferredFetchInFlight = false
    private var authRecheckInFlight = false
    private var lastStatusProbe: Date? = nil

    /// Current Codex auth verdict (fed by Task 9). Gates the /status tmux probe
    /// so a signed-out account never spawns the hanging login-screen probe.
    /// This value is fed back fire-and-forget and can be ≥1 poll STALE, so the
    /// probe methods additionally consult the authoritative throttled probe
    /// below before spawning (I1).
    private var currentAuthState: UsageAuthState = .unknown
    /// Highest verdict generation applied to `currentAuthState` (I2). Drops a
    /// stale write when polls resolve out of order.
    private var currentAuthStateGeneration: UInt64 = 0

    /// Throttle cache for the authoritative `codex login status` probe used to
    /// gate the /status tmux probe (I1). Mirrors the success-path throttle on
    /// `CodexUsageModel` but lives on the actor so the probe methods can consult
    /// it without hopping to the main actor. `.unknown` until the first probe;
    /// re-probed at most once per `cliLoginStatusReprobeInterval`.
    private var cliLoginStatusCache: (status: CLIAuthStatus, at: Date)?
    private static let cliLoginStatusReprobeInterval: TimeInterval = 120

    /// The `codex /status` tmux probe hangs on a login screen when signed out,
    /// the session is expired, or the CLI is absent, so it must never run in
    /// those states. I3 adds `.expired`: an expired-token re-auth prompt hangs
    /// the probe exactly like a signed-out login screen.
    static func shouldSuppressStatusProbe(_ state: UsageAuthState) -> Bool {
        state == .signedOut || state == .expired || state == .cliNotInstalled
    }

    /// Authoritative-probe suppression (I1). The `codex login status` probe
    /// never reports a false `.signedOut` (see `CLIAuthStatusProbe`), so a
    /// definitive signed-out or missing-binary answer is safe for IMMEDIATE
    /// suppression — no debounce, regardless of a possibly-stale
    /// `currentAuthState`. (Expired tokens aren't visible to `login status`;
    /// those are caught by the `UsageAuthState`-based guard above.)
    static func shouldSuppressStatusProbe(cliStatus: CLIAuthStatus) -> Bool {
        cliStatus == .signedOut || cliStatus == .cliMissing
    }

    /// Throttled authoritative `codex login status` probe (I1). Re-probes at
    /// most once per `cliLoginStatusReprobeInterval`; between probes returns the
    /// cached value. An empty cache (first call, e.g. cold start) forces a real
    /// probe, so the very first probe attempt is gated on an authoritative
    /// verdict rather than a stale `currentAuthState`. The subprocess is bounded
    /// (5s) and runs off-main via the `nonisolated` static probe.
    private func throttledCodexLoginStatus() async -> CLIAuthStatus {
        let now = Date()
        if CodexUsageModel.shouldReprobe(lastAt: cliLoginStatusCache?.at, now: now, interval: Self.cliLoginStatusReprobeInterval) {
            let status = await CLIAuthStatusProbe.probeCodexLoginStatus()
            cliLoginStatusCache = (status, now)
            return status
        }
        return cliLoginStatusCache?.status ?? .unknown
    }

    private var lastAppliedSourceFilePath: String? = nil
    private var lastAppliedSourceFileMTime: Date? = nil
    private var lastAppliedEventTimestamp: Date? = nil
    private var lastParseWasStaleOrFailed: Bool = false
    private let unchangedParseSkipFreshnessSeconds: TimeInterval = 12 * 60
    private let automaticProbeCooldownSeconds: TimeInterval = 4 * 60 * 60
    private let preferredLogProbeCandidateLimit: Int = 8
    private let fallbackLogProbeCandidateLimit: Int = 32
    private let logTailReadMaxBytes: Int = 192 * 1024
    private var hasResolvedTerminalPATH: Bool = false
    private var cachedTerminalPATH: String? = nil
    private var hasResolvedTmuxPath: Bool = false
    private var cachedTmuxPath: String? = nil
    private var lastOrphanCleanupAt: Date? = nil
    private let orphanCleanupMinInterval: TimeInterval = 3600 // 1 hour
    private var didRunMenuBarOrphanCleanup: Bool = false

    init(updateHandler: @escaping @Sendable (CodexUsageSnapshot) -> Void,
         availabilityHandler: @escaping @Sendable (Bool) -> Void,
         authFetchResultHandler: @escaping @Sendable (CodexUsageFetchResult) -> Void = { _ in },
         oauthFetcher: CodexOAuthUsageFetcher = CodexOAuthUsageFetcher(credentials: CodexOAuthCredentials()),
         rpcProbe: CodexCLIRPCProbe = CodexCLIRPCProbe()) {
        self.updateHandler = updateHandler
        self.availabilityHandler = availabilityHandler
        self.authFetchResultHandler = authFetchResultHandler
        self.codexOAuthFetcher = oauthFetcher
        self.codexRPCProbe = rpcProbe
    }

    static func cleanupOrphansOnLaunch() async {
        let service = CodexStatusService(updateHandler: { _ in }, availabilityHandler: { _ in })
        await service.cleanupOrphanedProbeProcesses()
    }

    func start() async {
        shouldRun = true
        // Clear persisted auto-probe cooldown from a prior app session. The UI
        // freshness TTL is separate and should survive hard probes, but a stale
        // launch-time cooldown can incorrectly block the first eligible auto-probe.
        if let cooldown = codexAutoProbeCooldownUntil(), cooldown > Date() {
            setCodexAutoProbeCooldown(until: Date())
        }
        // Orphan cleanup is deferred until a usage surface becomes visible
        // to avoid heavy background work when the app is inactive/hidden.
        restartRefresherLoop()
    }

    private func restartRefresherLoop() {
        refresherTask?.cancel()
        refresherTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                if !(await self.shouldRun) { break }
                await self.refreshTick()
                if Task.isCancelled { break }
                let interval = await self.nextInterval()
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    break
                }
            }
        }
    }

    func stop() async {
        shouldRun = false
        refresherTask?.cancel()
        refresherTask = nil
        if let label = activeProbeLabel {
            await cleanupTmuxProbe(label: label, session: Self.probeSessionName)
            activeProbeLabel = nil
        }
        tmuxProbeInFlight = false
    }

    func setVisible(_ isVisible: Bool) {
        // Back-compat shim: treat this as in-app visibility while active.
        setVisibility(menuVisible: false, stripVisible: isVisible, appIsActive: true)
    }

    func setVisibility(menuVisible: Bool, stripVisible: Bool, appIsActive: Bool) {
        let previousMode = visibilityMode
        visibilityContext = VisibilityContext(menuVisible: menuVisible, stripVisible: stripVisible, appIsActive: appIsActive)

        let wasVisible = visible
        visible = visibilityContext.effectiveVisible
        let mode = visibilityMode
        let becameActive = (previousMode != .active && mode == .active)
        let becameMenuBackground = (previousMode == .hidden && mode == .menuBackground)
        let visibilityModeChanged = previousMode != mode

        // If transitioning from hidden → visible, immediately refresh to show current data.
        // Menu-background visibility uses a cheap refresh path (no directory scans).
        if previousMode == .hidden, mode != .hidden, !wasVisible, visible {
            Task { [weak self] in
                guard let self else { return }
                if becameActive {
                    await self.ensureOrphanCleanupIfNeeded()
                } else if becameMenuBackground {
                    await self.ensureMenuBarOrphanCleanupIfNeeded()
                }
                await self.refreshTick()
            }
        } else if becameActive {
            // When transitioning from menu-background → active, clean up orphans once per launch.
            Task { [weak self] in
                guard let self else { return }
                await self.ensureOrphanCleanupIfNeeded()
            }
        } else if becameMenuBackground {
            // If the user only uses the menu bar while the app stays inactive, we still want
            // to clean up any orphaned tmux probes from prior crashes.
            Task { [weak self] in
                guard let self else { return }
                await self.ensureMenuBarOrphanCleanupIfNeeded()
            }
        }

        // Wake the refresher loop when visibility changes so we don't stay asleep
        // on a long hidden interval after becoming visible.
        if visibilityModeChanged, refresherTask != nil, shouldRun {
            restartRefresherLoop()
        }
    }

    func refreshNow() async {
        await resetForUserRetry()
        await ensureOrphanCleanupIfNeeded()
        await refreshTick(userInitiated: true)
    }

    private func resetForUserRetry() async {
        await codexOAuthFetcher.resetForUserRetry()
        await codexRPCProbe.resetForUserRetry()
    }

    /// Rechecks Codex after clearing the same process-local OAuth retry state
    /// that an app relaunch discards. This is reserved for the explicit Fix flow;
    /// normal refreshes continue to respect endpoint cooldowns.
    func recheckAuthNow() async -> CodexUsageFetchResult {
        guard !authRecheckInFlight else { return .skippedCooldown }
        authRecheckInFlight = true
        defer { authRecheckInFlight = false }
        preferredFetchGeneration &+= 1
        let generation = preferredFetchGeneration
        cliLoginStatusCache = nil
        await codexOAuthFetcher.resetForUserRecheck()
        await codexRPCProbe.resetForUserRetry()
        availabilityHandler(false)

        let result = await codexOAuthFetcher.fetchUsageResult()
        guard generation == preferredFetchGeneration else { return .skippedCooldown }
        let issue = await codexOAuthFetcher.lastFailure
        if case .ok(let preferredSnap) = result {
            guard CodexUsageModel.oauthSnapshotMatchesCurrentAccount(
                preferredSnap,
                currentAccountID: CodexCalibrationAccountScope.accountId(now: Date())
            ) else { return .transient }
            var merged = snapshot
            mergeRateLimitSnapshot(preferredSnap, into: &merged, replacesMissingWindows: true)
            return result
        } else if issue != .rateLimited,
                  let rpcSnap = await codexRPCProbe.fetchRateLimits(cooldownSuccess: 0) {
            guard generation == preferredFetchGeneration else { return .skippedCooldown }
            var merged = snapshot
            mergeRateLimitSnapshot(rpcSnap, into: &merged, replacesMissingWindows: true)
            return .ok(rpcSnap)
        }
        guard generation == preferredFetchGeneration else { return .skippedCooldown }
        snapshot.quotaFetchIssue = issue ?? .network
        updateHandler(snapshot)
        return result
    }

    private func beginTmuxProbe() -> Bool {
        if tmuxProbeInFlight { return false }
        tmuxProbeInFlight = true
        return true
    }

    private func endTmuxProbe() {
        tmuxProbeInFlight = false
    }

    // MARK: - Core

    private func ensureProcessPrimed() async {
        if process?.isRunning == true { return }
        await launchREPL()
        if process?.isRunning == true {
            backoffSeconds = 1
            availabilityHandler(false)
            await send("ping\n/status\n")
        } else {
            availabilityHandler(true)
        }
    }

    private func launchREPL() async {
        if state == .starting || state == .running { return }
        state = .starting

        // Build a bash -lc command to use user's login shell PATH
        let command = "codex"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["bash", "-lc", command]

        var env = ProcessInfo.processInfo.environment
        if let terminalPATH = terminalPATHCached() { env["PATH"] = terminalPATH }
        proc.environment = env

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if !data.isEmpty {
                Task { await self?.consume(data: data, isError: false) }
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if !data.isEmpty {
                Task { await self?.consume(data: data, isError: true) }
            }
        }
        proc.terminationHandler = { [weak self] _ in
            Task { await self?.handleTermination() }
        }

        do {
            try proc.run()
            process = proc
            stdinPipe = stdin
            stdoutPipe = stdout
            stderrPipe = stderr
            state = .running
        } catch {
            state = .idle
        }
    }

    private func handleTermination() async {
        state = .idle
        stdinPipe = nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        stderrPipe = nil
        process = nil
        availabilityHandler(true)
        guard shouldRun else { return }
        // Exponential backoff restart
        let delay = min(backoffSeconds, 60)
        try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
        backoffSeconds = min(delay * 2, 60)
        await ensureProcessPrimed()
    }

    private func terminateProcess() async {
        guard let p = process else { return }
        p.interrupt()
        // Give it a moment, then SIGTERM if needed
        try? await Task.sleep(nanoseconds: 500_000_000)
        if p.isRunning { p.terminate() }
        try? await Task.sleep(nanoseconds: 500_000_000)
        // Avoid using non-existent kill() API on Process; rely on terminate.
        if p.isRunning { p.terminate() }
        process = nil
        state = .idle
    }

    private func send(_ text: String) async {
        guard state == .running, let fh = stdinPipe?.fileHandleForWriting else { return }
        if let data = text.data(using: .utf8) {
            // FileHandle.write(_:) is available and sufficient here.
            fh.write(data)
        }
    }

    private func consume(data: Data, isError: Bool) async {
        if isError { bufferErr.append(data) } else { bufferOut.append(data) }
        // Drain complete lines without holding an inout across await
        let lines = drainLines(fromError: isError)
        for line in lines {
            await handleLine(line)
        }
    }

    private func drainLines(fromError: Bool) -> [String] {
        var produced: [String] = []
        var buffer = fromError ? bufferErr : bufferOut
        while true {
            if let idx = buffer.firstIndex(of: 0x0a) { // newline byte
                let lineData = buffer.subdata(in: 0..<idx)
                buffer.removeSubrange(0...idx)
                if let line = String(data: lineData, encoding: .utf8) {
                    produced.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } else {
                break
            }
        }
        // Write back the remaining buffer
        if fromError {
            bufferErr = buffer
        } else {
            bufferOut = buffer
        }
        return produced
    }

    private func handleLine(_ line: String) async {
        if line.isEmpty { return }
        let clean = stripANSI(line)
        let lower = clean.lowercased()
        let isFiveHour = (lower.contains("5h") || lower.contains("5 h") || lower.contains("5-hour") || lower.contains("5 hour")) && lower.contains("limit")
        if isFiveHour {
            var s = snapshot
            s.fiveHourRemainingPercent = extractPercent(from: clean) ?? s.fiveHourRemainingPercent
            s.fiveHourResetText = extractResetText(from: clean) ?? s.fiveHourResetText
            s.hasFiveHourRateLimit = true
            snapshot = s
            updateHandler(snapshot)
            return
        }
        let isWeekly = (lower.contains("weekly") && lower.contains("limit")) || lower.contains("week limit")
        if isWeekly {
            var s = snapshot
            s.weekRemainingPercent = extractPercent(from: clean) ?? s.weekRemainingPercent
            s.weekResetText = extractResetText(from: clean) ?? s.weekResetText
            s.hasWeekRateLimit = true
            snapshot = s
            updateHandler(snapshot)
            return
        }
        if lower.hasPrefix("account:") { var s = snapshot; s.accountLine = clean; snapshot = s; updateHandler(snapshot); return }
        if lower.hasPrefix("model:") { var s = snapshot; s.modelLine = clean; snapshot = s; updateHandler(snapshot); return }
        if lower.hasPrefix("token usage:") { var s = snapshot; s.usageLine = clean; snapshot = s; updateHandler(snapshot); return }
    }

    private func extractPercent(from line: String) -> Int? {
        let range = NSRange(location: 0, length: (line as NSString).length)
        if let m = percentRegex?.firstMatch(in: line, options: [], range: range), m.numberOfRanges >= 2 {
            let str = (line as NSString).substring(with: m.range(at: 1))
            return Int(str)
        }
        return nil
    }

    private func extractResetText(from line: String) -> String? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = resetParenRegex?.firstMatch(in: line, options: [], range: range), m.numberOfRanges >= 2 {
            return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
        if let m = resetLineRegex?.firstMatch(in: line, options: [], range: range), m.numberOfRanges >= 2 {
            return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func refreshTick(userInitiated: Bool = false) async {
        let mode = visibilityMode
        if mode == .hidden && !userInitiated { return }
        let roots = sessionsRoots()
        availabilityHandler(false)

        if mode == .menuBackground && !userInitiated {
            await refreshTickMenuBackground(roots: roots, now: Date())
            return
        }

        let now = Date()
        if !roots.isEmpty {
            let candidateDaysBack = lastParseWasStaleOrFailed ? 10 : 2
            var latestCandidate = newestCandidateFile(roots: roots, daysBack: candidateDaysBack, limit: 10)
            if latestCandidate == nil, candidateDaysBack < 10 {
                latestCandidate = newestCandidateFile(roots: roots, daysBack: 10, limit: 10)
            }

            let shouldSkipParse = shouldSkipLogParse(latestCandidate: latestCandidate, now: now)
            if !shouldSkipParse, let summary = probeLatestRateLimits(roots: roots, expandSearch: lastParseWasStaleOrFailed) {
                var s = snapshot
                if !summary.missingRateLimits {
                    applyJSONLFallbackSummary(summary, into: &s)
                } else if !hasAuthoritativeLimitsSnapshot {
                    markRateLimitsUnavailable(into: &s)
                    snapshot = s
                    updateHandler(snapshot)
                }

                if let sourceFile = summary.sourceFile {
                    lastAppliedSourceFilePath = sourceFile.path
                    lastAppliedSourceFileMTime = fileModificationDate(sourceFile)
                }
                lastAppliedEventTimestamp = summary.eventTimestamp
                lastParseWasStaleOrFailed = summary.stale
            } else if !shouldSkipParse {
                lastParseWasStaleOrFailed = true
            }
        }

        if mode == .active || mode == .menuBackground || userInitiated {
            _ = await refreshPreferredLiveLimits(visibleFastPath: mode == .active || userInitiated)
        }

        // Optional: run a one-shot tmux /status probe only when stale (manual or auto)
        if !FeatureFlags.disableCodexProbes, (mode == .active || userInitiated) {
            await maybeProbeStatusViaTMUX(userInitiated: userInitiated)
        }
    }

    private func refreshTickMenuBackground(roots: [URL], now: Date) async {
        // Menu bar should remain functional while the app is inactive, but background ticks
        // must stay extremely cheap to avoid energy warnings. Avoid directory scans.

        if let eventTime = snapshot.eventTimestamp {
            let stale = now.timeIntervalSince(eventTime) > 3 * 60
            if snapshot.usageLine != (stale ? "Usage is stale (>3m)" : nil) {
                var s = snapshot
                s.usageLine = stale ? "Usage is stale (>3m)" : nil
                snapshot = s
                updateHandler(snapshot)
            }
        }

        // Resolve the current source file and allow lightweight reseeding when activity
        // shifts to a different JSONL file while the app window is inactive.
        var sourceFile: URL? = nil
        if let path = lastAppliedSourceFilePath {
            let candidate = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: candidate.path) {
                sourceFile = candidate
            } else {
                // The previously seeded file was rotated/removed. Clear and re-seed.
                lastAppliedSourceFilePath = nil
                lastAppliedSourceFileMTime = nil
            }
        }
        if let newest = newestCandidateFile(roots: roots, daysBack: 1, limit: 3) {
            if let current = sourceFile {
                let currentMTime = fileModificationDate(current) ?? .distantPast
                let newestMTime = fileModificationDate(newest) ?? .distantPast
                if newest.path != current.path, newestMTime >= currentMTime {
                    sourceFile = newest
                    lastAppliedSourceFilePath = newest.path
                    // Force one parse when switching files.
                    lastAppliedSourceFileMTime = nil
                }
            } else {
                lastAppliedSourceFilePath = newest.path
                sourceFile = newest
                // Do not seed mtime; we still need the first parse.
                lastAppliedSourceFileMTime = nil
            }
        }
        // Fetch BEFORE the source-file guard. This is the authoritative live limits
        // call, and it must not depend on a local log file existing — that is the
        // whole point of it being authoritative.
        //
        // It previously sat below `guard let sourceFile else { return }`. Because
        // `newestCandidateFile` searches by date-path with `daysBack: 1`, it only
        // looks in today's and yesterday's session directories; with no Codex CLI run
        // in that window `sourceFile` is nil, the tick returned here, and the fetch
        // never happened. In `.menuBackground` mode — a pinned HUD with the app not
        // frontmost, i.e. the normal state — that meant the Codex meter read
        // "reconnecting…" forever while the endpoint was answering 200 the whole time.
        //
        // Cost is bounded by the fetcher's own cooldowns (60s after success, 30min
        // after failure), so this adds one HTTPS GET per tick only when no rollout
        // exists — exactly what `.active` mode already pays.
        _ = await refreshPreferredLiveLimits(visibleFastPath: false)

        guard let sourceFile else { return }

        // Only parse when the file changes; otherwise rely on the cached snapshot.
        guard let mtime = fileModificationDate(sourceFile) else { return }
        if let lastAppliedSourceFileMTime,
           sourceFile.path == lastAppliedSourceFilePath,
           mtime == lastAppliedSourceFileMTime,
           lastAppliedEventTimestamp != nil {
            return
        }

        if let summary = parseTokenCountTail(url: sourceFile) {
            var s = snapshot
            if !summary.missingRateLimits {
                applyJSONLFallbackSummary(summary, into: &s)
            } else if !hasAuthoritativeLimitsSnapshot {
                markRateLimitsUnavailable(into: &s)
                snapshot = s
                updateHandler(snapshot)
            }
            lastAppliedSourceFilePath = sourceFile.path
            lastAppliedSourceFileMTime = mtime
            lastAppliedEventTimestamp = summary.eventTimestamp
            lastParseWasStaleOrFailed = summary.stale
        } else {
            lastParseWasStaleOrFailed = true
        }

        // Run probe in menu-background mode too (e.g. cockpit pinned, app inactive).
        if !FeatureFlags.disableCodexProbes {
            await maybeProbeStatusViaTMUX(userInitiated: false)
        }
    }

    // MARK: - Alternate rate-limit sources (OAuth API → CLI RPC)

    private var hasAuthoritativeLimitsSnapshot: Bool {
        isAuthoritativeLimitsSource(snapshot.fiveHourLimitsSource) &&
        isAuthoritativeLimitsSource(snapshot.weekLimitsSource)
    }

    /// Primary chain for authoritative limits. JSONL is deliberately excluded here and
    /// remains a fallback-only source handled by the log parsing path.
    private func fetchPreferredRateLimits(oauthSuccessCooldown: TimeInterval) async -> CodexUsageSnapshot? {
        // Visibility changes and Retry can arrive while a poll is awaiting IO.
        // Keep the first request alive instead of treating its in-flight cooldown
        // as a newer completed poll and discarding the eventual successful read.
        guard !preferredFetchInFlight, !authRecheckInFlight else { return nil }
        preferredFetchInFlight = true
        defer { preferredFetchInFlight = false }
        preferredFetchGeneration &+= 1
        let generation = preferredFetchGeneration
        // Exactly ONE OAuth fetch per poll. `fetchUsageResult` shares cooldown
        // state with the old `fetchUsage`, so this is the single call: the
        // classifier gets the typed result, and non-`.ok` cases fall through to
        // the CLI-RPC probe exactly like the old `nil` return did.
        let fetchResult = await codexOAuthFetcher.fetchUsageResult(cooldownSuccess: oauthSuccessCooldown)
        guard generation == preferredFetchGeneration else { return nil }
        authFetchResultHandler(fetchResult)
        if case .ok(let snap) = fetchResult {
            return snap
        }
        // A successful OAuth poll's cooldown is not a failure. Do not spawn an
        // RPC fallback (and change calibration provenance) just to fill this gap.
        let issue = await codexOAuthFetcher.lastFailure
        if case .skippedCooldown = fetchResult, issue == nil { return nil }
        if issue != .rateLimited,
           let snap = await codexRPCProbe.fetchRateLimits(cooldownSuccess: oauthSuccessCooldown) {
            guard generation == preferredFetchGeneration else { return nil }
            return snap
        }
        guard generation == preferredFetchGeneration else { return nil }
        if issue != .rateLimited, snapshot.limitsSource == .cliRPC,
           snapshot.quotaFetchIssue == nil,
           await codexRPCProbe.hasRecentSuccessfulRead(cooldown: oauthSuccessCooldown) {
            return nil
        }
        // One failed poll does not make a reading from a few minutes ago wrong.
        // Keep showing it until it is older than the grace window, so a flaky
        // network does not flip the meter between a value and a warning.
        if Self.liveReadingIsWithinFailureGrace(snapshot, now: Date()) {
            return nil
        }
        snapshot.quotaFetchIssue = issue ?? .network
        // Publish failure without manufacturing a new quota observation time.
        updateHandler(snapshot)
        return nil
    }

    @discardableResult
    private func refreshPreferredLiveLimits(visibleFastPath _: Bool) async -> CodexUsageSnapshot? {
        let successCooldown: TimeInterval = 60
        guard let preferredSnap = await fetchPreferredRateLimits(oauthSuccessCooldown: successCooldown) else {
            return nil
        }
        if preferredSnap.limitsSource == .oauth {
            guard CodexUsageModel.oauthSnapshotMatchesCurrentAccount(
                preferredSnap,
                currentAccountID: CodexCalibrationAccountScope.accountId(now: Date())
            ) else { return nil }
        }
        var merged = snapshot
        // OAuth/CLI-RPC return the provider's complete current windows, so a window
        // absent here means the provider dropped it — replace (clear), don't merge.
        mergeRateLimitSnapshot(preferredSnap, into: &merged, replacesMissingWindows: true)
        return preferredSnap
    }

    /// Merges rate-limit fields from `source` into `dest`, commits to `snapshot`,
    /// and notifies the UI. 0% remains valid for exhausted buckets when the probe
    /// actually returned a percentage, but reset-only probe fragments are ignored.
    private func mergeRateLimitSnapshot(_ source: CodexUsageSnapshot, into dest: inout CodexUsageSnapshot, requirePositivePercent: Bool = false, replacesMissingWindows: Bool = false) {
        // A probe launched during an outage may finish after live recovery.
        if source.limitsSource == .statusProbe, dest.quotaFetchIssue == nil,
           dest.limitsSource == .oauth || dest.limitsSource == .cliRPC {
            return
        }
        if source.limitsSource == .oauth || source.limitsSource == .cliRPC {
            dest.quotaFetchIssue = nil
        }
        let mergedAt = source.eventTimestamp ?? Date()
        let shouldMergeFiveHour = source.hasFiveHourRateLimit && (!requirePositivePercent || source.fiveHourRemainingPercent >= 0)
        if shouldMergeFiveHour {
            dest.fiveHourRemainingPercent = clampPercent(source.fiveHourRemainingPercent)
            dest.hasFiveHourRateLimit = true
            if !source.fiveHourResetText.isEmpty { dest.fiveHourResetText = source.fiveHourResetText }
            dest.fiveHourLimitsSource = source.fiveHourLimitsSource ?? source.limitsSource
            dest.fiveHourEventTimestamp = source.fiveHourEventTimestamp ?? mergedAt
        } else if replacesMissingWindows && !source.hasFiveHourRateLimit {
            // A complete authoritative fetch that no longer reports this window
            // (e.g. OpenAI dropped the 5h limit) must clear the stale value, or the
            // UI freezes a ghost "5h X%" instead of showing "no limit". Fragment
            // sources (tmux /status) never pass this flag, so they stay additive.
            dest.fiveHourRemainingPercent = 0
            dest.hasFiveHourRateLimit = false
            dest.fiveHourResetText = ""
            dest.fiveHourLimitsSource = nil
            dest.fiveHourEventTimestamp = nil
        }
        let shouldMergeWeek = source.hasWeekRateLimit && (!requirePositivePercent || source.weekRemainingPercent >= 0)
        if shouldMergeWeek {
            dest.weekRemainingPercent = clampPercent(source.weekRemainingPercent)
            dest.hasWeekRateLimit = true
            if !source.weekResetText.isEmpty { dest.weekResetText = source.weekResetText }
            dest.weekLimitsSource = source.weekLimitsSource ?? source.limitsSource
            dest.weekEventTimestamp = source.weekEventTimestamp ?? mergedAt
        } else if replacesMissingWindows && !source.hasWeekRateLimit {
            dest.weekRemainingPercent = 0
            dest.hasWeekRateLimit = false
            dest.weekResetText = ""
            dest.weekLimitsSource = nil
            dest.weekEventTimestamp = nil
        }
        // Only a complete authoritative fetch (OAuth/CLI-RPC, which pass
        // `replacesMissingWindows`) evaluates the format verdict. Fragment probes
        // (tmux /status via parseStatusJSON) never compute `usageFormatSuspect`,
        // so they must not clobber a real "can't verify" back to false.
        if replacesMissingWindows {
            dest.usageFormatSuspect = source.usageFormatSuspect
            dest.limitsAccountHash = source.limitsSource == .oauth
                ? source.limitsAccountHash
                : nil
        }
        dest.limitsSource = aggregateLimitsSource(for: dest)
        dest.usageLine = nil  // Fresh data from probe/API; clear any stale marker
        dest.eventTimestamp = mergedAt
        snapshot = dest
        updateHandler(snapshot)
    }

    private func applyJSONLFallbackSummary(_ summary: RateLimitSummary, into s: inout CodexUsageSnapshot) {
        let canApplyFiveHourFallback = !isAuthoritativeLimitsSource(s.fiveHourLimitsSource)
        if canApplyFiveHourFallback, let p = summary.fiveHour.remainingPercent {
            s.fiveHourRemainingPercent = clampPercent(p)
            s.hasFiveHourRateLimit = true
            s.fiveHourLimitsSource = .jsonlFallback
        }
        if canApplyFiveHourFallback, let resetAt = summary.fiveHour.resetAt {
            s.fiveHourResetText = formatResetISO8601(resetAt)
            s.hasFiveHourRateLimit = true
            s.fiveHourLimitsSource = .jsonlFallback
        }
        if canApplyFiveHourFallback,
           summary.fiveHour.remainingPercent == nil,
           summary.fiveHour.resetAt == nil {
            // The latest rate_limits no longer carries a 5h window (OpenAI dropped
            // it) — clear any value JSONL previously owned so the UI shows "no
            // limit" rather than a frozen ghost. No-op when nothing was set.
            s.fiveHourRemainingPercent = 0
            s.hasFiveHourRateLimit = false
            s.fiveHourResetText = ""
            s.fiveHourLimitsSource = nil
        }
        if canApplyFiveHourFallback {
            s.fiveHourEventTimestamp = s.hasFiveHourRateLimit ? summary.eventTimestamp : nil
        }
        let canApplyWeekFallback = !isAuthoritativeLimitsSource(s.weekLimitsSource)
        if canApplyWeekFallback, let p = summary.weekly.remainingPercent {
            s.weekRemainingPercent = clampPercent(p)
            s.hasWeekRateLimit = true
            s.weekLimitsSource = .jsonlFallback
        }
        if canApplyWeekFallback, let resetAt = summary.weekly.resetAt {
            s.weekResetText = formatResetISO8601(resetAt)
            s.hasWeekRateLimit = true
            s.weekLimitsSource = .jsonlFallback
        }
        if canApplyWeekFallback,
           summary.weekly.remainingPercent == nil,
           summary.weekly.resetAt == nil {
            s.weekRemainingPercent = 0
            s.hasWeekRateLimit = false
            s.weekResetText = ""
            s.weekLimitsSource = nil
        }
        if canApplyWeekFallback {
            s.weekEventTimestamp = s.hasWeekRateLimit ? summary.eventTimestamp : nil
        }
        // Only let the JSONL verdict drive the suspect flag when JSONL actually
        // contributed a window; an authoritative live source that owns both
        // windows keeps its own (already-merged) verdict.
        if canApplyFiveHourFallback || canApplyWeekFallback {
            s.usageFormatSuspect = summary.suspect
        }
        s.usageLine = summary.stale ? "Usage is stale (>3m)" : nil
        s.eventTimestamp = summary.eventTimestamp
        lastFiveHourResetDate = summary.fiveHour.resetAt
        s.limitsSource = aggregateLimitsSource(for: s)
        snapshot = s
        updateHandler(snapshot)
    }

    private func markRateLimitsUnavailable(into s: inout CodexUsageSnapshot) {
        if !isAuthoritativeLimitsSource(s.fiveHourLimitsSource) {
            s.fiveHourResetText = UsageStaleThresholds.unavailableCopy
            s.fiveHourLimitsSource = nil
        }
        if !isAuthoritativeLimitsSource(s.weekLimitsSource) {
            s.weekResetText = UsageStaleThresholds.unavailableCopy
            s.weekLimitsSource = nil
        }
        s.limitsSource = aggregateLimitsSource(for: s)
        s.usageLine = missingRateLimitsUsageLine
    }

    // MARK: - Optional tmux /status probe
    private func maybeProbeStatusViaTMUX(userInitiated: Bool) async {
        // A provider intentionally omitting 5h is not a missing quota reading.
        // Never overwrite a healthy live weekly reading with a /status probe.
        if snapshot.quotaFetchIssue == nil,
           snapshot.limitsSource == .oauth || snapshot.limitsSource == .cliRPC {
            return
        }
        if Self.shouldSuppressStatusProbe(currentAuthState) {
            os_log("Codex: suppressing /status tmux probe (auth state %{public}@)",
                   log: log, type: .info, String(describing: currentAuthState))
            return
        }

        // Probes are strictly secondary: only run when we have NO recent local sessions.
        // With fresh server data (post Nov 24, 2025), "stale" just means "data is old",
        // not "data is inaccurate". We probe to get current usage when user hasn't used Codex recently.
        let now = Date()

        // Check if we have NO recent JSONL events (no local sessions in last 6 hours)
        var noRecentSessions = false
        if let eventTime = snapshot.eventTimestamp {
            if now.timeIntervalSince(eventTime) > UsageStaleThresholds.codexSeverelyStale { noRecentSessions = true }
        } else {
            noRecentSessions = true  // No events at all
        }

        // Also check staleness for backward compat (data age display)
        let stale5h = isResetInfoStale(kind: "5h", source: .codex, lastUpdate: nil, eventTimestamp: snapshot.eventTimestamp, now: now)
        let staleWeek = isResetInfoStale(kind: "week", source: .codex, lastUpdate: nil, eventTimestamp: snapshot.eventTimestamp, now: now)
        let missingRateLimits = isResetInfoUnavailable(raw: snapshot.fiveHourResetText) || isResetInfoUnavailable(raw: snapshot.weekResetText)

        // Auto probes run whenever data is stale, even during active sessions.
        // The 4-hour cooldown + user opt-in gate keep token cost negligible (≤1-2 msgs/4h).
        let shouldProbe = userInitiated
            ? (noRecentSessions || stale5h || staleWeek || missingRateLimits)
            : (stale5h || staleWeek || missingRateLimits)
        guard shouldProbe else { return }

        // Additional gates for automatic/background path only
        if !userInitiated {
            // When rate limits are completely missing (no JSONL data AND OAuth/RPC
            // both failed), bypass cooldowns and visibility gates — the user has NO
            // usable data and the probe is the last resort.
            let needsProbeOverride = missingRateLimits || (stale5h && staleWeek)

            if !needsProbeOverride {
                // Normal path: respect all gates
                if let cooldown = codexAutoProbeCooldownUntil(now: now), cooldown > now { return }
                let allowAuto = UserDefaults.standard.bool(forKey: "CodexAllowStatusProbe")
                guard allowAuto else { return }
                guard visible else { return }
                if let last = lastStatusProbe, now.timeIntervalSince(last) < automaticProbeCooldownSeconds { return }
            } else {
                // Override path: only respect in-memory cooldown (shorter, 30 min)
                // to prevent retry storms, but skip persisted cooldown and visibility.
                if let last = lastStatusProbe, now.timeIntervalSince(last) < 30 * 60 { return }
            }
        }

        // Authoritative pre-spawn gate (I1). `currentAuthState` is fed back
        // fire-and-forget and can be ≥1 poll STALE, so a freshly signed-out user
        // with no data reaches here via the `needsProbeOverride` path (which
        // bypasses cooldown + visibility) with `currentAuthState` still
        // `.unknown` → the hang-prone /status probe would spawn. Consult the
        // throttled authoritative probe (bounded 5s, never a false signed-out)
        // right before spawning; suppress on a definitive signed-out / missing
        // CLI regardless of `currentAuthState`.
        let liveCLIStatus = await throttledCodexLoginStatus()
        if Self.shouldSuppressStatusProbe(cliStatus: liveCLIStatus) {
            os_log("Codex: suppressing /status tmux probe (authoritative CLI status %{public}@)",
                   log: log, type: .info, String(describing: liveCLIStatus))
            // Deliberately do NOT set `lastStatusProbe` here: we never spawned the
            // tmux probe, and the authoritative subprocess is already throttled to
            // once per `cliLoginStatusReprobeInterval` (120s). Leaving
            // `lastStatusProbe` untouched lets a real probe fire promptly after a
            // re-login instead of waiting out the 30m/4h probe cooldown.
            return
        }

        let tmuxSnap = await runCodexStatusViaTMUX()
        // Set cooldown timestamp unconditionally so a failed probe doesn't allow
        // an immediate retry on the next tick.
        lastStatusProbe = now
        _ = CodexProbeCleanup.cleanupNowIfAuto()
        guard let tmuxSnap else { return }
        var merged = snapshot
        mergeRateLimitSnapshot(tmuxSnap, into: &merged, requirePositivePercent: true)
        // Persist auto-probe cooldown separately from UI freshness so a successful
        // probe does not make old data appear freshly updated for the whole window.
        setCodexAutoProbeCooldown(until: now.addingTimeInterval(automaticProbeCooldownSeconds))
    }

    /// Called by the auth classifier (Task 9) whenever its verdict changes. Codex has
    /// no live tmux fallback adapter to tear down (unlike Claude) — a currently running
    /// probe is a one-shot — so updating the state is enough to prevent the NEXT probe.
    func updateAuthState(_ state: UsageAuthState, generation: UInt64) {
        // Reentrancy guard (I2): polls resolving out of order can arrive here in
        // a different order than they started. Drop a write from an older
        // generation so a stale verdict never clobbers a newer one. Equal is
        // allowed (idempotent) so a lone in-flight verdict still applies.
        guard generation >= currentAuthStateGeneration else { return }
        currentAuthStateGeneration = generation
        currentAuthState = state
    }

    // Hard-probe entry point: forces a tmux /status probe regardless of staleness or prefs.
    // Returns diagnostics; merges snapshot on success.
    func forceProbeNow() async -> CodexProbeDiagnostics {
        if Self.shouldSuppressStatusProbe(currentAuthState) {
            os_log("Codex: suppressing hard /status probe (auth state %{public}@)",
                   log: log, type: .info, String(describing: currentAuthState))
            return CodexProbeDiagnostics(success: false, exitCode: 126, scriptPath: "(not run)", workdir: CodexProbeConfig.probeWorkingDirectory(), codexBin: nil, tmuxBin: nil, timeoutSecs: nil, stdout: "", stderr: "Probe suppressed: signed out or CLI not installed")
        }
        guard !FeatureFlags.disableCodexProbes else {
            return CodexProbeDiagnostics(success: false, exitCode: 127, scriptPath: "(not run)", workdir: CodexProbeConfig.probeWorkingDirectory(), codexBin: nil, tmuxBin: nil, timeoutSecs: nil, stdout: "", stderr: "Probes disabled by feature flag")
        }
        // Authoritative pre-spawn gate (I1): `currentAuthState` above can be
        // ≥1 poll stale, so also consult the throttled authoritative probe
        // (bounded 5s, never a false signed-out) before spawning the hang-prone
        // /status probe.
        let liveCLIStatus = await throttledCodexLoginStatus()
        if Self.shouldSuppressStatusProbe(cliStatus: liveCLIStatus) {
            os_log("Codex: suppressing hard /status probe (authoritative CLI status %{public}@)",
                   log: log, type: .info, String(describing: liveCLIStatus))
            return CodexProbeDiagnostics(success: false, exitCode: 126, scriptPath: "(not run)", workdir: CodexProbeConfig.probeWorkingDirectory(), codexBin: nil, tmuxBin: nil, timeoutSecs: nil, stdout: "", stderr: "Probe suppressed: CLI signed out or not installed")
        }
        let (snap, diag) = await runCodexStatusViaTMUXAndCollect()
        _ = CodexProbeCleanup.cleanupNowIfAuto()
        if let tmuxSnap = snap {
            var merged = snapshot
            mergeRateLimitSnapshot(tmuxSnap, into: &merged, requirePositivePercent: true)
        }
        return diag
    }

    private func runCodexStatusViaTMUX() async -> CodexUsageSnapshot? {
        let (snap, _) = await runCodexStatusViaTMUXAndCollect()
        return snap
    }

    private func runCodexStatusViaTMUXAndCollect() async -> (CodexUsageSnapshot?, CodexProbeDiagnostics) {
        guard let scriptURL = Bundle.main.url(forResource: "codex_status_capture", withExtension: "sh") else {
            let d = CodexProbeDiagnostics(success: false, exitCode: 127, scriptPath: "(missing)", workdir: CodexProbeConfig.probeWorkingDirectory(), codexBin: nil, tmuxBin: nil, timeoutSecs: nil, stdout: "", stderr: "Script not found in bundle")
            return (nil, d)
        }
        let workDir = CodexProbeConfig.probeWorkingDirectory()
        guard beginTmuxProbe() else {
            let d = CodexProbeDiagnostics(success: false, exitCode: 125, scriptPath: "(not run)", workdir: workDir, codexBin: nil, tmuxBin: nil, timeoutSecs: nil, stdout: "", stderr: "Probe already running")
            return (nil, d)
        }
        defer { endTmuxProbe() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]

        var env = ProcessInfo.processInfo.environment
        try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        env["WORKDIR"] = workDir
        env["TIMEOUT_SECS"] = env["TIMEOUT_SECS"] ?? "14"
        let resolver = CodexCLIEnvironment()
        let codexBin = resolver.resolveBinary(customPath: nil)?.path
        if let codexBin { env["CODEX_BIN"] = codexBin }
        let tmuxBin = resolveTmuxPathCached()
        if let tmuxBin { env["TMUX_BIN"] = tmuxBin }
        let probeLabel = makeProbeLabel()
        env["TMUX_LABEL"] = probeLabel
        activeProbeLabel = probeLabel
        defer { activeProbeLabel = nil }
        let timeoutValue = Int(env["TIMEOUT_SECS"] ?? "") ?? 14
        let scriptTimeoutSeconds = max(20, timeoutValue + 8)

        // Provide a Terminal-like PATH so Node and vendor binaries resolve inside tmux
        if let terminalPATH = terminalPATHCached() { env["PATH"] = terminalPATH }
        process.environment = env
        let out = Pipe(); let err = Pipe()
        process.standardOutput = out; process.standardError = err
        do { try process.run() } catch {
            let d = CodexProbeDiagnostics(success: false, exitCode: 127, scriptPath: scriptURL.path, workdir: workDir, codexBin: codexBin, tmuxBin: tmuxBin, timeoutSecs: env["TIMEOUT_SECS"], stdout: "", stderr: error.localizedDescription)
            #if DEBUG
            print("[CodexProbe] Failed to launch capture script: \(error.localizedDescription)")
            #endif
            return (nil, d)
        }
        let didExit = await waitForProcessExit(process, timeoutSeconds: scriptTimeoutSeconds, label: probeLabel, session: Self.probeSessionName)
        let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        // Schedule force-cleanup on ALL exit paths (success, error, timeout).
        // Waits 2s for shell EXIT trap, then kills by ps scanning — works even
        // when the socket was already deleted by the shell cleanup.
        let capturedLabel = probeLabel
        deferredTmuxCleanupTask?.cancel()
        deferredTmuxCleanupTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            await self?.forceCleanupProbeByLabel(capturedLabel)
            await self?.cleanupOrphanedTmuxLabels()
        }

        if !didExit {
            let d = CodexProbeDiagnostics(success: false, exitCode: 124, scriptPath: scriptURL.path, workdir: workDir, codexBin: codexBin, tmuxBin: tmuxBin, timeoutSecs: env["TIMEOUT_SECS"], stdout: stdout, stderr: stderr.isEmpty ? "Script timed out" : stderr)
            return (nil, d)
        }
        if process.terminationStatus != 0 {
            #if DEBUG
            if !stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                print("[CodexProbe] Script non-zero (\(process.terminationStatus)). stdout: \n\(stdout)")
            }
            if !stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                print("[CodexProbe] Script stderr: \n\(stderr)")
            }
            #endif
            let d = CodexProbeDiagnostics(success: false, exitCode: process.terminationStatus, scriptPath: scriptURL.path, workdir: workDir, codexBin: codexBin, tmuxBin: tmuxBin, timeoutSecs: env["TIMEOUT_SECS"], stdout: stdout, stderr: stderr)
            return (nil, d)
        }
        let snap = parseStatusJSON(stdout)
        let d = CodexProbeDiagnostics(success: snap != nil, exitCode: 0, scriptPath: scriptURL.path, workdir: workDir, codexBin: codexBin, tmuxBin: tmuxBin, timeoutSecs: env["TIMEOUT_SECS"], stdout: stdout, stderr: stderr)
        return (snap, d)
    }

    private func parseStatusJSON(_ json: String) -> CodexUsageSnapshot? {
        guard let data = json.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let ok = obj["ok"] as? Bool, !ok { return nil }
        var s = CodexUsageSnapshot()
        if let fh = obj["five_hour"] as? [String: Any] {
            let percent = statusProbePercent(from: fh)
            if let p = percent {
                s.fiveHourRemainingPercent = p
            }
            if let r = fh["resets"] as? String, percent != nil { s.fiveHourResetText = r }
            if percent != nil {
                s.hasFiveHourRateLimit = true
                s.fiveHourLimitsSource = .statusProbe
            }
        }
        if let wk = obj["weekly"] as? [String: Any] {
            let percent = statusProbePercent(from: wk)
            if let p = percent {
                s.weekRemainingPercent = p
            }
            if let r = wk["resets"] as? String, percent != nil { s.weekResetText = r }
            if percent != nil {
                s.hasWeekRateLimit = true
                s.weekLimitsSource = .statusProbe
            }
        }
        s.limitsSource = aggregateLimitsSource(for: s)
        s.eventTimestamp = Date()
        return s
    }

    private func statusProbePercent(from payload: [String: Any]) -> Int? {
        if let percent = payload["pct_left"] as? Int {
            return clampPercent(percent)
        }
        if let percent = payload["pct_left"] as? Double {
            return clampPercent(Int(percent.rounded()))
        }
        if let percent = payload["pct_left"] as? NSNumber {
            return clampPercent(percent.intValue)
        }
        return nil
    }

    private func isAuthoritativeLimitsSource(_ source: CodexLimitsSource?) -> Bool {
        switch source {
        case .oauth?, .cliRPC?, .statusProbe?:
            return true
        case .jsonlFallback?, nil:
            return false
        }
    }

    private func aggregateLimitsSource(for snapshot: CodexUsageSnapshot) -> CodexLimitsSource? {
        let sources = [snapshot.hasFiveHourRateLimit ? snapshot.fiveHourLimitsSource : nil,
                       snapshot.hasWeekRateLimit ? snapshot.weekLimitsSource : nil]
            .compactMap { $0 }
        guard let first = sources.first else { return nil }
        return sources.allSatisfy({ $0 == first }) ? first : nil
    }

    private func waitForProcessExit(_ process: Process,
                                    timeoutSeconds: Int,
                                    label: String,
                                    session: String) async -> Bool {
        let maxIterations = max(1, timeoutSeconds * 2)
        var iterations = 0
        while process.isRunning && iterations < maxIterations {
            try? await Task.sleep(nanoseconds: 500_000_000)
            iterations += 1
        }
        if process.isRunning {
            process.terminate()
            await cleanupTmuxProbe(label: label, session: session)
            var grace = 0
            while process.isRunning && grace < 6 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                grace += 1
            }
            if process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
            return false
        }
        // Belt-and-suspenders: even on clean script exit, verify the tmux server
        // is gone. The shell EXIT trap should handle it, but may silently fail.
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self.cleanupTmuxProbe(label: label, session: session)
        }
        return true
    }

    private func makeProbeLabel() -> String {
        let token = randomToken(length: Self.probeLabelLength)
        return Self.probeLabelPrefix + token
    }

    private func randomToken(length: Int) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let digits = Array("0123456789")
        let all = letters + digits
        var rng = SystemRandomNumberGenerator()
        guard length > 0 else { return "" }
        var chars: [Character] = []
        chars.reserveCapacity(length)
        chars.append(letters.randomElement(using: &rng) ?? "a")
        if length > 1 {
            for _ in 0..<(length - 2) {
                chars.append(all.randomElement(using: &rng) ?? "a")
            }
            chars.append(digits.randomElement(using: &rng) ?? "0")
        }
        return String(chars)
    }

    private func cleanupOrphanedProbeProcesses() async {
        let workDir = CodexProbeConfig.probeWorkingDirectory()
        let markers = workDirMarkers(workDir)
        let snapshot = await runProcess(executable: "/bin/ps",
                                        arguments: ["-A", "-o", "pid=", "-o", "command="],
                                        timeoutSeconds: 2)
        guard !snapshot.stdout.isEmpty else {
            await cleanupOrphanedTmuxLabels()
            return
        }
        var labels = Set<String>()
        var pids: [pid_t] = []
        for line in snapshot.stdout.split(separator: "\n") {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let splitIndex = trimmed.firstIndex(where: { $0.isWhitespace }) else { continue }
            let pidString = String(trimmed[..<splitIndex])
            let command = String(trimmed[splitIndex...]).trimmingCharacters(in: .whitespaces)
            guard let pidValue = Int32(pidString) else { continue }
            let lowerCommand = command.lowercased()
            guard lowerCommand.contains("codex") else { continue }
            if lowerCommand.contains("codex_status_capture") { continue }
            let envSnapshot = await runProcess(executable: "/bin/ps",
                                               arguments: ["eww", "-p", pidString],
                                               timeoutSeconds: 2)
            let envLine = envSnapshot.stdout
            guard !envLine.isEmpty else { continue }
            guard envLine.contains("__CFBundleIdentifier=com.triada.AgentSessions") else { continue }
            guard markers.contains(where: { envLine.contains($0) }) else { continue }
            pids.append(pid_t(pidValue))
            if let label = extractTmuxLabel(from: envLine, expectedPrefix: Self.probeLabelPrefix) {
                labels.insert(label)
            }
        }
        // Secondary: find codex processes whose CWD matches the probe working directory.
        // The ps-eww check above misses processes inside tmux (no inherited env markers).
        // "-c codex" is a prefix match and may capture unrelated processes (e.g. codex-something),
        // but the CWD equality check below provides a sufficient safety filter.
        let lsofResult = await runProcess(
            executable: "/usr/sbin/lsof",
            arguments: ["-w", "-a", "-c", "codex", "-d", "cwd", "-nP", "-F", "pn"],
            timeoutSeconds: 3
        )
        if !lsofResult.stdout.isEmpty {
            let normalizedWD = normalizeProbePath(workDir)
            var cwdPID: Int32? = nil
            for line in lsofResult.stdout.split(separator: "\n") {
                let s = String(line)
                if s.hasPrefix("p"), let pid = Int32(s.dropFirst()) {
                    cwdPID = pid
                } else if s.hasPrefix("n"), let pid = cwdPID {
                    if normalizeProbePath(String(s.dropFirst())) == normalizedWD,
                       !pids.contains(pid_t(pid)) {
                        pids.append(pid_t(pid))
                    }
                }
            }
        }
        labels.formUnion(scanTmuxLabels(prefix: Self.probeLabelPrefix))
        for label in labels {
            if await tmuxServerLooksLikeProbe(label: label,
                                              session: Self.probeSessionName,
                                              expectedCommandToken: "codex") {
                await cleanupTmuxProbe(label: label, session: Self.probeSessionName)
            }
        }
        for pid in pids {
            await terminateProcessGroup(pid: pid)
        }
        // Kill socketless probe tmux servers: these survive when kill-server can't reach
        // them because the socket was already deleted by a prior partial cleanup.
        // Reuse the snapshot already captured above to avoid a redundant ps -A call.
        terminateSocketlessProbeServers(labelPrefix: Self.probeLabelPrefix,
                                       psOutput: snapshot.stdout)
    }

    private func cleanupOrphanedTmuxLabels() async {
        let labels = scanTmuxLabels(prefix: Self.probeLabelPrefix)
        for label in labels {
            if await tmuxServerLooksLikeProbe(label: label,
                                              session: Self.probeSessionName,
                                              expectedCommandToken: "codex") {
                await cleanupTmuxProbe(label: label, session: Self.probeSessionName)
            } else {
                // Server is dead/unreachable — socket is an orphan. Remove it.
                // The as-cx- prefix is unique to our probes, so this is always safe.
                removeOrphanedSocketFiles(label: label)
            }
        }
        // Also kill socketless probe tmux servers (socket deleted but process alive).
        let psSnap = await runProcess(executable: "/bin/ps",
                                      arguments: ["-A", "-o", "pid=", "-o", "command="],
                                      timeoutSeconds: 2)
        terminateSocketlessProbeServers(labelPrefix: Self.probeLabelPrefix,
                                       psOutput: psSnap.stdout)
    }

    /// Forcefully clean up a probe by scanning the process table.
    /// Does NOT rely on tmux socket/commands — works even when socket is already deleted.
    private func forceCleanupProbeByLabel(_ label: String) async {
        // 1. Find and kill the tmux server process by its command-line label argument
        let psSnap = await runProcess(executable: "/bin/ps",
                                      arguments: ["-A", "-o", "pid=", "-o", "command="],
                                      timeoutSeconds: 2)
        let labelArg = "-L \(label)"
        for line in psSnap.stdout.split(separator: "\n") {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let command = String(parts[1])
            if command.contains("tmux"), command.contains(labelArg) {
                _ = kill(pid_t(pid), SIGKILL)
            }
        }
        // 2. Kill orphaned codex processes by CWD. When another probe is active,
        // find its tmux server PID and protect its entire process tree.
        // Fresh ps snapshot is required: the active probe may have started after
        // the snapshot used for step 1, so its tmux server wouldn't appear there.
        var activeTmuxPID: Int32? = nil
        if let currentLabel = activeProbeLabel {
            activeTmuxPID = await findTmuxServerPID(label: currentLabel)
        }
        await killProbeProcessesByCWD(protectDescendantsOf: activeTmuxPID)
        // 3. Remove socket files
        removeOrphanedSocketFiles(label: label)
    }

    /// Kill codex processes whose CWD matches the probe working directory.
    /// When `protectDescendantsOf` is set, skips any process whose ancestor chain
    /// includes that PID (i.e., belongs to the active probe's tmux tree).
    private func killProbeProcessesByCWD(protectDescendantsOf protectedRootPID: Int32? = nil) async {
        let workDir = CodexProbeConfig.probeWorkingDirectory()
        let normalizedWD = normalizeProbePath(workDir)
        let lsofResult = await runProcess(
            executable: "/usr/sbin/lsof",
            arguments: ["-w", "-a", "-c", "codex", "-d", "cwd", "-nP", "-F", "pn"],
            timeoutSeconds: 3
        )
        guard !lsofResult.stdout.isEmpty else { return }

        // Build a pid→ppid map once (avoids per-process ps calls).
        var ppidMap: [Int32: Int32] = [:]
        if protectedRootPID != nil {
            let psSnap = await runProcess(executable: "/bin/ps",
                                          arguments: ["-A", "-o", "pid=", "-o", "ppid="],
                                          timeoutSeconds: 2)
            for line in psSnap.stdout.split(separator: "\n") {
                let cols = line.split(whereSeparator: { $0.isWhitespace })
                if cols.count >= 2, let pid = Int32(cols[0]), let ppid = Int32(cols[1]) {
                    ppidMap[pid] = ppid
                }
            }
        }

        var cwdPID: Int32? = nil
        for line in lsofResult.stdout.split(separator: "\n") {
            let s = String(line)
            if s.hasPrefix("p"), let pid = Int32(s.dropFirst()) {
                cwdPID = pid
            } else if s.hasPrefix("n"), let pid = cwdPID {
                if normalizeProbePath(String(s.dropFirst())) == normalizedWD {
                    if let root = protectedRootPID, isDescendant(pid, of: root, ppidMap: ppidMap) {
                        continue
                    }
                    await terminateProcessGroup(pid: pid_t(pid))
                }
            }
        }
    }

    /// Walk the ppid chain to check if `pid` is a descendant of `ancestorPID`.
    private func isDescendant(_ pid: Int32, of ancestorPID: Int32, ppidMap: [Int32: Int32]) -> Bool {
        var current = pid
        var hops = 0
        while let parent = ppidMap[current], parent > 1, hops < 20 {
            if parent == ancestorPID { return true }
            current = parent
            hops += 1
        }
        return false
    }

    /// Find the tmux **server** PID for a given label from a fresh ps snapshot.
    /// Filters out short-lived tmux client processes (capture-pane, send-keys, etc.)
    /// by requiring the command to contain "new-session" or "start-server", or by
    /// falling back to the process with the lowest PID (the server starts first).
    private func findTmuxServerPID(label: String) async -> Int32? {
        let snap = await runProcess(executable: "/bin/ps",
                                    arguments: ["-A", "-o", "pid=", "-o", "command="],
                                    timeoutSeconds: 2)
        let labelArg = "-L \(label)"
        var serverPID: Int32? = nil
        var lowestPID: Int32? = nil
        for line in snap.stdout.split(separator: "\n") {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let command = String(parts[1])
            guard command.contains("tmux"), command.contains(labelArg) else { continue }
            // Prefer the server process (new-session or start-server in command)
            if command.contains("new-session") || command.contains("start-server") {
                serverPID = pid
                break
            }
            // Track lowest PID as fallback (server starts before clients)
            if lowestPID == nil || pid < (lowestPID ?? Int32.max) {
                lowestPID = pid
            }
        }
        return serverPID ?? lowestPID
    }

    private func removeOrphanedSocketFiles(label: String) {
        guard label.hasPrefix(Self.probeLabelPrefix) else { return }
        let uid = getuid()
        for root in ["/private/tmp/tmux-\(uid)", "/tmp/tmux-\(uid)"] {
            try? FileManager.default.removeItem(atPath: "\(root)/\(label)")
        }
    }

    private func extractTmuxLabel(from command: String, expectedPrefix: String) -> String? {
        guard let range = command.range(of: "TMUX=") else { return nil }
        let after = command[range.upperBound...]
        let end = after.firstIndex(where: { $0.isWhitespace }) ?? after.endIndex
        let value = String(after[..<end])
        let socketPath = value.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first
        guard let socketPath else { return nil }
        let label = URL(fileURLWithPath: String(socketPath)).lastPathComponent
        return label.hasPrefix(expectedPrefix) ? label : nil
    }

    private func workDirMarkers(_ workDir: String) -> [String] {
        let escaped = workDir.replacingOccurrences(of: " ", with: "\\ ")
        if escaped == workDir {
            return ["WORKDIR=\(workDir)"]
        }
        return ["WORKDIR=\(workDir)", "WORKDIR=\(escaped)"]
    }

    private func scanTmuxLabels(prefix: String) -> Set<String> {
        let uid = getuid()
        let roots = ["/private/tmp/tmux-\(uid)", "/tmp/tmux-\(uid)"]
        var labels = Set<String>()
        let fm = FileManager.default
        for root in roots {
            let rootURL = URL(fileURLWithPath: root)
            guard let contents = try? fm.contentsOfDirectory(at: rootURL,
                                                             includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles]) else { continue }
            for entry in contents {
                let name = entry.lastPathComponent
                if name.hasPrefix(prefix) {
                    labels.insert(name)
                }
            }
        }
        return labels
    }

    private func tmuxServerLooksLikeProbe(label: String,
                                          session: String,
                                          expectedCommandToken: String) async -> Bool {
        guard let tmuxPath = resolveTmuxPathCached() else { return false }
        let sessions = await runProcess(executable: tmuxPath,
                                        arguments: ["-L", label, "list-sessions", "-F", "#{session_name}"],
                                        timeoutSeconds: 2)
        guard sessions.status == 0 else { return false }
        let sessionNames = sessions.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard sessionNames.contains(session) else { return false }
        let clients = await runProcess(executable: tmuxPath,
                                       arguments: ["-L", label, "list-clients", "-t", session, "-F", "#{client_name}"],
                                       timeoutSeconds: 2)
        if clients.status == 0 {
            let trimmedClients = clients.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedClients.isEmpty { return false }
        }
        let env = await runProcess(executable: tmuxPath,
                                   arguments: ["-L", label, "show-environment", "-g"],
                                   timeoutSeconds: 2)
        if env.status == 0, env.stdout.contains("AS_PROBE=1") {
            guard env.stdout.contains("AS_PROBE_APP=com.triada.AgentSessions") else { return false }
            guard env.stdout.contains("AS_PROBE_KIND=codex") else { return false }
            return true
        }
        let panes = await runProcess(executable: tmuxPath,
                                     arguments: ["-L", label, "list-panes", "-t", session, "-F", "#{pane_current_command} #{pane_start_command}"],
                                     timeoutSeconds: 2)
        guard panes.status == 0 else { return false }
        let paneInfo = panes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !paneInfo.isEmpty else { return false }
        return paneInfo.contains(expectedCommandToken.lowercased())
    }

    private func cleanupTmuxProbe(label: String, session: String) async {
        guard let tmuxPath = resolveTmuxPathCached() else { return }
        if let panePid = await tmuxPanePID(tmuxPath: tmuxPath, label: label, session: session) {
            await terminateProcessGroup(pid: panePid)
        }
        _ = await runProcess(executable: tmuxPath,
                             arguments: ["-L", label, "kill-session", "-t", session],
                             timeoutSeconds: 2)
        _ = await runProcess(executable: tmuxPath,
                             arguments: ["-L", label, "kill-server"],
                             timeoutSeconds: 2)
        // Remove orphaned socket files (parity with claude_usage_capture.sh)
        let uid = getuid()
        for root in ["/private/tmp/tmux-\(uid)", "/tmp/tmux-\(uid)"] {
            let socketPath = "\(root)/\(label)"
            try? FileManager.default.removeItem(atPath: socketPath)
        }
    }

    private func tmuxPanePID(tmuxPath: String, label: String, session: String) async -> pid_t? {
        let result = await runProcess(executable: tmuxPath,
                                      arguments: ["-L", label, "display-message", "-p", "-t", "\(session):0.0", "#{pane_pid}"],
                                      timeoutSeconds: 2)
        guard result.status == 0 else { return nil }
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pidValue = Int32(trimmed) else { return nil }
        return pid_t(pidValue)
    }

    private func terminateProcessGroup(pid: pid_t) async {
        guard pid > 0 else { return }
        if pid == getpid() { return }
        let pgid = getpgid(pid)
        let appPgid = getpgrp()
        if pgid > 0 && pgid != appPgid {
            _ = kill(-pgid, SIGTERM)
        } else {
            _ = kill(pid, SIGTERM)
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        if pgid > 0 && pgid != appPgid {
            _ = kill(-pgid, SIGKILL)
        } else {
            _ = kill(pid, SIGKILL)
        }
    }

    private func runProcess(executable: String,
                            arguments: [String],
                            timeoutSeconds: Int) async -> (status: Int32, stdout: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do { try process.run() } catch { return (127, "") }
        let maxIterations = max(1, timeoutSeconds * 10)
        var iterations = 0
        while process.isRunning && iterations < maxIterations {
            try? await Task.sleep(nanoseconds: 100_000_000)
            iterations += 1
        }
        if process.isRunning {
            process.terminate()
            return (124, "")
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout)
    }

    /// How long a healthy live reading stays on screen after polls start failing.
    nonisolated static let failureGraceSeconds: TimeInterval = 5 * 60

    nonisolated static func liveReadingIsWithinFailureGrace(_ snapshot: CodexUsageSnapshot, now: Date) -> Bool {
        guard snapshot.quotaFetchIssue == nil else { return false }
        var authoritativeObservations: [Date] = []
        if snapshot.hasFiveHourRateLimit,
           (snapshot.fiveHourLimitsSource == .oauth || snapshot.fiveHourLimitsSource == .cliRPC),
           let observedAt = snapshot.fiveHourEventTimestamp ?? snapshot.eventTimestamp {
            authoritativeObservations.append(observedAt)
        }
        if snapshot.hasWeekRateLimit,
           (snapshot.weekLimitsSource == .oauth || snapshot.weekLimitsSource == .cliRPC),
           let observedAt = snapshot.weekEventTimestamp ?? snapshot.eventTimestamp {
            authoritativeObservations.append(observedAt)
        }
        guard !authoritativeObservations.isEmpty else { return false }
        return authoritativeObservations.allSatisfy {
            now.timeIntervalSince($0) < failureGraceSeconds
        }
    }

    private func nextInterval() -> UInt64 {
        // Read Codex-specific polling interval. Visible limits surfaces are capped
        // at 3 minutes so pinned cockpits and menu-bar tracking stay current.
        let storedInterval = UserDefaults.standard.object(forKey: "CodexPollingInterval") as? Int
        let visibleInterval = Self.visiblePollingIntervalSeconds(storedInterval: storedInterval)

        // Energy optimization: Stop polling entirely when nothing is visible
        // (menu bar and strips both hidden)
        let urgent = isUrgent()
        if visibilityMode == .hidden && !urgent {
            // When hidden and not urgent: don't poll at all (1 hour = effectively disabled)
            return 3600 * 1_000_000_000
        }

        // A temporary outage must not inherit a longer user polling interval while
        // a usage surface is visible. A background menu on battery keeps its
        // three-minute cadence; the fetchers' own backoff spaces a long outage.
        if snapshot.quotaFetchIssue != nil,
           visibilityMode == .active || (visibilityMode == .menuBackground && Self.onACPower()) {
            return 60 * 1_000_000_000
        }

        // Energy optimization: Menu-bar background visibility should tick rarely and cheaply.
        if visibilityMode == .menuBackground && !urgent {
            if !Self.onACPower() {
                return 3 * 60 * 1_000_000_000
            }
            // JSONL parse is mtime-guarded and preferred live-limit fetches have their own cooldown.
            return visibleInterval * 1_000_000_000
        }

        // Policy when visible or urgent:
        // - On AC power: use userInterval
        // - On battery: 3 minutes
        if !Self.onACPower() {
            return 3 * 60 * 1_000_000_000
        }
        return visibleInterval * 1_000_000_000
    }

    private nonisolated static func visiblePollingIntervalSeconds(storedInterval: Int?) -> UInt64 {
        let userInterval = UInt64(storedInterval ?? 60)
        return min(max(UInt64(60), userInterval), 3 * 60)
    }

#if DEBUG
    nonisolated static func visiblePollingIntervalSecondsForTesting(storedInterval: Int?) -> UInt64 {
        visiblePollingIntervalSeconds(storedInterval: storedInterval)
    }
#endif

    private func isUrgent() -> Bool {
        // Urgent if 5-hour limit is running low (≤20% remaining = ≥80% used)
        if snapshot.fiveHourPercentUsed() >= 80 { return true }
        if let reset = lastFiveHourResetDate {
            if reset.timeIntervalSinceNow <= 15 * 60 { return true }
        }
        return false
    }

    private func ensureOrphanCleanupIfNeeded() async {
        if let last = lastOrphanCleanupAt, Date().timeIntervalSince(last) < orphanCleanupMinInterval { return }
        lastOrphanCleanupAt = Date()
        await cleanupOrphanedProbeProcesses()
    }

    private func ensureMenuBarOrphanCleanupIfNeeded() async {
        if let last = lastOrphanCleanupAt, Date().timeIntervalSince(last) < orphanCleanupMinInterval { return }
        // didRunMenuBarOrphanCleanup is intentionally one-shot per session: the menu-bar
        // path only needs to run once on launch. Periodic re-runs are handled by
        // ensureOrphanCleanupIfNeeded (which calls cleanupOrphanedProbeProcesses).
        guard !didRunMenuBarOrphanCleanup else { return }
        didRunMenuBarOrphanCleanup = true

        // Cheap guard: if there are no tmux labels, avoid resolving tmux or running commands.
        let labels = scanTmuxLabels(prefix: Self.probeLabelPrefix)
        guard !labels.isEmpty else { return }
        await cleanupOrphanedTmuxLabels()
    }

    private static func onACPower() -> Bool {
        // Best-effort detection using IOKit; fall back to assuming AC if unavailable.
        #if os(macOS)
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        if let typeCF = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() {
            let type = typeCF as String
            return type == (kIOPSACPowerValue as String)
        }
        #endif
        // Fallback: if Low Power Mode is enabled, treat as battery-like
        if #available(macOS 12.0, *) {
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        }
        return true
    }

    // MARK: - Log probe helpers

    private func sessionsRoots() -> [URL] {
        var roots: [URL] = []
        func add(_ path: String) {
            var isDir: ObjCBool = false
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                roots.append(url)
            }
        }
        if let override = UserDefaults.standard.string(forKey: PreferencesKey.Paths.codexSessionsRootOverride), !override.isEmpty {
            add(override)
        }
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            add((env as NSString).appendingPathComponent("sessions"))
        }
        add((NSHomeDirectory() as NSString).appendingPathComponent(".codex/sessions"))
        // Dedup by path
        var seen = Set<String>()
        roots = roots.filter { seen.insert($0.path).inserted }
        return roots
    }

    private func shouldSkipLogParse(latestCandidate: URL?, now: Date) -> Bool {
        guard let latestCandidate else { return false }
        guard let candidateMTime = fileModificationDate(latestCandidate) else { return false }
        guard latestCandidate.path == lastAppliedSourceFilePath else { return false }
        guard candidateMTime == lastAppliedSourceFileMTime else { return false }
        guard let lastEvent = lastAppliedEventTimestamp else { return false }
        return now.timeIntervalSince(lastEvent) <= unchangedParseSkipFreshnessSeconds
    }

    private func newestCandidateFile(roots: [URL], daysBack: Int, limit: Int) -> URL? {
        var newest: URL? = nil
        var newestDate: Date = .distantPast
        for root in roots {
            let candidates = findCandidateFiles(root: root, daysBack: daysBack, limit: limit)
            guard let first = candidates.first else { continue }
            let modified = fileModificationDate(first) ?? .distantPast
            if modified > newestDate {
                newest = first
                newestDate = modified
            }
        }
        return newest
    }

    private func fileModificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
    }

    private func probeLatestRateLimits(roots: [URL], expandSearch: Bool) -> RateLimitSummary? {
        var files: [URL] = []
        for r in roots {
            files.append(contentsOf: findCandidateFiles(root: r,
                                                        daysBack: 10,
                                                        limit: preferredLogProbeCandidateLimit))
        }
        // Global sort by mtime desc across roots
        files.sort { (a, b) in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            return da > db
        }
        for url in files {
            if let summary = parseTokenCountTail(url: url) { return summary }
        }

        if expandSearch {
            var expanded: [URL] = []
            for r in roots {
                expanded.append(contentsOf: findCandidateFiles(root: r,
                                                               daysBack: 10,
                                                               limit: fallbackLogProbeCandidateLimit))
            }
            expanded.sort { (a, b) in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                return da > db
            }
            for url in expanded {
                if let summary = parseTokenCountTail(url: url) { return summary }
            }
        }

        return RateLimitSummary(
            fiveHour: RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil),
            weekly: RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil),
            eventTimestamp: nil,
            stale: true,
            sourceFile: nil,
            missingRateLimits: true
        )
    }

    private func findCandidateFiles(root: URL, daysBack: Int, limit: Int) -> [URL] {
        var urls: [URL] = []
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let fm = FileManager.default
        for offset in 0...daysBack {
            guard let day = cal.date(byAdding: .day, value: -offset, to: now) else { continue }
            let comps = cal.dateComponents([.year, .month, .day], from: day)
            guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
            let folder = root
                .appendingPathComponent(String(format: "%04d", y))
                .appendingPathComponent(String(format: "%02d", m))
                .appendingPathComponent(String(format: "%02d", d))
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue {
                if let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
                    for u in items where u.pathExtension.lowercased() == "jsonl" {
                        urls.append(u)
                    }
                }
            }
            if urls.count >= limit { break }
        }
        urls.sort { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            return da > db
        }
        if urls.count > limit { urls = Array(urls.prefix(limit)) }
        return urls
    }

    private func parseTokenCountTail(url: URL) -> RateLimitSummary? {
        guard let lines = tailLines(url: url, maxBytes: logTailReadMaxBytes) else { return nil }
        var fallbackSummary: RateLimitSummary? = nil
        var didCaptureNewestUsage = false
        var newestRelevantTimestamp: Date? = nil
        // Walk most-recent → older. Be permissive about shape; Codex logs can vary.
        for raw in lines.reversed() {
            guard let data = raw.data(using: .utf8) else { continue }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            // Prefer nested payload, but fall back to top-level when payload is absent.
            let payload = (obj["payload"] as? [String: Any]) ?? obj

            // Establish a createdAt for this event (best-effort)
            let createdAt = decodeFlexibleDate(obj["created_at"]) ??
                            decodeFlexibleDate(payload["created_at"]) ??
                            decodeFlexibleDate(obj["timestamp"]) ??
                            decodeFlexibleDate(payload["timestamp"]) ??
                            Date()
            if newestRelevantTimestamp == nil, isRelevantRateLimitOrUsageEvent(payload: payload, obj: obj) {
                newestRelevantTimestamp = createdAt
            }

            // Surface usage tokens if present (new or legacy forms)
            if !didCaptureNewestUsage {
                didCaptureNewestUsage = extractUsageIfPresent(from: payload, createdAt: createdAt)
            }

            // Rate limits may appear at payload.rate_limits or (legacy) at top-level
            if let rate = (payload["rate_limits"] as? [String: Any]) ?? (obj["rate_limits"] as? [String: Any]) {
                guard let summary = makeRateLimitSummary(rate: rate, createdAt: createdAt, sourceFile: url) else { continue }
                let limitID = normalizeLimitID(rate["limit_id"])
                if limitID == "codex" || limitID == nil {
                    return summary
                }
                if fallbackSummary == nil {
                    fallbackSummary = summary
                }
                continue
            }

            // Legacy: token_count style where rate_limits nested under payload.info
            if let kind = payload["type"] as? String, kind.lowercased() == "token_count" {
                if let info = payload["info"] as? [String: Any], let rate = info["rate_limits"] as? [String: Any] {
                    guard let summary = makeRateLimitSummary(rate: rate, createdAt: createdAt, sourceFile: url) else { continue }
                    let limitID = normalizeLimitID(rate["limit_id"])
                    if limitID == "codex" || limitID == nil {
                        return summary
                    }
                    if fallbackSummary == nil {
                        fallbackSummary = summary
                    }
                }
            }
        }
        if let fallbackSummary {
            return fallbackSummary
        }
        if let newestRelevantTimestamp {
            return RateLimitSummary(
                fiveHour: RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil),
                weekly: RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil),
                eventTimestamp: newestRelevantTimestamp,
                stale: true,
                sourceFile: url,
                missingRateLimits: true
            )
        }
        return nil
    }

    private func isRelevantRateLimitOrUsageEvent(payload: [String: Any], obj: [String: Any]) -> Bool {
        if (payload["rate_limits"] as? [String: Any]) != nil || (obj["rate_limits"] as? [String: Any]) != nil {
            return true
        }
        let kind = (payload["type"] as? String)?.lowercased() ?? ""
        if kind == "token_count" { return true }
        if kind == "turn.completed" || kind == "turn_completed" || kind == "turn-completed" { return true }
        return false
    }

    // MARK: - Usage extraction (new + legacy)

    @discardableResult
    private func extractUsageIfPresent(from payload: [String: Any], createdAt: Date) -> Bool {
        // New model: turn.completed with usage {...}
        if let kind = (payload["type"] as? String)?.lowercased(), kind == "turn.completed" || kind == "turn_completed" || kind == "turn-completed" {
            if let usage = payload["usage"] as? [String: Any] ?? (payload["data"] as? [String: Any])?["usage"] as? [String: Any] {
                let parsedInput = intValue(usage["input_tokens"])
                let parsedCachedInput = intValue(usage["cached_input_tokens"])
                let parsedOutput = intValue(usage["output_tokens"])
                let parsedReasoning = intValue(usage["reasoning_output_tokens"])
                let parsedTotal = intValue(usage["total_tokens"])
                var s = snapshot
                var decodedAnyField = false
                if let parsedInput {
                    s.lastInputTokens = parsedInput
                    decodedAnyField = true
                }
                if let parsedCachedInput {
                    s.lastCachedInputTokens = parsedCachedInput
                    decodedAnyField = true
                }
                if let parsedOutput {
                    s.lastOutputTokens = parsedOutput
                    decodedAnyField = true
                }
                if let parsedReasoning {
                    s.lastReasoningOutputTokens = parsedReasoning
                    decodedAnyField = true
                }
                if let parsedTotal {
                    s.lastTotalTokens = parsedTotal
                    decodedAnyField = true
                } else if (parsedInput != nil || parsedOutput != nil),
                          let i = s.lastInputTokens,
                          let o = s.lastOutputTokens {
                    s.lastTotalTokens = i + o
                    decodedAnyField = true
                }

                guard decodedAnyField else { return false }
                snapshot = s
                updateHandler(snapshot)
                // Usage sampling for cap ETA disabled; analytics will compute on demand.
                return true
            }
        }
        // Legacy path: token_count.info.last_token_usage {...}
        if let kind = (payload["type"] as? String)?.lowercased(), kind == "token_count" {
            if let info = payload["info"] as? [String: Any] {
                if let last = info["last_token_usage"] as? [String: Any] {
                    let parsedInput = intValue(last["input_tokens"])
                    let parsedCachedInput = intValue(last["cached_input_tokens"])
                    let parsedOutput = intValue(last["output_tokens"])
                    let parsedReasoning = intValue(last["reasoning_output_tokens"])
                    let parsedTotal = intValue(last["total_tokens"])
                    var s = snapshot
                    var decodedAnyField = false
                    if let parsedInput {
                        s.lastInputTokens = parsedInput
                        decodedAnyField = true
                    }
                    if let parsedCachedInput {
                        s.lastCachedInputTokens = parsedCachedInput
                        decodedAnyField = true
                    }
                    if let parsedOutput {
                        s.lastOutputTokens = parsedOutput
                        decodedAnyField = true
                    }
                    if let parsedReasoning {
                        s.lastReasoningOutputTokens = parsedReasoning
                        decodedAnyField = true
                    }
                    if let parsedTotal {
                        s.lastTotalTokens = parsedTotal
                        decodedAnyField = true
                    } else if (parsedInput != nil || parsedOutput != nil),
                              let i = s.lastInputTokens,
                              let o = s.lastOutputTokens {
                        s.lastTotalTokens = i + o
                        decodedAnyField = true
                    }

                    guard decodedAnyField else { return false }
                    snapshot = s
                    updateHandler(snapshot)
                    // Usage sampling for cap ETA disabled; analytics will compute on demand.
                    return true
                }
            }
        }
        return false
    }

    private func intValue(_ any: Any?) -> Int? {
        guard let any else { return nil }
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d.rounded()) }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let v = Double(s) { return Int(v.rounded()) }
        return nil
    }

    private func makeRateLimitSummary(rate: [String: Any], createdAt: Date, sourceFile: URL) -> RateLimitSummary? {
        let capturedAt = decodeFlexibleDate(rate["captured_at"] as Any?) ?? createdAt
        if capturedAt > Date() { return nil }
        let primary = decodeWindow(rate["primary"] as? [String: Any], created: createdAt, capturedAt: capturedAt)
        let secondary = decodeWindow(rate["secondary"] as? [String: Any], created: createdAt, capturedAt: capturedAt)
        // Route by window length, not slot: OpenAI can move the weekly window into
        // `primary` (nulling `secondary`) when it drops the 5h window. Classifying
        // by window_minutes keeps each window on its own line and auto-recovers.
        let routing = CodexRateLimitWindowClassifier.route(
            Self.windowInput(from: primary),
            Self.windowInput(from: secondary)
        )
        let stale = Date().timeIntervalSince(capturedAt) > 3 * 60
        return RateLimitSummary(
            fiveHour: Self.windowInfo(from: routing.fiveHour),
            weekly: Self.windowInfo(from: routing.weekly),
            eventTimestamp: capturedAt,
            stale: stale,
            sourceFile: sourceFile,
            suspect: routing.suspect
        )
    }

    /// Adapt a decoded JSONL window into classifier input. A window carrying no
    /// percent, reset, or length carried no signal — treat it as absent (nil) so
    /// an empty `secondary` is not mistaken for suspect data.
    private static func windowInput(from info: RateLimitWindowInfo) -> CodexRateLimitWindowInput? {
        if info.remainingPercent == nil, info.resetAt == nil, info.windowMinutes == nil {
            return nil
        }
        return CodexRateLimitWindowInput(
            remainingPercent: info.remainingPercent.map(Double.init),
            resetAt: info.resetAt,
            windowMinutes: info.windowMinutes
        )
    }

    private static func windowInfo(from input: CodexRateLimitWindowInput?) -> RateLimitWindowInfo {
        guard let input else {
            return RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil)
        }
        return RateLimitWindowInfo(
            remainingPercent: input.remainingPercent.map { Int($0.rounded()) },
            resetAt: input.resetAt,
            windowMinutes: input.windowMinutes
        )
    }

    private func normalizeLimitID(_ any: Any?) -> String? {
        guard let raw = any as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }

    // MARK: - Flexible date decoding for Codex logs

    private func decodeFlexibleDate(_ any: Any?) -> Date? {
        guard let any = any else { return nil }
        // Numeric epoch seconds/millis/micros
        if let d = any as? Double { return Date(timeIntervalSince1970: normalizeEpochSeconds(d)) }
        if let i = any as? Int { return Date(timeIntervalSince1970: normalizeEpochSeconds(Double(i))) }
        if let s = any as? String {
            // Digits-only string → numeric epoch
            if CharacterSet.decimalDigits.isSuperset(of: CharacterSet(charactersIn: s)),
               let val = Double(s) {
                return Date(timeIntervalSince1970: normalizeEpochSeconds(val))
            }
            // ISO8601 with or without fractional seconds
            let iso1 = ISO8601DateFormatter(); iso1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso1.date(from: s) { return d }
            let iso2 = ISO8601DateFormatter(); iso2.formatOptions = [.withInternetDateTime]
            if let d = iso2.date(from: s) { return d }
            // Common textual fallbacks
            let fmts = [
                "yyyy-MM-dd HH:mm:ssZZZZZ",
                "yyyy-MM-dd HH:mm:ss",
                "yyyy/MM/dd HH:mm:ssZZZZZ",
                "yyyy/MM/dd HH:mm:ss"
            ]
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
            for f in fmts { df.dateFormat = f; if let d = df.date(from: s) { return d } }
        }
        return nil
    }

    private func normalizeEpochSeconds(_ value: Double) -> Double {
        // Heuristic: >1e14 → microseconds; >1e11 → milliseconds; else seconds
        if value > 1e14 { return value / 1_000_000 }
        if value > 1e11 { return value / 1_000 }
        return value
    }

    private func decodeWindow(_ dict: [String: Any]?, created: Date, capturedAt: Date?) -> RateLimitWindowInfo {
        guard let dict else { return RateLimitWindowInfo(remainingPercent: nil, resetAt: nil, windowMinutes: nil) }

        // Parse remaining percentage (post Nov 24, 2025 server-side change)
        var remaining: Int?
        if let d = dict["remaining_percent"] as? Double { remaining = Int(d.rounded()) }
        else if let i = dict["remaining_percent"] as? Int { remaining = max(0, min(100, i)) }
        else if let n = dict["remaining_percent"] as? NSNumber { remaining = Int(truncating: n) }
        // Alternate naming: pct_left, pct_remaining
        else if let d = dict["pct_left"] as? Double { remaining = Int(d.rounded()) }
        else if let i = dict["pct_left"] as? Int { remaining = max(0, min(100, i)) }
        else if let d = dict["pct_remaining"] as? Double { remaining = Int(d.rounded()) }
        else if let i = dict["pct_remaining"] as? Int { remaining = max(0, min(100, i)) }
        // Fallback: JSONL still uses used_percent (convert to remaining)
        else if let d = dict["used_percent"] as? Double { remaining = max(0, min(100, 100 - Int(d.rounded()))) }
        else if let i = dict["used_percent"] as? Int { remaining = max(0, min(100, 100 - i)) }
        else if let n = dict["used_percent"] as? NSNumber { remaining = max(0, min(100, 100 - Int(truncating: n))) }

        var resetsVal: Double?
        if let d = dict["resets_in_seconds"] as? Double { resetsVal = d }
        else if let i = dict["resets_in_seconds"] as? Int { resetsVal = Double(i) }
        else if let n = dict["resets_in_seconds"] as? NSNumber { resetsVal = n.doubleValue }

        // Coerce Int/Double/NSNumber/String — the routing classifier keys on this,
        // and `as? Int` alone would silently drop a JSON float and fall back to the
        // positional mapping.
        let minutes = intValue(dict["window_minutes"])

        var resetAt: Date?
        if let delta = resetsVal {
            // New semantics: delta is relative to capturedAt when present
            let base = capturedAt ?? created
            resetAt = base.addingTimeInterval(delta)
        }

        // New format uses absolute epoch under various keys (resets_at / reset_at / resetsAt)
        if resetAt == nil {
            let absoluteKeys = [
                "resets_at",
                "reset_at",
                "resetsAt",
                "resetAt",
                "resets_at_ms",
                "reset_at_ms"
            ]
            for key in absoluteKeys {
                guard let value = dict[key] else { continue }
                if key.hasSuffix("_ms") {
                    if let num = value as? Double {
                        resetAt = Date(timeIntervalSince1970: normalizeEpochSeconds(num))
                        break
                    }
                    if let num = value as? Int {
                        resetAt = Date(timeIntervalSince1970: normalizeEpochSeconds(Double(num)))
                        break
                    }
                    if let num = value as? NSNumber {
                        resetAt = Date(timeIntervalSince1970: normalizeEpochSeconds(num.doubleValue))
                        break
                    }
                    if let s = value as? String, let num = Double(s) {
                        resetAt = Date(timeIntervalSince1970: normalizeEpochSeconds(num))
                        break
                    }
                } else if let date = decodeFlexibleDate(value) {
                    resetAt = date
                    break
                }
            }
        }

        return RateLimitWindowInfo(remainingPercent: remaining, resetAt: resetAt, windowMinutes: minutes)
    }

    private func tailLines(url: URL, maxBytes: Int) -> [String]? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let toRead = min(maxBytes, max(0, fileSize))
        let startOffset = UInt64(max(0, fileSize - toRead))
        do { try fh.seek(toOffset: startOffset) } catch { return nil }
        let data = (try? fh.readToEnd()) ?? Data()
        guard !data.isEmpty else { return [] }
        var text = String(decoding: data, as: UTF8.self)
        if !text.hasSuffix("\n") { if let lastNL = text.lastIndex(of: "\n") { text = String(text[..<lastNL]) } }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map { String($0) }
    }

    private func stripANSI(_ s: String) -> String {
        var result = s
        // Remove CSI escape sequences: ESC [ ... final byte in @-~
        if let re = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]", options: []) {
            result = re.stringByReplacingMatches(in: result, options: [], range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "")
        }
        // Remove OSC sequences ending with BEL: ESC ] ... BEL
        if let re2 = try? NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}]*\u{0007}", options: []) {
            result = re2.stringByReplacingMatches(in: result, options: [], range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "")
        }
        return result
    }

    private func terminalPATHCached() -> String? {
        if !hasResolvedTerminalPATH {
            cachedTerminalPATH = Self.resolveTerminalPATHFromLoginShell()
            hasResolvedTerminalPATH = true
        }
        return cachedTerminalPATH
    }

    private func resolveTmuxPathCached() -> String? {
        if !hasResolvedTmuxPath {
            cachedTmuxPath = Self.resolveTmuxPathFromLoginShell()
            hasResolvedTmuxPath = true
        }
        return cachedTmuxPath
    }

    private static func resolveTerminalPATHFromLoginShell() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-lic", "echo -n \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitForExit()
        guard p.terminationStatus == 0 else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        // Strip OSC escapes injected by terminal shell integrations.
        let raw = String(data: data, encoding: .utf8)?
            .replacingOccurrences(of: "\u{1b}\\][^\u{07}]*\u{07}", with: "", options: .regularExpression)
        let path = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path?.isEmpty == false) ? path : nil
    }

    // Resolve tmux path via the user's login shell so GUI-launched app can find Homebrew installs.
    private static func resolveTmuxPathFromLoginShell() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-lic", "command -v tmux || true"]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitForExit()
        var s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        // Strip OSC escapes injected by terminal shell integrations.
        s = s.replacingOccurrences(of: "\u{1b}\\][^\u{07}]*\u{07}", with: "", options: .regularExpression)
        let path = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
