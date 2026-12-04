import Foundation

/// A bounded, cached tail read for each thread owned by the desktop backend.
/// File handles outlive the visible conversation. Only an unfinished turn is
/// evidence of desktop activity; idle/unknown threads must not become presences.
struct CodexDesktopTurnStateReader {
    private struct Entry {
        let pid: Int
        let fileID: UInt64
        let size: UInt64
        let modified: Date
        let state: CodexLiveState?
    }
    private var entries: [String: Entry] = [:]

    mutating func retain(paths: Set<String>) {
        entries = entries.filter { paths.contains($0.key) }
    }

    mutating func state(path: String, pid: Int) -> CodexLiveState? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let fileID = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
              let modified = attrs[.modificationDate] as? Date else {
            entries.removeValue(forKey: path)
            return nil
        }
        let previous = entries[path]
        let sameFile = previous?.pid == pid && previous?.fileID == fileID
        if sameFile, previous?.size == size, previous?.modified == modified {
            return previous?.state
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let maxBytes: UInt64 = 1024 * 1024
        let offset = size > maxBytes ? size - maxBytes : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: Int(maxBytes)) else { return nil }
        let detected = Self.classifyTail(data, startsAtLineBoundary: offset == 0)
        // Large tool output can push the last lifecycle event out of the tail.
        // Preserve a known state only for an append to the same live file.
        let state = detected ?? (sameFile && size > (previous?.size ?? size) ? previous?.state : nil)
        entries[path] = Entry(pid: pid, fileID: fileID, size: size, modified: modified, state: state)
        return state
    }

    static func classifyTail(_ data: Data, startsAtLineBoundary: Bool = true) -> CodexLiveState? {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if !startsAtLineBoundary, !lines.isEmpty { lines.removeFirst() }
        // The final component is either empty or an incomplete JSONL write.
        if !lines.isEmpty { lines.removeLast() }
        for line in lines.reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            switch type {
            case "task_complete", "turn_aborted": return .openIdle
            case "task_started": return .activeWorking
            case "item_completed":
                // Desktop rollouts include turn IDs on progress events even
                // when the start event is outside the bounded tail window.
                if let id = payload["turn_id"] as? String, !id.isEmpty { return .activeWorking }
            default: break
            }
        }
        return nil
    }
}

/// Sendable environment pushed into the engine by the `@MainActor` facade.
/// Mirrors the inputs `refreshOnce`/`pollIntervalSeconds` read from
/// `CodexActiveSessionsModel` instance state (visibility sets collapsed to a
/// bool, `@AppStorage`-backed fields, and the app-active flag). The engine has
/// no other window into main-actor state — everything it needs crosses here.
struct PresenceEnvironment: Sendable, Equatable {
    var enabled: Bool = true
    var registryRootOverride: String = ""
    var hudOpen: Bool = false
    var hudPinned: Bool = false
    var appIsActive: Bool = true
    var hasVisibleConsumer: Bool = false
    var hasVisibleCockpitConsumer: Bool = false
    var hasVisibleCockpitWindow: Bool = false
    var lastCockpitVisibleAt: Date? = nil
    var deferExpensiveProbesUntil: Date? = nil

    var isCockpitVisible: Bool { hasVisibleCockpitWindow && hudOpen }
    var isPinnedCockpitVisible: Bool { hasVisibleCockpitConsumer && hudOpen && hudPinned }
}

/// Injectable seam over `Process`-based probe execution so engine tests can
/// supply canned output instead of forking real subprocesses. The default
/// implementation is the real fork/exec path (ported byte-for-byte from
/// `CodexActiveSessionsModel.runManagedCommand`).
protocol ProbeRunner: Sendable {
    /// Run `executable` with `arguments`, returning captured stdout or `nil`
    /// on failure/timeout/cancellation. `kind` is used only for the in-flight
    /// bookkeeping key (one in-flight command per kind, matching today's
    /// cancel-on-replace behavior).
    func run(kind: PresenceEngine.ManagedProbeKind,
             executable: URL,
             arguments: [String],
             timeout: TimeInterval,
             shouldStart: @escaping @Sendable () -> Bool) async -> Data?

    /// Cancel any in-flight command of this kind (best-effort SIGTERM then SIGKILL).
    func cancel(kind: PresenceEngine.ManagedProbeKind) async

    /// Cancel every in-flight command, regardless of kind.
    func cancelAll() async
}

private final class RefreshCycleGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func cancel() {
        lock.lock()
        active = false
        lock.unlock()
    }
}

private final class ProbeStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var deferred = false

    func shouldStart(scrollSignal: TranscriptScrollSignal,
                     cycleGate: RefreshCycleGate) -> Bool {
        guard cycleGate.isActive else { return false }
        let allowed = !scrollSignal.isScrolling
        if !allowed {
            lock.lock()
            deferred = true
            lock.unlock()
        }
        return allowed
    }

    var wasDeferred: Bool {
        lock.lock()
        defer { lock.unlock() }
        return deferred
    }
}

/// Injectable seam over the *filesystem* roots presence discovery reads —
/// the counterpart to what `ProbeRunner` does for subprocess probes.
///
/// `ProbeRunner` alone is not enough to make a refresh cycle hermetic: the
/// presence-discovery paths in `performRefreshDiscovery` never touch it and
/// read real user directories instead — the registry JSON scan
/// (`CodexActiveSessionsModel.loadPresences` over `registryRoots()`), the
/// Claude runway synthesizer (`ClaudeRunwayPresenceSynthesizer.presences` over
/// `claudeSessionScanRoots()`), and that synthesizer's own sidecar lookup
/// (`ClaudeDesktopSessionTitles` over `claudeDesktopTitlesRoots()`, which both
/// retitles and — via `isArchived` — silently DROPS identities). All feed the
/// cycle's presence list, so a test could fake every subprocess and still pick
/// up whatever `~/.codex/active`, `~/.claude/projects`, and
/// `~/Library/Application Support/Claude` happen to hold on the machine running
/// the suite. This seam closes that gap for presence discovery.
///
/// Not covered: the Cockpit-gated subagent-badge read
/// (`runtimeCodexSubagentCountsByPresenceKey` -> `codexRuntimeRoots()`, which
/// reaches real `~/.codex`). It is unreachable from every current test because
/// they all leave `hudOpen`/`hasVisibleCockpitWindow` false — but a future
/// cockpit-visible test asserting `badgeVersion` WILL read the developer's
/// runtime DB. Extend this seam before writing one.
///
/// The default implementation (`DefaultPresenceRootsResolver`) is the real
/// resolution logic — `@AppStorage`/`UserDefaults` overrides, `CODEX_HOME`,
/// then the home-directory fallbacks — moved here verbatim, so production
/// behavior is unchanged.
protocol PresenceRootsResolving: Sendable {
    /// Codex presence-registry directories (`~/.codex/active` and friends).
    /// `registryRootOverride` is the engine's `PresenceEnvironment` value.
    func registryRoots(registryRootOverride: String) -> [URL]
    /// Codex session-log roots. Used as a path-prefix allow-list when deciding
    /// whether a file `lsof` reports is a session log (see
    /// `CodexActiveSessionsModel.matchesSessionLogPath`), so these need not exist.
    func codexSessionsRoots() -> [URL]
    func claudeSessionsRoots() -> [URL]
    /// Roots the Claude runway synthesizer scans for recently-active desktop
    /// sessions. Returning `[]` disables runway synthesis entirely.
    func claudeSessionScanRoots() -> [URL]
    /// Claude Desktop sidecar roots the runway synthesizer consults for session
    /// titles and the `isArchived` flag. Returning `[]` yields no records, so
    /// no identity is retitled or dropped.
    func claudeDesktopTitlesRoots() -> [URL]
    func opencodeSessionsRoots() -> [URL]
    /// Antigravity terminal discovery expects the CLI brain first, then other roots.
    func antigravitySessionsRoots() -> [URL]
}

/// Off-main-actor presence engine. Owns the poll loop, interval policy,
/// registry reads, probe launches (process fork/exec), merge/dedup,
/// classification (including the osascript batch probe), the publish
/// decision (signature diff + suppression heuristics + version bumps), and
/// the Cockpit-gated SQLite subagent-badge read.
///
/// All *pure* computation (merge, classify, signature diffing, cadence
/// arithmetic, parsers) is intentionally left in place as `nonisolated
/// static` members on `CodexActiveSessionsModel` — those are covered by
/// ~55 existing `CodexActiveSessionsRegistryTests` call sites by exact
/// qualified name and MUST NOT move. `nonisolated static` members are
/// callable from any isolation domain, so the engine calls them directly
/// with zero duplication. What moves here is the *stateful orchestration*:
/// the mutable caches, generation counters, in-flight probe bookkeeping,
/// and the poll loop that used to live as main-actor instance state.
actor PresenceEngine {
    enum ManagedProbeKind: String, Hashable, Sendable {
        case processDiscovery
        case iTermInventory
        case iTermBatchProbe
    }

    // MARK: - Public stream

    /// One element per publish-decision-yes, exactly matching the pre-extraction
    /// conditions (`refreshPublish`'s membership/metadata/live-state change
    /// check, minus whatever the cadence diet additionally throttles).
    struct Emission: Sendable {
        let snapshot: PresenceSnapshot
        let isMembershipChange: Bool
    }

    private var continuation: AsyncStream<Emission>.Continuation?
    nonisolated let stream: AsyncStream<Emission>

    // MARK: - Injected dependencies

    private let probeRunner: ProbeRunner

    /// Filesystem-roots seam. See `PresenceRootsResolving` — this is what keeps
    /// the registry read and the Claude runway scan out of the real home
    /// directory when a test injects its own roots.
    private let rootsResolver: PresenceRootsResolving
    private let scrollSignal: TranscriptScrollSignal

    /// Wall-clock seam used ONLY by the cadence-diet throttle
    /// (`emitFreshnessOnlyIfDue`/`emit`). Everything else in the engine
    /// (`refreshOnce`'s `now`, `deferExpensiveProbesForSelectionOpen`) still
    /// calls `Date()` directly — this narrow seam exists solely so
    /// `PresenceEngineTests` can drive the throttle deterministically without
    /// sleeping in real time. Defaults to the real clock in production.
    private let now: () -> Date

    // MARK: - Environment (pushed in from the facade)

    private var environment = PresenceEnvironment()

    // MARK: - Cadence diet (new behavior — the only intended behavior change)

    /// Freshness-only (non-membership) emissions are throttled to this minimum
    /// spacing while the app is inactive. Membership/badge changes always emit
    /// immediately regardless of this gate.
    static let inactiveFreshnessMinInterval: TimeInterval = 10
    private var lastFreshnessOnlyEmitAt: Date? = nil

    // MARK: - Poll loop

    private var pollTask: Task<Void, Never>? = nil
    private var refreshTask: Task<Void, Never>? = nil
    private var deferredScrollRefreshTask: Task<Void, Never>? = nil
    private var refreshCycleOwner: UUID?
    private var refreshQueued: Bool = false

    // MARK: - Generation bookkeeping (ported from CodexActiveSessionsModel)

    private var refreshGeneration: UInt64 = 0
    private var activeRefreshGeneration: UInt64 = 0
    private var activeProbeCycle: (generation: UInt64, gate: RefreshCycleGate)?

    // MARK: - Latest published snapshot (used for signature diffing + lookups)

    private var latestSnapshot: PresenceSnapshot = .empty
    private var lastPublishedPresenceSignatures: [String: String] = [:]
    private var lastPublishedRuntimeSubagentCountsByPresenceKey: [String: Int] = [:]

    // MARK: - Per-cycle caches (ported 1:1 from CodexActiveSessionsModel private state)

    private var cachedProcessPresences: [CodexActivePresence] = []
    private var codexDesktopTurnStates = CodexDesktopTurnStateReader()
    private var cachedITermPresences: [CodexActivePresence] = []
    private var cachedITermTabTitleByTTY: [String: String] = [:]
    private var cachedITermTabTitleBySessionGuid: [String: String] = [:]
    private var lastProcessProbeAt: Date? = nil
    private var lastITermProbeAt: Date? = nil
    private var resumeProbeBudgetIndex: Int? = nil
    private var itermProbeRoundRobinCursor: Int = 0
    private var probeCadenceGeneration: UInt64 = 0
    private var forceFullProbeNextRefresh: Bool = false
    private var manualRefreshRequestGeneration: UInt64 = 0
    private var consecutiveStableCycles: Int = 0
    private var consecutiveEmptySuppressedCycles: Int = 0

    // MARK: - Debug metrics (parity with CodexActiveSessionsModel's #if DEBUG DebugMetrics)

#if DEBUG
    struct DebugPerformanceSnapshot: Sendable {
        let refreshGeneration: UInt64
        let staleRefreshResultsDropped: UInt64
    }
    private var staleRefreshResultsDropped: UInt64 = 0
#endif

    init(probeRunner: ProbeRunner = RealProbeRunner(),
         rootsResolver: PresenceRootsResolving = DefaultPresenceRootsResolver(),
         scrollSignal: TranscriptScrollSignal = .shared,
         now: @escaping () -> Date = Date.init) {
        self.probeRunner = probeRunner
        self.rootsResolver = rootsResolver
        self.scrollSignal = scrollSignal
        self.now = now
        var continuation: AsyncStream<Emission>.Continuation!
        // Only the latest snapshot matters to a consumer that's behind: each
        // `PresenceSnapshot` carries FULL state (not a delta), so coalescing
        // to the newest element is lossless — a busy main actor should apply
        // one fresh snapshot, not replay a backlog of redundant body re-evals.
        self.stream = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { cont in
            continuation = cont
        }
        self.continuation = continuation
    }

    deinit {
        pollTask?.cancel()
        refreshTask?.cancel()
        deferredScrollRefreshTask?.cancel()
        continuation?.finish()
    }

    // MARK: - Environment / control surface (facade forwards here)

    /// Push updated environment inputs. Mirrors what the facade's visibility
    /// setters / `setAppActive` / `@AppStorage` `didSet`s used to do directly.
    /// Returns quickly; scheduling decisions (ramp/backoff resets, refreshSoon)
    /// happen the same way `setAppActive`/`setUnifiedConsumerVisible` etc. did.
    func updateEnvironment(_ next: PresenceEnvironment, refreshSoon triggerRefreshSoon: Bool) {
        let previous = environment
        // `deferExpensiveProbesUntil` is engine-owned (set only by
        // `deferExpensiveProbesForSelectionOpen`) — the facade always pushes
        // `nil` for this field since it has no view onto engine-internal
        // timers, so preserve the engine's own value across every push
        // rather than letting each visibility/AppStorage change clobber an
        // in-flight defer window. This mirrors the pre-extraction facade,
        // where `deferExpensiveProbesUntil` was independent instance state
        // never touched by the visibility setters.
        var merged = next
        merged.deferExpensiveProbesUntil = environment.deferExpensiveProbesUntil
        environment = merged

        guard !AppRuntime.isRunningTests else { return }
        applyEnvironmentScheduling(previous: previous, next: next, refreshSoon: triggerRefreshSoon)
    }

    /// Start/stop/backoff/ramp/refreshSoon side effects for an environment
    /// transition. Split out of `updateEnvironment` so its scheduling parity
    /// can be exercised under XCTest (via `debugApplyEnvironmentScheduling`)
    /// without the `AppRuntime.isRunningTests` early-return that keeps the
    /// production start/stop machinery quiet during test runs.
    private func applyEnvironmentScheduling(previous: PresenceEnvironment,
                                            next: PresenceEnvironment,
                                            refreshSoon triggerRefreshSoon: Bool) {
        if next.enabled, !previous.enabled {
            startPollingIfNeeded()
        } else if !next.enabled, previous.enabled {
            stopPolling(clear: true)
        }

        let hadVisibleConsumer = previous.hasVisibleConsumer
        let hasVisibleConsumerNow = next.hasVisibleConsumer
        let appBecameActive = next.appIsActive && !previous.appIsActive
        let hadVisibleCockpitWindow = previous.hasVisibleCockpitWindow
        let hasVisibleCockpitWindowNow = next.hasVisibleCockpitWindow
        let cockpitWindowBecameVisible = !hadVisibleCockpitWindow && hasVisibleCockpitWindowNow

        if hasVisibleConsumerNow != hadVisibleConsumer || previous.appIsActive != next.appIsActive {
            resetStablePollBackoff()
        }
        // Arming parity with v4.0's per-setter `armForegroundProbeRamp()` calls
        // (`armForegroundProbeRamp` itself still gates on `hasVisibleConsumer`,
        // so each edge below is the same guard v4.0 applied at the call site):
        //   - consumer became visible while active (setUnifiedConsumerVisible /
        //     setCockpitConsumerVisible),
        //   - app became active (setAppActive — v4.0 armed unconditionally on
        //     `active`; the internal `hasVisibleConsumer` guard is what makes
        //     it a no-op when nothing is visible),
        //   - cockpit window became visible while active (setCockpitWindowVisible —
        //     `!hadVisibleCockpitWindow && hasVisibleCockpitWindow && appIsActive`).
        if (!hadVisibleConsumer && hasVisibleConsumerNow && next.appIsActive)
            || appBecameActive
            || (cockpitWindowBecameVisible && next.appIsActive) {
            armForegroundProbeRamp()
        }

        if triggerRefreshSoon {
            refreshSoon()
        }
    }

    /// Manual refresh: bypass probe throttling caches, cancel in-flight probes,
    /// and run a fresh cycle immediately. Identical semantics to the
    /// pre-extraction `refreshNow()`.
    func refreshNow() async {
        guard !AppRuntime.isRunningTests else { return }
        await performRefreshNow()
    }

    private func performRefreshNow() async {
        lastProcessProbeAt = nil
        cachedProcessPresences = []
        lastITermProbeAt = nil
        cachedITermPresences = []
        cachedITermTabTitleByTTY = [:]
        cachedITermTabTitleBySessionGuid = [:]
        environment.deferExpensiveProbesUntil = nil
        forceFullProbeNextRefresh = true
        manualRefreshRequestGeneration &+= 1
        consecutiveEmptySuppressedCycles = 0
        resetStablePollBackoff()
        armForegroundProbeRamp()
        // Supersede the active poll before cancellation can resume it with nil
        // output and let it advance to later probe stages.
        invalidateRefreshGeneration()
        refreshCycleOwner = nil
        refreshQueued = false
        refreshTask?.cancel()
        await probeRunner.cancelAll()
        refreshTask = Task { [weak self] in
            await self?.refreshOnce()
        }
    }

    func deferExpensiveProbesForSelectionOpen(duration: TimeInterval = 2.5) {
        guard !AppRuntime.isRunningTests else { return }
        environment.deferExpensiveProbesUntil = Date().addingTimeInterval(duration)
    }

    func start() {
        startPollingIfNeeded()
    }

    func stop(clear: Bool) {
        stopPolling(clear: clear)
    }

    // MARK: - Sync-ish accessors for facade/tests

    func currentSnapshot() -> PresenceSnapshot {
        latestSnapshot
    }

#if DEBUG
    func debugPerformanceSnapshot() -> DebugPerformanceSnapshot {
        DebugPerformanceSnapshot(
            refreshGeneration: activeRefreshGeneration,
            staleRefreshResultsDropped: staleRefreshResultsDropped
        )
    }

    /// Test/debug hook mirroring `CodexActiveSessionsModel.debugRunManagedCommand` —
    /// exercises the exact probe-launch + generation-guard + cancel-on-replace path.
    func debugRunManagedCommand(kind: ManagedProbeKind = .processDiscovery,
                                executable: URL,
                                arguments: [String],
                                timeout: TimeInterval,
                                generation: UInt64? = nil) async -> Data? {
        await runManagedCommand(
            kind: kind,
            generation: generation ?? activeRefreshGeneration,
            executable: executable,
            arguments: arguments,
            timeout: timeout
        )
    }

    /// Test-only: sets the environment directly, bypassing the
    /// `AppRuntime.isRunningTests` side-effect gate in `updateEnvironment`
    /// (which exists to keep production start/stop/refresh scheduling quiet
    /// under XCTest). `PresenceEngineTests` needs the gate OFF so it can drive
    /// `debugRefreshOnce()` cycles directly against injected environments.
    func debugSetEnvironment(_ next: PresenceEnvironment) {
        environment = next
    }

    /// Test-only: runs exactly one refresh cycle synchronously (awaited),
    /// exercising the full discovery -> merge -> classify -> publish-decision
    /// pipeline against whatever `ProbeRunner` was injected at init.
    @discardableResult
    func debugRefreshOnce() async -> PresenceSnapshot {
        await refreshOnce()
        return latestSnapshot
    }

    /// Test-only: bypasses the `AppRuntime.isRunningTests` gate on
    /// `refreshNow()` so `PresenceEngineTests` can exercise the exact
    /// cancel-inflight-probes + cache-reset semantics that the gate exists
    /// to keep quiet under production XCTest runs.
    func debugRefreshNow() async {
        await performRefreshNow()
    }

    func debugSetForceFullProbeNextRefresh(_ value: Bool) {
        forceFullProbeNextRefresh = value
    }

    func debugForceFullProbeNextRefresh() -> Bool {
        forceFullProbeNextRefresh
    }

    /// Test-only: runs the environment scheduling side effects (start/stop,
    /// backoff reset, foreground-probe-ramp arming, refreshSoon) for a
    /// `previous -> next` transition, bypassing the `AppRuntime.isRunningTests`
    /// early-return in `updateEnvironment`. Sets `environment = next` first so
    /// downstream reads (e.g. `armForegroundProbeRamp`'s `hasVisibleConsumer`
    /// gate) see the post-transition state, matching production ordering.
    func debugApplyEnvironmentScheduling(previous: PresenceEnvironment, next: PresenceEnvironment) {
        environment = next
        applyEnvironmentScheduling(previous: previous, next: next, refreshSoon: false)
    }

    /// Test-only: whether the foreground probe ramp is currently armed
    /// (`resumeProbeBudgetIndex == 0`, the value `armForegroundProbeRamp` sets).
    func debugIsForegroundProbeRampArmed() -> Bool {
        resumeProbeBudgetIndex == 0
    }

    /// Test-only: exercises `startPollingIfNeeded`'s `environment.enabled`
    /// gate + `pollTask == nil` dedupe without the `AppRuntime.isRunningTests`
    /// early-return that keeps the real poll loop from spinning during XCTest.
    /// The spawned poll task's body still short-circuits at `refreshOnce`'s own
    /// `environment.enabled` guard, so no probes run — the observable effect is
    /// solely whether a `pollTask` was created (`debugPollTaskIsRunning`).
    func debugStartPollingIfNeeded() {
        guard environment.enabled else { return }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshOnce()
                let interval = await self.pollIntervalSeconds()
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    /// Test-only: whether a poll loop task is currently live.
    func debugPollTaskIsRunning() -> Bool {
        pollTask != nil
    }
#endif

    // MARK: - Polling (ported from CodexActiveSessionsModel.startPollingIfNeeded/stopPolling)

    private func startPollingIfNeeded() {
        guard !AppRuntime.isRunningTests else { return }
        guard environment.enabled else { return }
        guard pollTask == nil else { return }

        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.refreshOnce()
                let interval = await self.pollIntervalSeconds()
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    private func stopPolling(clear: Bool) {
        pollTask?.cancel()
        pollTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        deferredScrollRefreshTask?.cancel()
        deferredScrollRefreshTask = nil
        invalidateRefreshGeneration()
        refreshCycleOwner = nil
        Task { await probeRunner.cancelAll() }
        refreshQueued = false
        resetStablePollBackoff()
        if clear {
            cachedProcessPresences = []
            cachedITermPresences = []
            cachedITermTabTitleByTTY = [:]
            cachedITermTabTitleBySessionGuid = [:]
            lastProcessProbeAt = nil
            lastITermProbeAt = nil
            lastPublishedPresenceSignatures = [:]
            lastPublishedRuntimeSubagentCountsByPresenceKey = [:]
            resumeProbeBudgetIndex = nil
            itermProbeRoundRobinCursor = 0
            forceFullProbeNextRefresh = false
            let cleared = PresenceSnapshot(
                presences: [],
                bySessionID: [:],
                byLogPath: [:],
                liveStateByPresenceKey: [:],
                idleReasonByPresenceKey: [:],
                lastActivityByPresenceKey: [:],
                runtimeSubagentCountsByPresenceKey: [:],
                membershipVersion: latestSnapshot.membershipVersion &+ 1,
                badgeVersion: latestSnapshot.badgeVersion
            )
            latestSnapshot = cleared
            emit(cleared, isMembershipChange: true)
        }
    }

    private func refreshSoon() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.refreshOnce()
        }
    }

    /// Coalesce every activation, poll, and manual refresh rejected during a
    /// transcript scroll into one retry after the quiet window. Manual refresh
    /// intent is preserved by `forceFullProbeNextRefresh`, which is cleared only
    /// after a completed cycle rather than when this retry is scheduled.
    private func scheduleRefreshAfterScroll() {
        guard deferredScrollRefreshTask == nil else { return }
        let scrollSignal = scrollSignal
        deferredScrollRefreshTask = Task { [weak self] in
            await scrollSignal.waitUntilQuiet()
            guard !Task.isCancelled else { return }
            await self?.runDeferredScrollRefresh()
        }
    }

    private func runDeferredScrollRefresh() async {
        // Clear before entering `refreshOnce`: if scrolling resumed in the
        // handoff window, that call must be able to schedule the next retry.
        deferredScrollRefreshTask = nil
        await refreshOnce()
    }

    private func pauseRefreshForActiveScroll() -> Bool {
        guard scrollSignal.isScrolling else { return false }
        scheduleRefreshAfterScroll()
        return true
    }

    private func pollIntervalSeconds() -> TimeInterval {
        let baseInterval = CodexActiveSessionsModel.effectivePollIntervalSeconds(
            appIsActive: environment.appIsActive,
            hasVisibleConsumer: environment.hasVisibleConsumer,
            isCockpitVisible: environment.isCockpitVisible,
            isPinnedCockpitVisible: environment.isPinnedCockpitVisible
        )
        return CodexActiveSessionsModel.effectiveStableBackoffPollInterval(
            baseInterval: baseInterval,
            consecutiveStableCycles: consecutiveStableCycles,
            appIsActive: environment.appIsActive,
            isCockpitVisible: environment.isCockpitVisible,
            isPinnedCockpitVisible: environment.isPinnedCockpitVisible
        )
    }

    private func armForegroundProbeRamp() {
        guard environment.hasVisibleConsumer else { return }
        probeCadenceGeneration &+= 1
        resumeProbeBudgetIndex = 0
        resetStablePollBackoff()
    }

    private func resetStablePollBackoff() {
        consecutiveStableCycles = 0
    }

    // MARK: - Generation guard (ported from CodexActiveSessionsModel)

    private func beginRefreshGeneration() -> UInt64 {
        activeProbeCycle?.gate.cancel()
        refreshGeneration &+= 1
        activeRefreshGeneration = refreshGeneration
        activeProbeCycle = (activeRefreshGeneration, RefreshCycleGate())
        return activeRefreshGeneration
    }

    private func invalidateRefreshGeneration() {
        activeProbeCycle?.gate.cancel()
        activeProbeCycle = nil
        refreshGeneration &+= 1
        activeRefreshGeneration = refreshGeneration
    }

    private func isCurrentRefreshGeneration(_ generation: UInt64) -> Bool {
        generation == activeRefreshGeneration
    }

    private func markStaleRefreshDrop() {
#if DEBUG
        staleRefreshResultsDropped &+= 1
#endif
    }

    // MARK: - Probe launches (ported from runManagedCommand)

    private func runManagedCommand(kind: ManagedProbeKind,
                                   generation: UInt64,
                                   executable: URL,
                                   arguments: [String],
                                   timeout: TimeInterval) async -> Data? {
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        let cycleGate: RefreshCycleGate
        if let activeProbeCycle, activeProbeCycle.generation == generation {
            cycleGate = activeProbeCycle.gate
        } else {
            cycleGate = RefreshCycleGate()
            activeProbeCycle = (generation, cycleGate)
        }
        guard cycleGate.isActive else {
            markStaleRefreshDrop()
            return nil
        }
        let scrollSignal = scrollSignal
        let startGate = ProbeStartGate()
        let data = await probeRunner.run(
            kind: kind,
            executable: executable,
            arguments: arguments,
            timeout: timeout,
            shouldStart: {
                startGate.shouldStart(scrollSignal: scrollSignal, cycleGate: cycleGate)
            }
        )
        if startGate.wasDeferred {
            guard isCurrentRefreshGeneration(generation) else {
                markStaleRefreshDrop()
                return nil
            }
            // The signal may already be quiet by the time this actor resumes.
            // Invalidate the current cycle explicitly so a refused fork/exec
            // can never be mistaken for an ordinary command failure.
            invalidateRefreshGeneration()
            scheduleRefreshAfterScroll()
            return nil
        }
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        return data
    }

    // MARK: - Registry root discovery (ported from CodexActiveSessionsModel)

    // Each of these forwards to the injected `PresenceRootsResolving`. The real
    // resolution logic lives in `DefaultPresenceRootsResolver` at the bottom of
    // this file; keeping thin wrappers here leaves `refreshOnce`'s call sites
    // and their ordering untouched.

    private func registryRoots() -> [URL] {
        rootsResolver.registryRoots(registryRootOverride: environment.registryRootOverride)
    }

    private func codexSessionsRoots() -> [URL] {
        rootsResolver.codexSessionsRoots()
    }

    private func claudeSessionsRoots() -> [URL] {
        rootsResolver.claudeSessionsRoots()
    }

    private func claudeSessionScanRoots() -> [URL] {
        rootsResolver.claudeSessionScanRoots()
    }

    private func claudeDesktopTitlesRoots() -> [URL] {
        rootsResolver.claudeDesktopTitlesRoots()
    }

    private func opencodeSessionsRoots() -> [URL] {
        rootsResolver.opencodeSessionsRoots()
    }

    private func antigravitySessionsRoots() -> [URL] {
        rootsResolver.antigravitySessionsRoots()
    }

    // `fileprivate nonisolated` so `DefaultPresenceRootsResolver` (same file,
    // outside this actor's isolation domain) can reuse them unchanged.
    fileprivate nonisolated static func dedupRoots(_ candidates: [URL]) -> [URL] {
        var out: [URL] = []
        var seen: Set<String> = []
        for u in candidates {
            let key = u.standardizedFileURL.path
            if seen.insert(key).inserted { out.append(u) }
        }
        return out
    }

    fileprivate nonisolated static func parsePath(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
    }

    // MARK: - The refresh cycle (ported from CodexActiveSessionsModel.refreshOnce)

    private func refreshOnce() async {
        guard environment.enabled else { return }
        guard !pauseRefreshForActiveScroll() else { return }
        if refreshCycleOwner != nil {
            refreshQueued = true
            return
        }
        let cycleOwner = UUID()
        refreshCycleOwner = cycleOwner
        let generation = beginRefreshGeneration()
        let manualRefreshGenerationAtStart = manualRefreshRequestGeneration
        defer {
            if refreshCycleOwner == cycleOwner {
                refreshCycleOwner = nil
                if activeProbeCycle?.generation == generation {
                    activeProbeCycle?.gate.cancel()
                    activeProbeCycle = nil
                }
                if refreshQueued {
                    refreshQueued = false
                    refreshTask?.cancel()
                    refreshTask = Task { [weak self] in
                        await self?.refreshOnce()
                    }
                }
            }
        }

        let now = Date()
        let ttl = CodexActiveSessionsModel.defaultStaleTTL
        let rootPaths = registryRoots().map(\.path)
        let codexSessionRoots = codexSessionsRoots().map(\.path)
        let claudeSessionRoots = claudeSessionsRoots().map(\.path)
        let claudeSessionScanRoots = claudeSessionScanRoots().map(\.path)
        let claudeDiscoveryRoots = Self.dedupRoots((claudeSessionRoots + claudeSessionScanRoots).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }).map(\.path)
        let antigravitySessionRoots = antigravitySessionsRoots().map(\.path)
        let opencodeSessionRoots = opencodeSessionsRoots().map(\.path)

        let previousLogKeys = Set(latestSnapshot.byLogPath.keys)
        let previousSessionKeys = Set(latestSnapshot.bySessionID.keys)
        let previousLiveStates = latestSnapshot.liveStateByPresenceKey

        let hasVisibleConsumerSnapshot = environment.hasVisibleConsumer
        let appIsActiveSnapshot = environment.appIsActive
        let isCockpitVisibleSnapshot = environment.isCockpitVisible
        let isPinnedCockpitVisibleSnapshot = environment.isPinnedCockpitVisible
        let deferExpensiveProbesSnapshot = environment.deferExpensiveProbesUntil.map { now < $0 } ?? false

        let shouldUseITermSnapshot = CodexActiveSessionsModel.shouldProbeITermSessions(
            appIsActive: appIsActiveSnapshot,
            hasVisibleConsumer: hasVisibleConsumerSnapshot,
            isCockpitVisible: isCockpitVisibleSnapshot,
            isPinnedCockpitVisible: isPinnedCockpitVisibleSnapshot
        )
        let shouldProbeITermSnapshot: Bool = {
            guard !deferExpensiveProbesSnapshot else { return false }
            guard shouldUseITermSnapshot else { return false }
            let probeMinInterval = CodexActiveSessionsModel.itermProbeMinIntervalSeconds(
                appIsActive: appIsActiveSnapshot,
                isCockpitVisible: isCockpitVisibleSnapshot,
                isPinnedCockpitVisible: isPinnedCockpitVisibleSnapshot
            )
            guard let last = lastITermProbeAt else { return true }
            return now.timeIntervalSince(last) >= probeMinInterval
        }()

        guard let probeResult = await performRefreshDiscovery(
            generation: generation,
            now: now,
            ttl: ttl,
            rootPaths: rootPaths,
            codexSessionRoots: codexSessionRoots,
            claudeSessionRoots: claudeDiscoveryRoots,
            claudeRunwayRoots: claudeSessionScanRoots,
            antigravitySessionRoots: antigravitySessionRoots,
            opencodeSessionRoots: opencodeSessionRoots,
            hasVisibleConsumerSnapshot: hasVisibleConsumerSnapshot,
            appIsActiveSnapshot: appIsActiveSnapshot,
            isCockpitVisibleSnapshot: isCockpitVisibleSnapshot,
            isPinnedCockpitVisibleSnapshot: isPinnedCockpitVisibleSnapshot,
            deferExpensiveProbesSnapshot: deferExpensiveProbesSnapshot,
            shouldUseITermSnapshot: shouldUseITermSnapshot,
            shouldProbeITermSnapshot: shouldProbeITermSnapshot
        ) else {
            return
        }
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return
        }
        guard !pauseRefreshForActiveScroll() else { return }

        let latestProcessProbe = CodexActiveSessionsModel.filterSupportedPresences(
            probeResult.loaded.filter { $0.publisher == "agent-sessions-process" }
        )
        let discovered = CodexActiveSessionsModel.filterSupportedPresences(probeResult.loaded)
        codexDesktopTurnStates.retain(paths: Set(discovered.compactMap {
            $0.source == .codex && $0.kind == "desktop" ? $0.sessionLogPath : nil
        }))
        var completedDesktopKeys: Set<String> = []
        let loaded = CodexActiveSessionsModel.coalescePresencesByTTY(discovered.compactMap { presence in
            guard !pauseRefreshForActiveScroll() else { return nil }
            guard presence.source == .codex, presence.kind == "desktop" else { return presence }
            guard let path = presence.sessionLogPath, let pid = presence.pid else { return nil }
            let state = codexDesktopTurnStates.state(path: path, pid: pid)
            if state == .openIdle {
                completedDesktopKeys.insert(CodexActiveSessionsModel.presenceKey(for: presence))
            }
            // A writable rollout can stay open for hours after a task finishes.
            // It does not establish which conversation is visible in Codex App.
            guard state == .activeWorking else { return nil }
            var working = presence
            working.liveStateHint = .activeWorking
            return working
        })
        guard !pauseRefreshForActiveScroll() else { return }

        var nextCachedITermPresences = cachedITermPresences
        var nextCachedITermTabTitleByTTY = cachedITermTabTitleByTTY
        var nextCachedITermTabTitleBySessionGuid = cachedITermTabTitleBySessionGuid
        var nextLastITermProbeAt = lastITermProbeAt
        if probeResult.didProbeITerm {
            nextCachedITermPresences = probeResult.itermPresences
            nextLastITermProbeAt = now
            if !probeResult.itermTabTitleByTTY.isEmpty || !probeResult.itermTabTitleBySessionGuid.isEmpty {
                nextCachedITermTabTitleByTTY = probeResult.itermTabTitleByTTY
                nextCachedITermTabTitleBySessionGuid = probeResult.itermTabTitleBySessionGuid
            }
        } else if shouldUseITermSnapshot {
            nextCachedITermPresences = cachedITermPresences.filter { !$0.isStale(now: now, ttl: ttl) }
        }

        var nextCachedProcessPresences = cachedProcessPresences
        var nextLastProcessProbeAt = lastProcessProbeAt
        if probeResult.didProbeProcesses {
            nextCachedProcessPresences = latestProcessProbe
            nextLastProcessProbeAt = now
        } else {
            nextCachedProcessPresences = cachedProcessPresences.filter { !$0.isStale(now: now, ttl: ttl) }
        }

        var sessionMap: [String: CodexActivePresence] = [:]
        var logMap: [String: CodexActivePresence] = [:]
        var fallbackMap: [String: CodexActivePresence] = [:]
        for p in loaded {
            guard !pauseRefreshForActiveScroll() else { return }
            var keyed = false
            if let id = p.sessionId, !id.isEmpty {
                let key = CodexActiveSessionsModel.sessionLookupKey(source: p.source, sessionId: id)
                sessionMap[key] = CodexActiveSessionsModel.merge(sessionMap[key], p)
                keyed = true
            }
            if let log = p.sessionLogPath, !log.isEmpty {
                let norm = CodexActiveSessionsModel.normalizePath(log)
                let key = CodexActiveSessionsModel.logLookupKey(source: p.source, normalizedPath: norm)
                logMap[key] = CodexActiveSessionsModel.merge(logMap[key], p)
                keyed = true
            }
            if !keyed {
                let key = CodexActiveSessionsModel.presenceKey(for: p)
                if key != "unknown" {
                    fallbackMap[key] = CodexActiveSessionsModel.merge(fallbackMap[key], p)
                }
            }
        }

        var ui: [CodexActivePresence] = Array(logMap.values)
        for p in sessionMap.values {
            guard !pauseRefreshForActiveScroll() else { return }
            if let log = p.sessionLogPath, !log.isEmpty {
                let key = CodexActiveSessionsModel.logLookupKey(source: p.source, normalizedPath: CodexActiveSessionsModel.normalizePath(log))
                if logMap[key] != nil { continue }
            }
            ui.append(p)
        }
        let sortedFallbacks = Array(fallbackMap.values).sorted { a, b in
            (a.pid != nil ? 0 : 1) < (b.pid != nil ? 0 : 1)
        }
        ui = CodexActiveSessionsModel.reconcileFallbackPresences(sortedFallbacks, into: ui)
        let (effectiveTabTitleByTTY, effectiveTabTitleBySessionGuid) = CodexActiveSessionsModel.effectiveITermTitleMaps(
            didProbeITerm: probeResult.didProbeITerm,
            probeTitleByTTY: probeResult.itermTabTitleByTTY,
            probeTitleBySessionGuid: probeResult.itermTabTitleBySessionGuid,
            cachedTitleByTTY: nextCachedITermTabTitleByTTY,
            cachedTitleBySessionGuid: nextCachedITermTabTitleBySessionGuid
        )
        ui = CodexActiveSessionsModel.enrichPresencesWithITermTabTitles(
            ui,
            tabTitleByTTY: effectiveTabTitleByTTY,
            tabTitleBySessionGuid: effectiveTabTitleBySessionGuid
        )

        guard !pauseRefreshForActiveScroll() else { return }
        let itermProbePlan = plannedITermProbe(
            for: ui,
            previousLiveStates: previousLiveStates,
            hasVisibleConsumer: shouldProbeITermSnapshot,
            appIsActive: appIsActiveSnapshot,
            isCockpitVisible: isCockpitVisibleSnapshot,
            isPinnedCockpitVisible: isPinnedCockpitVisibleSnapshot
        )

        guard let classification = await classifyLiveStatesAsync(
            for: ui,
            generation: generation,
            now: now,
            probeITerm: shouldUseITermSnapshot,
            timeout: Self.processProbeTimeout,
            previousLiveStates: previousLiveStates,
            probedITermPresenceKeys: itermProbePlan.presenceKeys
        ) else { return }
        let nextLiveStates = classification.value.liveStates
        let rawIdleReasons = classification.value.idleReasons
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return
        }
        guard !pauseRefreshForActiveScroll() else { return }
        let nextLastActivityByPresenceKey = CodexActiveSessionsModel.lastActivityByPresenceKey(for: ui)

        let cockpitRecentlyVisible = environment.lastCockpitVisibleAt.map { now.timeIntervalSince($0) < 10 } ?? false
        let cockpitIsOrWasVisible = isCockpitVisibleSnapshot || isPinnedCockpitVisibleSnapshot || cockpitRecentlyVisible
        let baseSuppressEmptyPublish = CodexActiveSessionsModel.shouldSuppressTransientEmptyPublish(
            ui: ui,
            cockpitVisible: isCockpitVisibleSnapshot || isPinnedCockpitVisibleSnapshot,
            cockpitRecentlyVisible: cockpitRecentlyVisible,
            didProbeProcesses: probeResult.didProbeProcesses,
            didProbeITerm: probeResult.didProbeITerm,
            registryHadPresences: probeResult.registryHadPresences
        )
        let shouldSuppressRecentTransition = CodexActiveSessionsModel.shouldSuppressEmptyTransition(
            uiIsEmpty: ui.isEmpty,
            hadPreviouslyPublishedPresences: !lastPublishedPresenceSignatures.isEmpty,
            cockpitIsOrWasVisible: cockpitIsOrWasVisible,
            consecutiveSuppressedCycles: consecutiveEmptySuppressedCycles
        )
        // An explicit completion is not a transient discovery failure. In
        // particular, the cockpit must drop the last finished desktop task.
        let allPreviousPresencesCompleted = !latestSnapshot.presences.isEmpty
            && latestSnapshot.presences.allSatisfy {
                completedDesktopKeys.contains(CodexActiveSessionsModel.presenceKey(for: $0))
            }
        let shouldSuppressEmptyPublish = (baseSuppressEmptyPublish || shouldSuppressRecentTransition)
            && !allPreviousPresencesCompleted
        guard !pauseRefreshForActiveScroll() else { return }
        let nextConsecutiveEmptySuppressedCycles = shouldSuppressEmptyPublish && ui.isEmpty
            ? consecutiveEmptySuppressedCycles + 1
            : 0

        var nextSnapshot = latestSnapshot
        if !shouldSuppressEmptyPublish {
            nextSnapshot.bySessionID = sessionMap
            nextSnapshot.byLogPath = logMap
            nextSnapshot.liveStateByPresenceKey = nextLiveStates
            nextSnapshot.lastActivityByPresenceKey = nextLastActivityByPresenceKey

            var idleReasonByPresenceKey = nextSnapshot.idleReasonByPresenceKey
            let idleKeys = Set(rawIdleReasons.keys)
            for key in Array(idleReasonByPresenceKey.keys) where !idleKeys.contains(key) {
                idleReasonByPresenceKey.removeValue(forKey: key)
            }
            for (key, reason) in rawIdleReasons {
                idleReasonByPresenceKey[key] = reason
            }
            nextSnapshot.idleReasonByPresenceKey = idleReasonByPresenceKey
        }

        let nextLogKeys = Set(logMap.keys)
        let nextSessionKeys = Set(sessionMap.keys)
        let membershipChanged = (nextLogKeys != previousLogKeys) || (nextSessionKeys != previousSessionKeys)
        let liveStateChanged = nextLiveStates != previousLiveStates

        let nextSignatures = CodexActiveSessionsModel.stablePresenceSignatures(for: ui)
        let metadataChanged = nextSignatures != lastPublishedPresenceSignatures
        let stateChanged = CodexActiveSessionsModel.shouldResetStablePollBackoff(
            membershipChanged: membershipChanged,
            liveStateChanged: liveStateChanged,
            metadataChanged: metadataChanged
        )

        // `didPublishPresences` mirrors the pre-extraction publish condition
        // exactly (membership OR metadata OR live-state change). `isRealMembershipChange`
        // narrows that to true join/leave (the log/session key sets actually
        // differ) — this is the NEW distinction the cadence diet needs: a
        // live-state flip (activeWorking <-> openIdle) with no membership
        // change is "freshness-only" and may be throttled while the app is
        // inactive; a real join/leave (or badge change) never is.
        var didPublishPresences = false
        var publishedPresenceSignatures: [String: String]?
        if !shouldSuppressEmptyPublish, (membershipChanged || metadataChanged || liveStateChanged) {
            nextSnapshot.presences = ui.sorted(by: { ($0.lastSeenAt ?? .distantPast) > ($1.lastSeenAt ?? .distantPast) })
            publishedPresenceSignatures = nextSignatures
            nextSnapshot.membershipVersion &+= 1
            didPublishPresences = true
        }
        let isRealMembershipChange = membershipChanged

        var didPublishBadge = false
        var publishedRuntimeSubagentCountsByPresenceKey: [String: Int]?
        let shouldTrackRuntimeSubagentBadges = (isCockpitVisibleSnapshot || isPinnedCockpitVisibleSnapshot)
            && ui.contains(where: { $0.source == .codex })
        if shouldTrackRuntimeSubagentBadges {
            let nextRuntimeSubagentCountsByPresenceKey = CodexActiveSessionsModel.runtimeCodexSubagentCountsByPresenceKey(
                presences: ui,
                stateDBURL: nil
            )
            if nextRuntimeSubagentCountsByPresenceKey != lastPublishedRuntimeSubagentCountsByPresenceKey {
                publishedRuntimeSubagentCountsByPresenceKey = nextRuntimeSubagentCountsByPresenceKey
                nextSnapshot.runtimeSubagentCountsByPresenceKey = nextRuntimeSubagentCountsByPresenceKey
                nextSnapshot.badgeVersion &+= 1
                didPublishBadge = true
            }
        }

        guard !pauseRefreshForActiveScroll() else { return }
        guard manualRefreshRequestGeneration == manualRefreshGenerationAtStart else {
            // A newer manual request arrived while this cycle was suspended.
            // Never let the older result refill the cleared caches or consume
            // the full-probe request; the defer block schedules the queued run.
            refreshQueued = true
            return
        }
        cachedITermPresences = nextCachedITermPresences
        cachedITermTabTitleByTTY = nextCachedITermTabTitleByTTY
        cachedITermTabTitleBySessionGuid = nextCachedITermTabTitleBySessionGuid
        lastITermProbeAt = nextLastITermProbeAt
        cachedProcessPresences = nextCachedProcessPresences
        lastProcessProbeAt = nextLastProcessProbeAt
        consecutiveEmptySuppressedCycles = nextConsecutiveEmptySuppressedCycles
        if probeCadenceGeneration == itermProbePlan.cadenceGeneration {
            resumeProbeBudgetIndex = itermProbePlan.nextResumeBudgetIndex
            itermProbeRoundRobinCursor = itermProbePlan.nextRoundRobinCursor
        }
        if let publishedPresenceSignatures {
            lastPublishedPresenceSignatures = publishedPresenceSignatures
        }
        if let publishedRuntimeSubagentCountsByPresenceKey {
            lastPublishedRuntimeSubagentCountsByPresenceKey = publishedRuntimeSubagentCountsByPresenceKey
        }
        if forceFullProbeNextRefresh,
           itermProbePlan.fulfillsFullProbeRequest,
           classification.didCompleteITermBatch {
            forceFullProbeNextRefresh = false
        }
        if stateChanged {
            resetStablePollBackoff()
        } else {
            consecutiveStableCycles = min(consecutiveStableCycles + 1, 1_000_000)
        }

        latestSnapshot = nextSnapshot

        if didPublishPresences || didPublishBadge {
            // Membership (join/leave) and badge changes always emit immediately —
            // never subject to the inactive-freshness throttle, matching the
            // plan's "membership/badge changes always emit immediately" rule.
            let isMembershipChange = isRealMembershipChange || didPublishBadge
            if isMembershipChange {
                emit(nextSnapshot, isMembershipChange: true)
            } else {
                emitFreshnessOnlyIfDue(nextSnapshot)
            }
        }
    }

    /// Cadence diet: a freshness-only change (live-state flip or stable-metadata
    /// churn with no real membership/badge change) is throttled to at most one
    /// emission per `inactiveFreshnessMinInterval` while the app is inactive.
    /// In the foreground the throttle is a no-op (interval treated as 0), so
    /// foreground cadence is byte-identical to pre-extraction behavior — the
    /// ONLY intended behavior change is this background throttle.
    private func emitFreshnessOnlyIfDue(_ snapshot: PresenceSnapshot) {
        guard !environment.appIsActive else {
            emit(snapshot, isMembershipChange: false)
            return
        }
        let nowValue = now()
        let elapsed = lastFreshnessOnlyEmitAt.map { nowValue.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        guard elapsed >= Self.inactiveFreshnessMinInterval else { return }
        emit(snapshot, isMembershipChange: false)
    }

    private func emit(_ snapshot: PresenceSnapshot, isMembershipChange: Bool) {
        lastFreshnessOnlyEmitAt = now()
        continuation?.yield(Emission(snapshot: snapshot, isMembershipChange: isMembershipChange))
    }

    // MARK: - Discovery (ported from performRefreshDiscovery/discoverProcessPresences)

    private struct RefreshDiscoveryResult {
        let loaded: [CodexActivePresence]
        let didProbeProcesses: Bool
        let didProbeITerm: Bool
        let registryHadPresences: Bool
        let itermPresences: [CodexActivePresence]
        let itermTabTitleByTTY: [String: String]
        let itermTabTitleBySessionGuid: [String: String]
    }

    private func performRefreshDiscovery(generation: UInt64,
                                         now: Date,
                                          ttl: TimeInterval,
                                          rootPaths: [String],
                                          codexSessionRoots: [String],
                                          claudeSessionRoots: [String],
                                          claudeRunwayRoots: [String],
                                          antigravitySessionRoots: [String],
                                          opencodeSessionRoots: [String],
                                         hasVisibleConsumerSnapshot: Bool,
                                         appIsActiveSnapshot: Bool,
                                         isCockpitVisibleSnapshot: Bool,
                                         isPinnedCockpitVisibleSnapshot: Bool,
                                         deferExpensiveProbesSnapshot: Bool,
                                         shouldUseITermSnapshot: Bool,
                                         shouldProbeITermSnapshot: Bool) async -> RefreshDiscoveryResult? {
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        guard !pauseRefreshForActiveScroll() else { return nil }

        // Runtime IDs from the shared service cover TUI clients in any terminal
        // and desktop windows. Offline tests must never touch the user's service.
        var out: [CodexActivePresence] = []
        if !AppRuntime.isRunningTests, AgentEnablement.isEnabled(.opencode) {
            let scrollSignal = scrollSignal
            guard let cycle = activeProbeCycle,
                  cycle.generation == generation,
                  cycle.gate.isActive else {
                markStaleRefreshDrop()
                return nil
            }
            let serviceStartGate = ProbeStartGate()
            guard let servicePresences = await OpenCodeServicePresence.read(
                now: now,
                shouldContinue: {
                    guard !Task.isCancelled else { return false }
                    return serviceStartGate.shouldStart(
                        scrollSignal: scrollSignal,
                        cycleGate: cycle.gate
                    )
                }
            ) else {
                guard isCurrentRefreshGeneration(generation), cycle.gate.isActive else {
                    markStaleRefreshDrop()
                    return nil
                }
                if serviceStartGate.wasDeferred {
                    scheduleRefreshAfterScroll()
                }
                return nil
            }
            out = servicePresences
        }
        guard isCurrentRefreshGeneration(generation) else { return nil }
        guard !pauseRefreshForActiveScroll() else { return nil }
        var itermPresences: [CodexActivePresence] = []
        var itermTabTitleByTTY: [String: String] = [:]
        var itermTabTitleBySessionGuid: [String: String] = [:]
        let decoder = CodexActiveSessionsModel.makeDecoder()
#if DEBUG
        let _lpSpan = Perf.begin("loadPresences", thresholdMs: 4, "roots=\(rootPaths.count)")
#endif
        for path in rootPaths {
            guard !pauseRefreshForActiveScroll() else { return nil }
            out.append(contentsOf: CodexActiveSessionsModel.filterSupportedPresences(
                CodexActiveSessionsModel.loadPresences(from: URL(fileURLWithPath: path), decoder: decoder, now: now, ttl: ttl)
            ))
        }
#if DEBUG
        Perf.end(_lpSpan)
#endif

        let registryHasPresences = !out.isEmpty
        let processProbeMinInterval = CodexActiveSessionsModel.processProbeMinIntervalSeconds(
            registryHasPresences: registryHasPresences,
            hasVisibleConsumer: hasVisibleConsumerSnapshot,
            appIsActive: appIsActiveSnapshot,
            isCockpitVisible: isCockpitVisibleSnapshot,
            isPinnedCockpitVisible: isPinnedCockpitVisibleSnapshot
        )
        let processPresenceCacheTTL = CodexActiveSessionsModel.effectiveCachedProcessPresenceTTL(
            baseTTL: ttl,
            processProbeMinInterval: processProbeMinInterval,
            pollInterval: CodexActiveSessionsModel.effectivePollIntervalSeconds(
                appIsActive: appIsActiveSnapshot,
                hasVisibleConsumer: hasVisibleConsumerSnapshot,
                isCockpitVisible: isCockpitVisibleSnapshot,
                isPinnedCockpitVisible: isPinnedCockpitVisibleSnapshot
            ),
            hasVisibleConsumer: hasVisibleConsumerSnapshot
        )
        let shouldProbeProcesses: Bool = {
            guard !deferExpensiveProbesSnapshot else { return false }
            guard let last = lastProcessProbeAt else { return true }
            return now.timeIntervalSince(last) >= processProbeMinInterval
        }()

        if shouldProbeProcesses {
            guard !pauseRefreshForActiveScroll() else { return nil }
            guard let processPresences = await discoverProcessPresences(
                generation: generation,
                now: now,
                codexSessionRoots: codexSessionRoots,
                claudeSessionRoots: claudeSessionRoots,
                antigravitySessionRoots: antigravitySessionRoots,
                opencodeSessionRoots: opencodeSessionRoots,
                timeout: Self.processProbeTimeout
            ) else { return nil }
            guard isCurrentRefreshGeneration(generation) else {
                markStaleRefreshDrop()
                return nil
            }
            guard !pauseRefreshForActiveScroll() else { return nil }
            out.append(contentsOf: processPresences)
        } else {
            out.append(contentsOf: CodexActiveSessionsModel.filterSupportedPresences(
                cachedProcessPresences.filter { !$0.isStale(now: now, ttl: processPresenceCacheTTL) }
            ))
        }

        if shouldProbeITermSnapshot {
            guard !pauseRefreshForActiveScroll() else { return nil }
            guard let sessions = await loadITermSessions(
                generation: generation,
                timeout: Self.processProbeTimeout
            ) else { return nil }
            guard isCurrentRefreshGeneration(generation) else {
                markStaleRefreshDrop()
                return nil
            }
            guard !pauseRefreshForActiveScroll() else { return nil }
            if !sessions.isEmpty {
                itermTabTitleByTTY = CodexActiveSessionsModel.itermTabTitleByTTY(sessions)
                itermTabTitleBySessionGuid = CodexActiveSessionsModel.itermTabTitleBySessionGuid(sessions)
                itermPresences = CodexActiveSessionsModel.presencesFromITermSessions(sessions, source: .codex, now: now)
                itermPresences += CodexActiveSessionsModel.presencesFromITermSessions(sessions, source: .claude, now: now)
                itermPresences += CodexActiveSessionsModel.presencesFromITermSessions(sessions, source: .antigravity, now: now)
                itermPresences += CodexActiveSessionsModel.presencesFromITermSessions(sessions, source: .opencode, now: now)
                out.append(contentsOf: itermPresences)
            }
        } else if shouldUseITermSnapshot {
            itermPresences = CodexActiveSessionsModel.filterSupportedPresences(
                cachedITermPresences.filter { !$0.isStale(now: now, ttl: ttl) }
            )
            itermTabTitleByTTY = cachedITermTabTitleByTTY
            itermTabTitleBySessionGuid = cachedITermTabTitleBySessionGuid
            out.append(contentsOf: itermPresences)
        }

        // A wheel event may arrive after this refresh began. Do not enter the
        // Claude tree walk or publish a partial snapshot while the transcript
        // table is competing for CPU and main-thread layout time.
        guard !pauseRefreshForActiveScroll() else { return nil }
        var claimedClaudeLogPaths = Self.claimedLogPaths(in: out, source: .claude)
        // Passed explicitly rather than left `nil`: `effectiveIdentities` treats
        // `nil` as "fall back to `ClaudeDesktopSessionTitles.defaultRoots()`",
        // which reads the real `~/Library/Application Support/Claude` sidecars
        // and can retitle — or, on `isArchived`, silently drop — a synthesized
        // identity. Production resolves to those same default roots; only an
        // injected resolver can narrow them.
        let desktopTitlesRoots = claudeDesktopTitlesRoots()
        for root in Self.claudeRunwayRoots(from: claudeRunwayRoots) {
            guard !pauseRefreshForActiveScroll() else { return nil }
            let synthesized = ClaudeRunwayPresenceSynthesizer.presences(
                root: root,
                now: now,
                claimedLogPaths: claimedClaudeLogPaths,
                desktopTitlesRoots: desktopTitlesRoots,
                // Active-window presence polls run every two seconds. A title
                // or archive edit can tolerate this bounded delay; repeatedly
                // walking thousands of sidecars cannot.
                desktopTitlesMinimumRescanInterval: Self.claudeDesktopTitlesPresenceRescanInterval
            )
            out.append(contentsOf: synthesized)
            claimedClaudeLogPaths.formUnion(Self.claimedLogPaths(in: synthesized, source: .claude))
        }

        return RefreshDiscoveryResult(
            loaded: out,
            didProbeProcesses: shouldProbeProcesses,
            didProbeITerm: shouldProbeITermSnapshot,
            registryHadPresences: registryHasPresences,
            itermPresences: itermPresences,
            itermTabTitleByTTY: itermTabTitleByTTY,
            itermTabTitleBySessionGuid: itermTabTitleBySessionGuid
        )
    }

    private static let processProbeTimeout: TimeInterval = 0.75
    private static let claudeDesktopTitlesPresenceRescanInterval: TimeInterval = 10

    private static func claimedLogPaths(in presences: [CodexActivePresence],
                                        source: SessionSource) -> Set<String> {
        var paths: Set<String> = []
        for presence in presences where presence.source == source {
            if let logPath = presence.sessionLogPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !logPath.isEmpty {
                paths.insert(logPath)
            }
            for logPath in presence.openSessionLogPaths {
                let trimmed = logPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { paths.insert(trimmed) }
            }
        }
        return paths
    }

    nonisolated static func claudeRunwayRoots(from claudeRoots: [String]) -> [URL] {
        let fm = FileManager.default
        var roots: [URL] = []
        var seen: Set<String> = []
        for rawRoot in claudeRoots {
            let trimmed = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let configRoot = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
            let projectsRoot = configRoot.appendingPathComponent("projects", isDirectory: true)
            var isDir: ObjCBool = false
            let scanRoot = fm.fileExists(atPath: projectsRoot.path, isDirectory: &isDir) && isDir.boolValue
                ? projectsRoot
                : configRoot
            let key = scanRoot.standardizedFileURL.path
            if seen.insert(key).inserted { roots.append(scanRoot) }
        }
        return roots
    }

    private func discoverProcessPresences(generation: UInt64,
                                          now: Date,
                                          codexSessionRoots: [String],
                                          claudeSessionRoots: [String],
                                          antigravitySessionRoots: [String],
                                          opencodeSessionRoots: [String],
                                          timeout: TimeInterval) async -> [CodexActivePresence]? {
        let user = NSUserName()
        guard !pauseRefreshForActiveScroll() else { return nil }
        let psData = await runManagedCommand(
            kind: .processDiscovery,
            generation: generation,
            executable: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["axww", "-o", "pid=,tty=,command="],
            timeout: timeout
        )
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        guard !pauseRefreshForActiveScroll() else { return nil }

        let commandInfos = psData.map { CodexActiveSessionsModel.parsePSCommandListOutput(String(decoding: $0, as: UTF8.self)) } ?? []
        let codexDesktopPIDs = CodexActiveSessionsModel.codexDesktopPIDs(from: commandInfos)
        let agentPIDs = CodexActiveSessionsModel.agentProcessMatches(from: commandInfos)
        let codexHeadlessPIDs = agentPIDs.headlessCodex
        let claudeHeadlessPIDs = agentPIDs.headlessClaude
        let claudeCommandPIDs = agentPIDs.claude.sorted()
        let opencodeHeadlessPIDs = agentPIDs.headlessOpenCode
        let opencodeCommandPIDs = agentPIDs.openCode.sorted()
        let antigravityPIDs = agentPIDs.antigravity.union(agentPIDs.headlessAntigravity)
        let antigravityCommandPIDs = antigravityPIDs.sorted()

        guard let codexInfos = await discoverLsofPIDInfos(
            generation: generation,
            queryArguments: ["-w", "-a", "-c", "codex", "-u", user, "-nP", "-F", "pftna"],
            sessionsRoots: codexSessionRoots,
            source: .codex,
            timeout: timeout,
            headlessEligiblePIDs: codexHeadlessPIDs,
            desktopEligiblePIDs: codexDesktopPIDs
        ) else { return nil }
        let claudeInfos: [Int: CodexActiveSessionsModel.LsofPIDInfo]
        if claudeCommandPIDs.isEmpty {
            claudeInfos = [:]
        } else {
            guard let discovered = await discoverLsofPIDInfos(
                generation: generation,
                queryArguments: ["-w", "-a", "-p", claudeCommandPIDs.map(String.init).joined(separator: ","), "-u", user, "-nP", "-F", "pftn"],
                sessionsRoots: claudeSessionRoots,
                source: .claude,
                timeout: timeout,
                headlessEligiblePIDs: claudeHeadlessPIDs
            ) else { return nil }
            claudeInfos = discovered
        }
        guard let opencodeInfos = await discoverLsofPIDInfos(
            generation: generation,
            queryArguments: ["-w", "-a", "-c", "opencode", "-u", user, "-nP", "-F", "pftn"],
            sessionsRoots: opencodeSessionRoots,
            source: .opencode,
            timeout: timeout,
            headlessEligiblePIDs: opencodeHeadlessPIDs
        ) else { return nil }
        let opencodeCommandInfos: [Int: CodexActiveSessionsModel.LsofPIDInfo]
        if opencodeCommandPIDs.isEmpty {
            opencodeCommandInfos = [:]
        } else {
            guard let discovered = await discoverLsofPIDInfos(
                generation: generation,
                queryArguments: ["-w", "-a", "-p", opencodeCommandPIDs.map(String.init).joined(separator: ","), "-u", user, "-nP", "-F", "pftn"],
                sessionsRoots: opencodeSessionRoots,
                source: .opencode,
                timeout: timeout,
                headlessEligiblePIDs: opencodeHeadlessPIDs
            ) else { return nil }
            opencodeCommandInfos = discovered
        }
        let antigravityInfos: [Int: CodexActiveSessionsModel.LsofPIDInfo]
        if antigravityCommandPIDs.isEmpty {
            antigravityInfos = [:]
        } else {
            guard let discovered = await discoverLsofPIDInfos(
                generation: generation,
                queryArguments: ["-w", "-a", "-p", antigravityCommandPIDs.map(String.init).joined(separator: ","), "-u", user, "-nP", "-F", "pftna"],
                sessionsRoots: antigravitySessionRoots,
                source: .antigravity,
                timeout: timeout,
                headlessEligiblePIDs: agentPIDs.headlessAntigravity
            ) else { return nil }
            antigravityInfos = CodexActiveSessionsModel.bindAntigravityCLIInfos(
                discovered,
                commands: commandInfos.filter { antigravityPIDs.contains($0.pid) },
                cliRoot: antigravitySessionRoots.first
            )
        }
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        guard !pauseRefreshForActiveScroll() else { return nil }
        let pidInfoBySource: [SessionSource: [Int: CodexActiveSessionsModel.LsofPIDInfo]] = [
            .codex: codexInfos,
            .claude: claudeInfos,
            .antigravity: antigravityInfos,
            .opencode: CodexActiveSessionsModel.mergePIDInfos(opencodeInfos, with: opencodeCommandInfos)
        ]
        let allPIDs = Array(pidInfoBySource.values.flatMap(\.keys)).sorted()
        var envByPID: [Int: CodexActiveSessionsModel.PSProcessEnvMeta] = [:]
        if !allPIDs.isEmpty {
            guard !pauseRefreshForActiveScroll() else { return nil }
        }
        if !allPIDs.isEmpty {
            let envData = await runManagedCommand(
                kind: .processDiscovery,
                generation: generation,
                executable: URL(fileURLWithPath: "/bin/ps"),
                arguments: ["eww", "-p", allPIDs.map(String.init).joined(separator: ",")],
                timeout: timeout
            )
            guard isCurrentRefreshGeneration(generation) else {
                markStaleRefreshDrop()
                return nil
            }
            guard !pauseRefreshForActiveScroll() else { return nil }
            if let envData {
                envByPID = CodexActiveSessionsModel.parsePSEnvironmentOutput(String(decoding: envData, as: UTF8.self))
            }
        }
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        guard !pauseRefreshForActiveScroll() else { return nil }

        var out = CodexActiveSessionsModel.codexDesktopPresences(
            from: codexInfos, eligiblePIDs: codexDesktopPIDs, now: now
        )
        var assignedLogPaths: Set<String> = []
        for (source, infos) in pidInfoBySource {
            for var info in infos.values {
                guard !pauseRefreshForActiveScroll() else { return nil }
                if source == .codex, codexDesktopPIDs.contains(info.pid) { continue }
                if let envMeta = envByPID[info.pid] {
                    info.termProgram = envMeta.termProgram
                    info.itermSessionId = envMeta.itermSessionId
                }
                let isHeadless =
                    (source == .codex && codexHeadlessPIDs.contains(info.pid))
                    || (source == .claude && claudeHeadlessPIDs.contains(info.pid))
                    || (source == .opencode && opencodeHeadlessPIDs.contains(info.pid))
                    || (source == .antigravity && agentPIDs.headlessAntigravity.contains(info.pid))
                var presence = CodexActivePresence()
                presence.schemaVersion = 1
                presence.publisher = "agent-sessions-process"
                presence.kind = isHeadless ? "headless" : "interactive"
                presence.source = source
                presence.sessionId = info.sessionID
                presence.sessionLogPath = info.sessionLogPath
                presence.workspaceRoot = info.cwd
                if presence.sessionLogPath == nil, source == .claude, let cwd = info.cwd {
                    let root = claudeSessionRoots.first ?? (NSHomeDirectory() + "/.claude")
                    let candidates = CodexActiveSessionsModel.claudeSessionLogCandidates(cwd: cwd, claudeRoot: root, recencyCutoff: now.addingTimeInterval(-60))
                    if let match = candidates.first(where: { !assignedLogPaths.contains($0.path) }) {
                        presence.sessionLogPath = match.path
                        presence.sessionId = match.sessionID
                        assignedLogPaths.insert(match.path)
                    }
                } else if let logPath = presence.sessionLogPath {
                    assignedLogPaths.insert(logPath)
                }
                presence.pid = info.pid
                if source == .antigravity { presence.startedAt = CodexActiveSessionsModel.antigravityProcessStartedAt(info.pid) }
                presence.tty = CodexActiveSessionsModel.normalizedTTY(info.tty)
                presence.openSessionLogPaths = info.openSessionLogPaths
                presence.lastSeenAt = now
                var terminal = CodexActivePresence.Terminal()
                terminal.termProgram = info.termProgram
                terminal.itermSessionId = info.itermSessionId
                presence.terminal = terminal
                out.append(presence)
            }
        }
        return out
    }

    private func discoverLsofPIDInfos(generation: UInt64,
                                      queryArguments: [String],
                                      sessionsRoots: [String],
                                      source: SessionSource,
                                      timeout: TimeInterval,
                                      headlessEligiblePIDs: Set<Int> = [],
                                      desktopEligiblePIDs: Set<Int> = []) async -> [Int: CodexActiveSessionsModel.LsofPIDInfo]? {
        guard !pauseRefreshForActiveScroll() else { return nil }
        guard let out = await runManagedCommand(
            kind: .processDiscovery,
            generation: generation,
            executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: queryArguments,
            timeout: timeout
        ) else {
            return [:]
        }
        guard !pauseRefreshForActiveScroll() else { return nil }
        let roots = sessionsRoots.map(CodexActiveSessionsModel.normalizePath)
        return CodexActiveSessionsModel.parseLsofMachineOutput(
            String(decoding: out, as: UTF8.self),
            sessionsRoots: roots,
            source: source,
            headlessEligiblePIDs: headlessEligiblePIDs,
            desktopEligiblePIDs: desktopEligiblePIDs
        )
    }

    // MARK: - Classification (ported from classifyLiveStatesAsync)

    private struct LiveStateProbeResult {
        let value: CodexActiveSessionsModel.LiveStateClassification
        let didCompleteITermBatch: Bool
    }

    private enum ITermBatchProbeOutcome {
        case notRequested
        case completed([String: CodexActiveSessionsModel.ITermProbeResult])
        case failed
    }

    private func classifyLiveStatesAsync(for presences: [CodexActivePresence],
                                         generation: UInt64,
                                         now: Date,
                                         probeITerm: Bool,
                                         timeout: TimeInterval,
                                         previousLiveStates: [String: CodexLiveState],
                                         probedITermPresenceKeys: Set<String>) async -> LiveStateProbeResult? {
        guard !pauseRefreshForActiveScroll() else { return nil }
        let probeTargets = CodexActiveSessionsModel.itermProbeTargets(
            from: presences,
            selectedPresenceKeys: probedITermPresenceKeys,
            probeITerm: probeITerm
        )
        guard let batchOutcome = await captureBatchedITermProbeResults(
            generation: generation,
            for: probeTargets,
            timeout: timeout
        ) else { return nil }
        let batchProbeResults: [String: CodexActiveSessionsModel.ITermProbeResult]
        let didCompleteITermBatch: Bool
        switch batchOutcome {
        case .notRequested:
            batchProbeResults = [:]
            didCompleteITermBatch = false
        case .completed(let results):
            batchProbeResults = results
            didCompleteITermBatch = true
        case .failed:
            batchProbeResults = [:]
            didCompleteITermBatch = false
        }
        guard isCurrentRefreshGeneration(generation) else {
            markStaleRefreshDrop()
            return nil
        }
        guard !pauseRefreshForActiveScroll() else { return nil }
#if DEBUG
        let _classifySpan = Perf.begin("refreshClassify", thresholdMs: 4)
#endif
        let result = CodexActiveSessionsModel.classifyLiveStates(
            for: presences,
            now: now,
            probeITerm: probeITerm,
            previousLiveStates: previousLiveStates,
            probedITermPresenceKeys: probedITermPresenceKeys,
            batchProbeResults: batchProbeResults
        )
#if DEBUG
        Perf.end(_classifySpan)
#endif
        return LiveStateProbeResult(value: result, didCompleteITermBatch: didCompleteITermBatch)
    }

    private struct ITermProbePlan {
        let presenceKeys: Set<String>
        let nextResumeBudgetIndex: Int?
        let nextRoundRobinCursor: Int
        let cadenceGeneration: UInt64
        let fulfillsFullProbeRequest: Bool
    }

    /// Plans the batch without consuming cadence state. The refresh commits
    /// that state only after its final scroll guard, alongside the snapshot.
    private func plannedITermProbe(for presences: [CodexActivePresence],
                                  previousLiveStates: [String: CodexLiveState],
                                  hasVisibleConsumer: Bool,
                                  appIsActive: Bool,
                                  isCockpitVisible: Bool,
                                  isPinnedCockpitVisible: Bool) -> ITermProbePlan {
        guard hasVisibleConsumer else {
            return ITermProbePlan(
                presenceKeys: [],
                nextResumeBudgetIndex: resumeProbeBudgetIndex,
                nextRoundRobinCursor: itermProbeRoundRobinCursor,
                cadenceGeneration: probeCadenceGeneration,
                fulfillsFullProbeRequest: false
            )
        }
        let candidates = CodexActiveSessionsModel.itermProbeCandidateKeys(for: presences).sorted()
        guard !candidates.isEmpty else {
            return ITermProbePlan(
                presenceKeys: [],
                nextResumeBudgetIndex: resumeProbeBudgetIndex,
                nextRoundRobinCursor: itermProbeRoundRobinCursor,
                cadenceGeneration: probeCadenceGeneration,
                fulfillsFullProbeRequest: false
            )
        }

        if forceFullProbeNextRefresh {
            return ITermProbePlan(
                presenceKeys: Set(candidates),
                nextResumeBudgetIndex: nil,
                nextRoundRobinCursor: itermProbeRoundRobinCursor % candidates.count,
                cadenceGeneration: probeCadenceGeneration,
                fulfillsFullProbeRequest: true
            )
        }

        if !appIsActive, (isPinnedCockpitVisible || isCockpitVisible) {
            let selection = CodexActiveSessionsModel.selectPinnedBackgroundITermProbeKeys(
                sortedCandidateKeys: candidates,
                previousLiveStates: previousLiveStates,
                waitingBudget: CodexActiveSessionsModel.pinnedBackgroundWaitingITermProbeBudget,
                start: itermProbeRoundRobinCursor
            )
            return ITermProbePlan(
                presenceKeys: Set(selection.selected),
                nextResumeBudgetIndex: resumeProbeBudgetIndex,
                nextRoundRobinCursor: selection.nextCursor,
                cadenceGeneration: probeCadenceGeneration,
                fulfillsFullProbeRequest: false
            )
        }

        let budgetStep = CodexActiveSessionsModel.nextITermProbeBudget(resumeIndex: resumeProbeBudgetIndex)
        let selection = CodexActiveSessionsModel.selectRoundRobinKeys(
            sortedKeys: candidates,
            start: itermProbeRoundRobinCursor,
            budget: budgetStep.budget
        )
        return ITermProbePlan(
            presenceKeys: Set(selection.selected),
            nextResumeBudgetIndex: budgetStep.nextResumeIndex,
            nextRoundRobinCursor: selection.nextCursor,
            cadenceGeneration: probeCadenceGeneration,
            fulfillsFullProbeRequest: false
        )
    }

    // MARK: - iTerm batch probe (ported from captureBatchedITermProbeResults)

    private func captureBatchedITermProbeResults(generation: UInt64,
                                                 for targets: [CodexActiveSessionsModel.ITermProbeTarget],
                                                 timeout: TimeInterval) async -> ITermBatchProbeOutcome? {
        guard !pauseRefreshForActiveScroll() else { return nil }
        guard !targets.isEmpty else { return .notRequested }

        let rowSeparator = String(UnicodeScalar(0x1E)!)
        let fieldSeparator = String(UnicodeScalar(0x1F)!)
        let scriptLines = [
            "on run argv",
            "set rowSep to character id 30",
            "set fieldSep to character id 31",
            "set outRows to {}",
            "set targetCount to ((count of argv) div 3)",
            "tell application \"iTerm2\"",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "set sid to id of s",
            "set stty to tty of s",
            "set sttyBase to stty",
            "if sttyBase starts with \"/dev/\" then set sttyBase to text 6 thru -1 of sttyBase",
            "repeat with idx from 1 to targetCount",
            "set baseIndex to ((idx - 1) * 3)",
            "set presenceKey to item (baseIndex + 1) of argv",
            "set targetGuid to item (baseIndex + 2) of argv",
            "set targetTTY to item (baseIndex + 3) of argv",
            "set targetTTYBase to targetTTY",
            "if targetTTYBase starts with \"/dev/\" then set targetTTYBase to text 6 thru -1 of targetTTYBase",
            "if ((targetGuid is not \"\" and sid is targetGuid) or (targetTTYBase is not \"\" and (stty is targetTTY or stty is targetTTYBase or sttyBase is targetTTYBase))) then",
            "set txt to \"\"",
            "try",
            "set txt to contents of s",
            "on error",
            "set txt to \"\"",
            "end try",
            "set txtLen to length of txt",
            "if txtLen > 4000 then",
            "set txt to text (txtLen - 3999) thru txtLen of txt",
            "end if",
            "set processing to false",
            "try",
            "set processing to is processing of s",
            "on error",
            "set processing to false",
            "end try",
            "set atPrompt to false",
            "try",
            "set atPrompt to is at shell prompt of s",
            "on error",
            "set atPrompt to false",
            "end try",
            "set end of outRows to (presenceKey & fieldSep & (processing as string) & fieldSep & (atPrompt as string) & fieldSep & txt)",
            "exit repeat",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end repeat",
            "end tell",
            "set AppleScript's text item delimiters to rowSep",
            "return outRows as text",
            "end run"
        ]

        let arguments = scriptLines.flatMap { ["-e", $0] } + targets.flatMap { target in
            [target.presenceKey, target.guid, target.tty]
        }
        guard let out = await runManagedCommand(
            kind: .iTermBatchProbe,
            generation: generation,
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: arguments,
            timeout: timeout
        ) else {
            guard isCurrentRefreshGeneration(generation) else {
                markStaleRefreshDrop()
                return nil
            }
            guard !pauseRefreshForActiveScroll() else { return nil }
            return .failed
        }
        guard !pauseRefreshForActiveScroll() else { return nil }

        let raw = String(decoding: out, as: UTF8.self)
        return .completed(CodexActiveSessionsModel.parseBatchedITermProbeOutput(
            raw,
            rowSeparator: rowSeparator,
            fieldSeparator: fieldSeparator
        ))
    }

    // MARK: - iTerm inventory (ported from loadITermSessions instance variant)

    private func loadITermSessions(generation: UInt64,
                                   timeout: TimeInterval) async -> [CodexActiveSessionsModel.ITermSessionInfo]? {
        guard !pauseRefreshForActiveScroll() else { return nil }
        let scriptLines = [
            "set outRows to {}",
            "set sep to (ASCII character 9)",
            "tell application \"iTerm2\"",
            "repeat with w in windows",
            "set wname to name of w",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "set sid to id of s",
            "set stty to tty of s",
            "set sname to name of s",
            "set ttitle to \"\"",
            "try",
            "set ttitle to title of t",
            "on error",
            "set ttitle to \"\"",
            "end try",
            "if ttitle is missing value then set ttitle to \"\"",
            "set end of outRows to (sid & sep & stty & sep & sname & sep & ttitle & sep & wname)",
            "end repeat",
            "end repeat",
            "end repeat",
            "end tell",
            "set AppleScript's text item delimiters to linefeed",
            "return outRows as text"
        ]
        guard let out = await runManagedCommand(
            kind: .iTermInventory,
            generation: generation,
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: scriptLines.flatMap { ["-e", $0] },
            timeout: timeout
        ) else {
            return []
        }
        guard !pauseRefreshForActiveScroll() else { return nil }
        return CodexActiveSessionsModel.parseITermSessionListOutput(String(decoding: out, as: UTF8.self))
    }
}

/// Production `PresenceRootsResolving`: the real root-resolution logic, moved
/// verbatim off `PresenceEngine`'s private methods so the engine can accept a
/// test double in its place. Reads the same `@AppStorage`/`UserDefaults`
/// override keys, `CODEX_HOME`, and home-directory fallbacks as before.
struct DefaultPresenceRootsResolver: PresenceRootsResolving {
    func registryRoots(registryRootOverride: String) -> [URL] {
        var candidates: [URL] = []

        if let override = PresenceEngine.parsePath(registryRootOverride) {
            candidates.append(override)
        }
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], let envURL = PresenceEngine.parsePath(env) {
            candidates.append(envURL.appendingPathComponent("active"))
        }
        if let sessionsOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.codexSessionsRootOverride),
           let sessionsURL = PresenceEngine.parsePath(sessionsOverride) {
            candidates.append(sessionsURL.deletingLastPathComponent().appendingPathComponent("active"))
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/active"))
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AgentSessions/Presence"))
        return PresenceEngine.dedupRoots(candidates)
    }

    func codexSessionsRoots() -> [URL] {
        var candidates: [URL] = []
        if let sessionsOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.codexSessionsRootOverride),
           let sessionsURL = PresenceEngine.parsePath(sessionsOverride) {
            candidates.append(sessionsURL)
        }
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], let envURL = PresenceEngine.parsePath(env) {
            candidates.append(envURL.appendingPathComponent("sessions"))
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions"))
        return PresenceEngine.dedupRoots(candidates)
    }

    func claudeSessionsRoots() -> [URL] {
        let defaults = UserDefaults.standard
        let override = defaults.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride)
            ?? ""
        let discovery = ClaudeSessionDiscovery(customRoot: override.isEmpty ? nil : override)
        return PresenceEngine.dedupRoots([discovery.sessionsRoot()])
    }

    func claudeSessionScanRoots() -> [URL] {
        let defaults = UserDefaults.standard
        let override = defaults.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride)
            ?? ""
        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        let discovery = ClaudeSessionDiscovery(customRoot: trimmedOverride.isEmpty ? nil : trimmedOverride)
        let roots = discovery.sessionScanRoots()
        if !roots.isEmpty { return PresenceEngine.dedupRoots(roots) }
        let fallback = trimmedOverride.isEmpty
            ? ClaudeRunwayRecentSessionScanner.defaultRoot()
            : discovery.sessionsRoot()
        return PresenceEngine.dedupRoots([fallback])
    }

    /// The same roots `ClaudeRunwaySnapshotLoader.effectiveIdentities` picks
    /// when handed `nil`, now named explicitly so the engine never relies on
    /// that implicit fallback.
    func claudeDesktopTitlesRoots() -> [URL] {
        ClaudeDesktopSessionTitles.defaultRoots()
    }

    func opencodeSessionsRoots() -> [URL] {
        let defaults = UserDefaults.standard
        let override = defaults.string(forKey: PreferencesKey.Paths.opencodeSessionsRootOverride)
            ?? ""
        let discovery = OpenCodeSessionDiscovery(customRoot: override.isEmpty ? nil : override)
        return PresenceEngine.dedupRoots([discovery.sessionsRoot()])
    }

    func antigravitySessionsRoots() -> [URL] {
        let defaults = UserDefaults.standard
        let override = defaults.string(forKey: PreferencesKey.Paths.antigravitySessionsRootOverride) ?? ""
        let discovery = AntigravitySessionDiscovery(customRoot: override.isEmpty ? nil : override)
        var seen: Set<String> = []
        return [discovery.cliSessionsRoot(), discovery.sessionsRoot()].filter {
            seen.insert(AntigravitySessionDiscovery.normalizedPath($0.path)).inserted
        }
    }
}

/// Real fork/exec `ProbeRunner`, ported unchanged from
/// `CodexActiveSessionsModel.ManagedProbeCommand` / `runManagedCommand` /
/// `waitForManagedProbeExit` / `readManagedProbeOutput`. This is the only
/// place `Process.run()` (fork/exec) happens for presence probes — it now
/// executes off the main actor, inside the `PresenceEngine` actor's isolation
/// (via `await` from actor-isolated callers), rather than pre-await on main.
actor RealProbeRunner: ProbeRunner {
    private final class ManagedProbeCommand {
        let id = UUID()
        let process = Process()
        let stdoutPipe = Pipe()

        init(executable: URL, arguments: [String]) {
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice
        }

        func start() throws {
            try process.run()
        }

        func terminate() {
            guard process.isRunning else { return }
            process.terminate()
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    private enum WaitResult {
        case exited
        case timedOut
    }

    private final class WaitState {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<WaitResult, Never>?

        init(_ continuation: CheckedContinuation<WaitResult, Never>) {
            self.continuation = continuation
        }

        func resumeIfNeeded(_ result: WaitResult) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: result)
        }
    }

    private var inFlightCommands: [PresenceEngine.ManagedProbeKind: ManagedProbeCommand] = [:]

    func run(kind: PresenceEngine.ManagedProbeKind,
             executable: URL,
             arguments: [String],
             timeout: TimeInterval,
             shouldStart: @escaping @Sendable () -> Bool) async -> Data? {
        guard shouldStart() else { return nil }
        let command = ManagedProbeCommand(executable: executable, arguments: arguments)
        if let existing = inFlightCommands[kind] {
            existing.terminate()
        }
        inFlightCommands[kind] = command

        guard shouldStart() else {
            if inFlightCommands[kind]?.id == command.id {
                inFlightCommands.removeValue(forKey: kind)
            }
            return nil
        }
        do {
            try command.start()
        } catch {
            if inFlightCommands[kind]?.id == command.id {
                inFlightCommands.removeValue(forKey: kind)
            }
            return nil
        }

        let stdoutHandle = command.stdoutPipe.fileHandleForReading
        async let drainedOutput = Self.readOutput(from: stdoutHandle)
        let waitResult = await withTaskCancellationHandler {
            await self.waitForExit(command.process, timeout: timeout)
        } onCancel: { [weak self] in
            Task { await self?.cancel(kind: kind, commandID: command.id) }
        }
        command.process.terminationHandler = nil
        let timedOut = waitResult == .timedOut
        if timedOut {
            cancel(kind: kind, commandID: command.id)
        }
        let exitedSuccessfully = waitResult == .exited
            && command.process.terminationReason == .exit
            && command.process.terminationStatus == 0
        let wasCancelled = Task.isCancelled
        let data = await drainedOutput
        let stillOwned = inFlightCommands[kind]?.id == command.id
        if inFlightCommands[kind]?.id == command.id {
            inFlightCommands.removeValue(forKey: kind)
        }
        let acceptsPartialLsofOutput = executable.lastPathComponent == "lsof"
            && waitResult == .exited
            && command.process.terminationReason == .exit
            && command.process.terminationStatus == 1
            && !data.isEmpty
        if wasCancelled || timedOut || !stillOwned || (!exitedSuccessfully && !acceptsPartialLsofOutput) {
            return nil
        }
        return data
    }

    func cancel(kind: PresenceEngine.ManagedProbeKind) async {
        guard let command = inFlightCommands.removeValue(forKey: kind) else { return }
        command.terminate()
    }

    private func cancel(kind: PresenceEngine.ManagedProbeKind, commandID: UUID) {
        guard let command = inFlightCommands[kind], command.id == commandID else { return }
        inFlightCommands.removeValue(forKey: kind)
        command.terminate()
    }

    func cancelAll() async {
        let kinds = Array(inFlightCommands.keys)
        for kind in kinds {
            await cancel(kind: kind)
        }
    }

    private nonisolated static func readOutput(from handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                defer { try? handle.close() }
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) async -> WaitResult {
        await withCheckedContinuation { continuation in
            let state = WaitState(continuation)
            let timeoutItem = DispatchWorkItem {
                state.resumeIfNeeded(.timedOut)
            }

            process.terminationHandler = { _ in
                timeoutItem.cancel()
                state.resumeIfNeeded(.exited)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + max(timeout, 0),
                execute: timeoutItem
            )

            if !process.isRunning {
                timeoutItem.cancel()
                state.resumeIfNeeded(.exited)
            }
        }
    }
}
