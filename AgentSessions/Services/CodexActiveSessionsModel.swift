import Foundation
import SwiftUI
import Darwin
import SQLite3
import Combine
import Observation

enum CodexLiveState: String, Sendable, CaseIterable {
    case activeWorking
    case openIdle

    var isActiveWorking: Bool {
        self == .activeWorking
    }

    fileprivate var priority: Int {
        switch self {
        case .activeWorking: return 2
        case .openIdle: return 1
        }
    }
}

struct CodexActivePresence: Codable, Equatable, Sendable {
    struct Terminal: Codable, Equatable, Sendable {
        var termProgram: String?
        var itermSessionId: String?
        var revealUrl: String?
        var tabTitle: String?
    }

    var schemaVersion: Int?
    var publisher: String?
    var kind: String?
    var source: SessionSource = .codex

    /// Codex's internal session id (preferred join key).
    var sessionId: String?

    /// Absolute JSONL log path for the session (best-effort join key).
    var sessionLogPath: String?

    /// Best-effort workspace root (cwd / project root).
    var workspaceRoot: String?

    var pid: Int?
    var tty: String?
    var startedAt: Date?
    var lastSeenAt: Date?
    var terminal: Terminal?

    // Local-only metadata (not part of the on-disk schema).
    var sourceFilePath: String? = nil
    /// All JSONL log paths open by this process (parent + subagents).
    var openSessionLogPaths: [String] = []
    /// Local-only state supplied by synthetic discovery sources that already
    /// classify active vs idle. Not persisted to registry JSON.
    var liveStateHint: CodexLiveState? = nil

    var itermSessionGuid: String? {
        CodexActiveSessionsModel.itermSessionGuid(from: terminal?.itermSessionId)
    }

    var revealURL: URL? {
        if let guid = itermSessionGuid, !guid.isEmpty {
            // iTerm2 session `id` (AppleScript) is the GUID. `ITERM_SESSION_ID` is often `w0t0p0:<GUID>`.
            return URL(string: "iterm2:///reveal?sessionid=\(guid)")
        }
        if let raw = terminal?.revealUrl, let url = URL(string: raw) { return url }
        return nil
    }

    func isStale(now: Date, ttl: TimeInterval) -> Bool {
        guard let lastSeenAt else { return true }
        return now.timeIntervalSince(lastSeenAt) > ttl
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case publisher
        case kind
        case source
        case sessionId
        case sessionLogPath
        case workspaceRoot
        case pid
        case tty
        case startedAt
        case lastSeenAt
        case terminal
        case activityState
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        source = try c.decodeIfPresent(SessionSource.self, forKey: .source) ?? .codex
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        sessionLogPath = try c.decodeIfPresent(String.self, forKey: .sessionLogPath)
        workspaceRoot = try c.decodeIfPresent(String.self, forKey: .workspaceRoot)
        pid = try c.decodeIfPresent(Int.self, forKey: .pid)
        tty = try c.decodeIfPresent(String.self, forKey: .tty)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt)
        terminal = try c.decodeIfPresent(Terminal.self, forKey: .terminal)
        if source == .opencode, publisher == "agent-sessions-opencode-tui" {
            liveStateHint = try c.decodeIfPresent(String.self, forKey: .activityState).flatMap(CodexLiveState.init(rawValue:))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(publisher, forKey: .publisher)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(sessionId, forKey: .sessionId)
        try c.encodeIfPresent(sessionLogPath, forKey: .sessionLogPath)
        try c.encodeIfPresent(workspaceRoot, forKey: .workspaceRoot)
        try c.encodeIfPresent(pid, forKey: .pid)
        try c.encodeIfPresent(tty, forKey: .tty)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(lastSeenAt, forKey: .lastSeenAt)
        try c.encodeIfPresent(terminal, forKey: .terminal)
        if source == .opencode, publisher == "agent-sessions-opencode-tui" {
            try c.encodeIfPresent(liveStateHint?.rawValue, forKey: .activityState)
        }
    }
}

@Observable
@MainActor
final class CodexActiveSessionsModel {
    nonisolated static let defaultPollInterval: TimeInterval = 2
    nonisolated static let defaultStaleTTL: TimeInterval = 10
    nonisolated static let backgroundPollInterval: TimeInterval = 15
    nonisolated static let pinnedBackgroundPollInterval: TimeInterval = 3
    nonisolated static let stablePinnedBackgroundPollInterval: TimeInterval = 5
    nonisolated static let pinnedBackgroundITermProbeMinInterval: TimeInterval = 9
    nonisolated static let pinnedBackgroundProcessProbeMinInterval: TimeInterval = 12
    nonisolated private static let stableBackoffActivationCycles: Int = 3
    nonisolated private static let codexInconclusiveTailActiveGraceWindow: TimeInterval = 6
    nonisolated private static let processProbeTimeout: TimeInterval = 0.75
    nonisolated static let subagentRecentWriteWindow: TimeInterval = 45
    nonisolated static let processProbeMinIntervalRegistryEmptyForeground: TimeInterval = 6
    nonisolated private static let processProbeMinIntervalRegistryEmptyBackground: TimeInterval = 45
    nonisolated private static let processProbeMinIntervalRegistryPresentForeground: TimeInterval = 30
    nonisolated private static let processProbeMinIntervalRegistryPresentBackground: TimeInterval = 120
    nonisolated private static let resumeProbeBudgets: [Int] = [1, 2, 4]
    nonisolated private static let steadyStateITermProbeBudget: Int = 4
    // Internal (not private): called by PresenceEngine.
    nonisolated static let pinnedBackgroundWaitingITermProbeBudget: Int = 2
    nonisolated(unsafe) private static let normalizedPathCache = NSCache<NSString, NSString>()
#if DEBUG
    nonisolated(unsafe) private static var normalizedPathCacheHitCount: UInt64 = 0
    nonisolated(unsafe) private static var normalizedPathCacheMissCount: UInt64 = 0
    nonisolated private static let normalizedPathCacheMetricsLock = NSLock()
#endif

    /// Changes only when the active membership (or stable presence metadata) changes.
    /// Used by views that want to refresh the sessions list only when active state changes,
    /// not on every heartbeat. Plain `@Observable`-tracked properties: reading one of
    /// these inside a SwiftUI `body` scopes that view's invalidation to just this
    /// property, instead of the whole-object `objectWillChange` re-evaluation the
    /// prior `ObservableObject`/`@Published` pair forced on every observer.
    private(set) var activeMembershipVersion: UInt64 = 0
    private(set) var subagentBadgeVersion: UInt64 = 0

    private(set) var presences: [CodexActivePresence] = []

    // `@Observable` tracks all non-ignored stored properties — internal state
    // must be explicitly ignored or view bodies that call facade lookups
    // track (and mutate) it during render. `lastRefreshAt` is reassigned
    // unconditionally on every `apply(_:)` call (including badge-only and
    // no-op emissions), unlike `presences`/`activeMembershipVersion`/
    // `subagentBadgeVersion` which are gated behind a version-change check —
    // left tracked, it would invalidate every view that merely reads any
    // other tracked property in the same body. No view reads it (grep
    // confirms zero call sites outside this file and its test), so ignoring
    // it changes no observed behavior.
    @ObservationIgnored
    private(set) var lastRefreshAt: Date? = nil

    /// Explicit Combine bridges for the (few) consumers that need a push-style
    /// signal rather than a tracked property read — `@Observable` intentionally
    /// removes the synthesized `$presences`/`$activeMembershipVersion`/
    /// `$subagentBadgeVersion` publishers and `objectWillChange`, so these `let`
    /// subjects replace them one-for-one at the exact points the corresponding
    /// property changes in `apply(_:)` below (never on a no-op emission).
    /// `@ObservationIgnored` because Combine subjects are reference-type value
    /// holders with their own internal storage — they must not participate in
    /// Observation's property-change tracking (and the macro would reject
    /// tracking a `let` anyway).
    @ObservationIgnored let membershipTicks = PassthroughSubject<UInt64, Never>()
    @ObservationIgnored let badgeTicks = PassthroughSubject<UInt64, Never>()
    @ObservationIgnored let presenceUpdates = PassthroughSubject<[CodexActivePresence], Never>()

    /// The engine that now owns poll loop, probe launches, merge/classify,
    /// and the publish decision. This facade consumes `engine.stream` on the
    /// main actor and applies each emission as `latestSnapshot`.
    // `@Observable` tracks all non-ignored stored properties — internal state
    // must be explicitly ignored or view bodies that call facade lookups
    // track (and mutate) it during render. `engine` is a reference-type
    // dependency, never itself read from a view body (only its methods are
    // called), so tracking it would be pure overhead. `latestSnapshot` is
    // reassigned unconditionally in `apply(_:)` on every emission, including
    // badge-only and no-op-for-UI heartbeats — every facade lookup method
    // (`presence(for:)`, `liveState(for:)`, `isLive(_:)`, `idleReason(for:)`,
    // `lastActivityAt(for:)`) reads it, so leaving it tracked would make
    // *any* table row that calls any of those lookups re-render on every
    // poll tick, defeating the whole point of the property-level
    // `presences`/`activeMembershipVersion`/`subagentBadgeVersion` split
    // this migration introduced.
    @ObservationIgnored
    private let engine = PresenceEngine()
    @ObservationIgnored
    private var latestSnapshot: PresenceSnapshot = .empty
    // `nonisolated(unsafe)`: under `@Observable`, the compiler infers `deinit`
    // as `nonisolated` (the Observation macro's generated registrar teardown
    // runs there), so `deinit` can no longer touch `@MainActor`-isolated
    // storage directly — this compiled fine pre-migration because plain
    // `ObservableObject` classes still inferred a `@MainActor`-isolated
    // `deinit` from the class-level `@MainActor` annotation. `Task.cancel()`
    // is documented safe to call from any isolation context (it just flips
    // an atomic flag), so marking the property itself `nonisolated(unsafe)`
    // — rather than every read site — is the narrowest fix; every other
    // access to `consumeTask` remains on the main actor (only ever written
    // in `init`, only ever read in `deinit`). `@ObservationIgnored`: never
    // read from a view body — instrumenting it would be pure overhead, and
    // `deinit`'s `nonisolated` teardown touching Observation-tracked storage
    // is itself a hazard to avoid.
    @ObservationIgnored
    private nonisolated(unsafe) var consumeTask: Task<Void, Never>? = nil

    // `@Observable`'s macro-synthesized storage rejects property wrappers on
    // stored properties (it needs sole control of the backing storage to
    // instrument access), so `@AppStorage` cannot stay as-is. These four were
    // audited: nothing inside this class ever assigns to them (grep confirms
    // zero internal writers), so their `didSet { pushEnvironment(...) } `
    // closures never fired in the pre-@Observable code either — `@AppStorage`
    // on a plain (non-`View`) object is a read/write pass-through to
    // `UserDefaults` with a default value; its `didSet` only fires on a local
    // Swift-level assignment (which never happened here), NOT on an external
    // `UserDefaults` write from elsewhere (e.g. `AgentCockpitHUDView` sets
    // `hudOpen` directly via `UserDefaults.standard.set`, alongside an
    // explicit `setCockpitWindowVisible` call that already triggers
    // `pushEnvironment` through its own path). So a get-only computed
    // property over `UserDefaults` — the same pattern already used
    // elsewhere in the codebase for non-`View` reads of these same keys
    // (see `AgentSessionsApp.swift`, `ActivationPolicyDecider.swift`,
    // `StatusItemController.swift`) — is a byte-for-byte behavior match,
    // not just a "close enough" substitute. `@ObservationIgnored` because
    // these values, when read from a view via the facade, are not meant to
    // be Observation-tracked (they were never tracked before either — they
    // are private to the model and never read by any view).
    @ObservationIgnored
    private var enabled: Bool {
        UserDefaults.standard.object(forKey: PreferencesKey.Cockpit.codexActiveSessionsEnabled) as? Bool ?? true
    }

    @ObservationIgnored
    private var registryRootOverride: String {
        UserDefaults.standard.string(forKey: PreferencesKey.Cockpit.codexActiveRegistryRootOverride) ?? ""
    }

    @ObservationIgnored
    private var hudOpen: Bool {
        UserDefaults.standard.object(forKey: PreferencesKey.Cockpit.hudOpen) as? Bool ?? false
    }

    @ObservationIgnored
    private var hudPinned: Bool {
        UserDefaults.standard.object(forKey: PreferencesKey.Cockpit.hudPinned) as? Bool ?? false
    }

    // `@Observable` tracks all non-ignored stored properties — internal state
    // must be explicitly ignored or view bodies that call facade lookups
    // track (and mutate) it during render. These five are visibility/activity
    // bookkeeping written only from `set*Visible`/`setAppActive` and read only
    // by `pushEnvironment(refreshSoon:)` and the `hasVisible*` computed
    // properties below (none of which is called from a view body) — no view
    // reads them directly, so tracking would be pure overhead with no upside.
    @ObservationIgnored
    private var unifiedVisibleConsumerIDs: Set<UUID> = []
    @ObservationIgnored
    private var cockpitVisibleConsumerIDs: Set<UUID> = []
    @ObservationIgnored
    private var cockpitWindowVisibleConsumerIDs: Set<UUID> = []
    @ObservationIgnored
    private var appIsActive: Bool = true
    @ObservationIgnored
    private var lastCockpitVisibleAt: Date?

    // Observes the two `@AppStorage`-backed Cockpit preference keys the facade
    // reads (`enabled` / `registryRootOverride`). The pre-@Observable model
    // pushed the environment from those keys' `@AppStorage` `didSet`s; now that
    // they are get-only computed properties over `UserDefaults`, a Preferences
    // toggle no longer reaches the engine on its own. This restores that path
    // by re-pushing the environment whenever either key's value changes (see
    // `FilteredDefaultsObserver` for the tracked-key value-diff prior art).
    @ObservationIgnored
    private let defaultsObserver = FilteredDefaultsObserver(keys: [
        PreferencesKey.Cockpit.codexActiveSessionsEnabled,
        PreferencesKey.Cockpit.codexActiveRegistryRootOverride
    ])
    @ObservationIgnored
    private var defaultsCancellables: Set<AnyCancellable> = []

    private struct SessionLookupCacheEntry {
        var source: SessionSource
        var rawFilePath: String
        var normalizedLogPath: String
        var internalSessionIDHint: String?
        var filenameUUID: String?
        var runtimeSessionIDs: [String]
        var lastAccessTick: UInt64
    }
    // `UnifiedSessionsView` and the cockpit both ask for direct live-presence
    // joins by walking every Claude/OpenCode session during a row rebuild. The
    // old 500-entry LRU was smaller than one real library pass, so a 2k-row
    // rebuild continually evicted and re-sorted its own lookup cache on the
    // main actor. Keep the cache bounded, but large enough to retain one
    // large-library pass (the current real-library profile is ~5.8k indexed
    // sessions) before eviction becomes necessary.
    private static let sessionLookupCacheHardLimit = 8_192
    private static let sessionLookupCacheTargetSize = 6_144
    // `@Observable` tracks all non-ignored stored properties — internal state
    // must be explicitly ignored or view bodies that call facade lookups
    // track (and mutate) it during render. Both of these are mutated inside
    // `lookupCacheEntry(for:)`, which runs synchronously from
    // `presence(for:)`/`liveState(for:)`/`isLive(_:)` — methods views call
    // directly from their `body`. Left tracked, every such call would both
    // (a) register the calling view as an observer of a value that changes
    // on almost every lookup, causing self-inflicted re-render storms, and
    // (b) mutate Observation-tracked state during a view update, which is
    // undefined behavior ("Modifying state during view update").
    @ObservationIgnored
    private var sessionLookupCacheByID: [String: SessionLookupCacheEntry] = [:]
    @ObservationIgnored
    private var sessionLookupAccessTick: UInt64 = 0

    init() {
        // Avoid background activity under `xcodebuild test`.
        guard !AppRuntime.isRunningTests else { return }
        consumeTask = Task { [weak self] in
            guard let self else { return }
            for await emission in self.engine.stream {
                self.apply(emission)
            }
        }
        // Restore the pre-@Observable `@AppStorage` `didSet` path: re-push the
        // environment whenever the enabled/registry-root keys change (a
        // Preferences toggle writes `UserDefaults` externally, which never
        // fired the get-only computed properties' — now nonexistent — didSets).
        defaultsObserver.publisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.pushEnvironment(refreshSoon: true) }
            .store(in: &defaultsCancellables)
        let initialEnvironment = buildEnvironment()
        Task {
            await AppReadyGate.waitUntilReady()
            // Push the real stored environment (enabled / registryRootOverride /
            // hud flags) BEFORE `start()` so a user with the feature disabled
            // never starts ps/lsof/osascript polling: `PresenceEnvironment`
            // defaults `enabled` to `true`, and `start()` -> `startPollingIfNeeded`
            // gates on `environment.enabled`, so an unpushed environment would
            // poll indefinitely on menu-bar-only launches.
            await engine.updateEnvironment(initialEnvironment, refreshSoon: false)
            await engine.start()
        }
    }

    deinit {
        consumeTask?.cancel()
    }

#if DEBUG
    func debugRunManagedCommand(kind: PresenceEngine.ManagedProbeKind = .processDiscovery,
                                executable: URL,
                                arguments: [String],
                                timeout: TimeInterval,
                                generation: UInt64? = nil) async -> Data? {
        await engine.debugRunManagedCommand(
            kind: kind,
            executable: executable,
            arguments: arguments,
            timeout: timeout,
            generation: generation
        )
    }

    func debugPerformanceSnapshot() async -> PresenceEngine.DebugPerformanceSnapshot {
        await engine.debugPerformanceSnapshot()
    }

    /// Test-only entry point for `apply(_:)` (W6 Task 2). Under
    /// `AppRuntime.isRunningTests`, `init()` never starts `engine.stream`
    /// consumption, so tests need a direct way to feed a synthetic
    /// `PresenceEngine.Emission` through the exact same code path the real
    /// stream loop uses, to assert on the resulting property values AND the
    /// three Combine bridge subjects' firing/timing — mirrors the existing
    /// `debugRunManagedCommand`/`debugPerformanceSnapshot` test-hook pattern.
    func debugApply(_ emission: PresenceEngine.Emission) {
        apply(emission)
    }
#endif

    /// Applies one engine emission on the main actor: updates `latestSnapshot`
    /// and the 3 Observation-tracked properties, matching the exact
    /// pre-extraction bump semantics (membership version only bumps on a real
    /// publish; badge version only on a real badge-count change — both
    /// already decided by the engine before it emitted). Each property
    /// reassignment is followed by firing the matching Combine bridge subject
    /// with the new value, in the same order, on the same main-actor call
    /// stack the property write happened on — the subject send is
    /// synchronous, same-thread, immediately-after-the-value-is-visible,
    /// which is the same timing `@Published`'s synthesized `willSet`-driven
    /// emission gave Combine subscribers (both are "fires when this specific
    /// property's value just changed," main actor, no dispatch hop).
    /// `presences` and `activeMembershipVersion` always change together in
    /// this engine (both gated by the single `membershipVersion !=` check
    /// below — the engine bumps `membershipVersion` whenever it republishes
    /// `presences`, never independently), so `presenceUpdates` and
    /// `membershipTicks` fire in the same branch, once per apply, exactly
    /// when the array's content actually changed — not on every apply() call
    /// (an emission the engine chose not to publish never reaches here, and
    /// a badge-only emission does not touch `presences`).
    private func apply(_ emission: PresenceEngine.Emission) {
        let previous = latestSnapshot
        latestSnapshot = emission.snapshot
        lastRefreshAt = Date()
        if emission.snapshot.membershipVersion != previous.membershipVersion {
            presences = emission.snapshot.presences
            activeMembershipVersion = emission.snapshot.membershipVersion
            presenceUpdates.send(presences)
            membershipTicks.send(activeMembershipVersion)
        }
        if emission.snapshot.badgeVersion != previous.badgeVersion {
            subagentBadgeVersion = emission.snapshot.badgeVersion
            badgeTicks.send(subagentBadgeVersion)
        }
    }

    func isActive(_ session: Session) -> Bool {
        guard enabled, supportsLiveSessions(for: session.source) else { return false }
        return liveState(session)?.isActiveWorking == true
    }

    func isLive(_ session: Session) -> Bool {
        guard enabled, supportsLiveSessions(for: session.source) else { return false }
        let lookup = lookupCacheEntry(for: session)
        if latestSnapshot.byLogPath[Self.logLookupKey(source: lookup.source, normalizedPath: lookup.normalizedLogPath)] != nil { return true }
        if presenceForSessionIDLookup(lookup) != nil { return true }
        return false
    }

    func liveState(_ session: Session) -> CodexLiveState? {
        guard enabled, supportsLiveSessions(for: session.source) else { return nil }
        guard let presence = presence(for: session) else { return nil }
        return liveState(for: presence)
    }

    func idleReason(for presence: CodexActivePresence) -> HUDIdleReason? {
        let key = Self.presenceKey(for: presence)
        return latestSnapshot.idleReasonByPresenceKey[key]
    }

    func liveState(for presence: CodexActivePresence) -> CodexLiveState {
        if Self.isAntigravityProcessWithoutTurnState(presence) { return .openIdle }
        let key = Self.presenceKey(for: presence)
        if let cached = latestSnapshot.liveStateByPresenceKey[key] { return cached }
        return Self.heuristicLiveStateFromLogMTime(
            logPath: presence.sessionLogPath,
            sourceFilePath: presence.sourceFilePath,
            now: Date()
        )
    }

    func lastActivityAt(for presence: CodexActivePresence) -> Date? {
        let key = Self.presenceKey(for: presence)
        if let cached = latestSnapshot.lastActivityByPresenceKey[key] { return cached }
        return Self.lastActivityAt(logPath: presence.sessionLogPath, sourceFilePath: presence.sourceFilePath)
    }

    func presence(for session: Session) -> CodexActivePresence? {
        guard supportsLiveSessions(for: session.source) else { return nil }
        let lookup = lookupCacheEntry(for: session)
        if let p = latestSnapshot.byLogPath[Self.logLookupKey(source: lookup.source, normalizedPath: lookup.normalizedLogPath)] { return p }
        if let p = presenceForSessionIDLookup(lookup) { return p }
        return nil
    }

    func revealURL(for session: Session) -> URL? {
        presence(for: session)?.revealURL
    }

    func supportsLiveSessions(for source: SessionSource) -> Bool {
        Self.supportsLiveSessionSource(source)
    }

    func setUnifiedConsumerVisible(_ visible: Bool, consumerID: UUID) {
        guard !AppRuntime.isRunningTests else { return }
        if visible { unifiedVisibleConsumerIDs.insert(consumerID) }
        else { unifiedVisibleConsumerIDs.remove(consumerID) }
        pushEnvironment(refreshSoon: true)
    }

    func setCockpitConsumerVisible(_ visible: Bool, consumerID: UUID) {
        guard !AppRuntime.isRunningTests else { return }
        if visible { cockpitVisibleConsumerIDs.insert(consumerID) }
        else {
            cockpitVisibleConsumerIDs.remove(consumerID)
            cockpitWindowVisibleConsumerIDs.remove(consumerID)
        }
        pushEnvironment(refreshSoon: true)
    }

    func setCockpitWindowVisible(_ visible: Bool, consumerID: UUID) {
        guard !AppRuntime.isRunningTests else { return }
        if visible {
            guard cockpitVisibleConsumerIDs.contains(consumerID) else { return }
            cockpitWindowVisibleConsumerIDs.insert(consumerID)
        } else {
            cockpitWindowVisibleConsumerIDs.remove(consumerID)
        }
        if hasVisibleCockpitWindow {
            lastCockpitVisibleAt = Date()
        }
        pushEnvironment(refreshSoon: true)
    }

    func setAppActive(_ active: Bool) {
        guard !AppRuntime.isRunningTests else { return }
        guard appIsActive != active else { return }
        appIsActive = active
        pushEnvironment(refreshSoon: true)
    }

    private var hasVisibleConsumer: Bool {
        !unifiedVisibleConsumerIDs.isEmpty || !cockpitVisibleConsumerIDs.isEmpty
    }

    private var hasVisibleCockpitConsumer: Bool {
        !cockpitVisibleConsumerIDs.isEmpty
    }

    private var hasVisibleCockpitWindow: Bool {
        !cockpitWindowVisibleConsumerIDs.isEmpty
    }

    /// Builds the current `PresenceEnvironment` from facade (`@AppStorage` +
    /// visibility set) state and pushes it to the engine. This is the single
    /// seam through which every `@AppStorage` `didSet` and visibility/active
    /// setter now flows — replacing what used to be direct instance-state
    /// mutation + `resetStablePollBackoff()`/`armForegroundProbeRamp()`/
    /// `refreshSoon()` calls made straight from those setters. The engine
    /// performs the equivalent backoff-reset/ramp/refreshSoon side effects
    /// internally in `updateEnvironment(_:refreshSoon:)`.
    private func pushEnvironment(refreshSoon: Bool) {
        guard !AppRuntime.isRunningTests else { return }
        let next = buildEnvironment()
        Task { await engine.updateEnvironment(next, refreshSoon: refreshSoon) }
    }

    /// Snapshots the current facade state (`@AppStorage`-backed prefs +
    /// visibility sets + app-active flag) into a `PresenceEnvironment`. Shared
    /// by `pushEnvironment` and `init`'s pre-`start()` push so both build the
    /// environment identically.
    private func buildEnvironment() -> PresenceEnvironment {
        PresenceEnvironment(
            enabled: enabled,
            registryRootOverride: registryRootOverride,
            hudOpen: hudOpen,
            hudPinned: hudPinned,
            appIsActive: appIsActive,
            hasVisibleConsumer: hasVisibleConsumer,
            hasVisibleCockpitConsumer: hasVisibleCockpitConsumer,
            hasVisibleCockpitWindow: hasVisibleCockpitWindow,
            lastCockpitVisibleAt: lastCockpitVisibleAt,
            deferExpensiveProbesUntil: nil
        )
    }

    func refreshNow() {
        guard !AppRuntime.isRunningTests else { return }
        Task { await engine.refreshNow() }
    }

    func deferExpensiveProbesForSelectionOpen(duration: TimeInterval = 2.5) {
        guard !AppRuntime.isRunningTests else { return }
        Task { await engine.deferExpensiveProbesForSelectionOpen(duration: duration) }
    }

    // MARK: - Shared pure helpers (called by PresenceEngine)
    //
    // The poll loop, probe launches, merge/dedup, classify, and publish
    // decision that used to live here (as CodexActiveSessionsModel instance
    // methods, running on the main actor) moved wholesale to `PresenceEngine`
    // (AgentSessions/Services/PresenceEngine.swift) as part of the W6
    // extraction. What remains below this point is:
    //   1. `mergePIDInfos`/`mergePIDInfo` immediately below — pure, `nonisolated
    //      static`, shared between the engine and (transitively) tests.
    //   2. Every other `nonisolated static` function/type from
    //      `supportsLiveSessionSource` onward — parsers, classifiers, cadence
    //      arithmetic, signature diffing, etc. These were NOT moved: ~55
    //      `CodexActiveSessionsRegistryTests` call sites reference them by
    //      exact qualified name (`CodexActiveSessionsModel.foo`), and
    //      `nonisolated static` members are callable from any isolation
    //      domain, so `PresenceEngine` calls them directly with zero
    //      duplication instead of the pure logic being copied into the actor.

    // Internal (not private): called by PresenceEngine.
    nonisolated static func mergePIDInfos(_ lhs: [Int: LsofPIDInfo], with rhs: [Int: LsofPIDInfo]) -> [Int: LsofPIDInfo] {
        var merged = lhs
        for (pid, info) in rhs {
            if let existing = merged[pid] {
                merged[pid] = mergePIDInfo(existing, info)
            } else {
                merged[pid] = info
            }
        }
        return merged
    }

    nonisolated private static func mergePIDInfo(_ existing: LsofPIDInfo, _ incoming: LsofPIDInfo) -> LsofPIDInfo {
        let preferredSessionLogPath: String?
        let preferredSessionID: String?
        let preferredSessionLogFD: Int
        if incoming.sessionLogFD < existing.sessionLogFD {
            preferredSessionLogPath = incoming.sessionLogPath
            preferredSessionID = incoming.sessionID
            preferredSessionLogFD = incoming.sessionLogFD
        } else {
            preferredSessionLogPath = existing.sessionLogPath
            preferredSessionID = existing.sessionID
            preferredSessionLogFD = existing.sessionLogFD
        }

        var openSessionLogPaths = existing.openSessionLogPaths
        for path in incoming.openSessionLogPaths where !openSessionLogPaths.contains(path) {
            openSessionLogPaths.append(path)
        }

        return LsofPIDInfo(
            pid: incoming.pid,
            cwd: incoming.cwd ?? existing.cwd,
            tty: incoming.tty ?? existing.tty,
            sessionID: preferredSessionID,
            sessionLogPath: preferredSessionLogPath,
            sessionLogFD: preferredSessionLogFD,
            openSessionLogPaths: openSessionLogPaths,
            termProgram: incoming.termProgram ?? existing.termProgram,
            itermSessionId: incoming.itermSessionId ?? existing.itermSessionId
        )
    }

    nonisolated private static func supportsLiveSessionSource(_ source: SessionSource) -> Bool {
        switch source {
        case .codex, .claude, .antigravity, .opencode:
            return true
        default:
            return false
        }
    }

    // Internal (not private): called by PresenceEngine, which lives in a
    // separate file after the W6 extraction.
    nonisolated static func filterSupportedPresences(_ presences: [CodexActivePresence]) -> [CodexActivePresence] {
        presences.filter { supportsLiveSessionSource($0.source) }
    }

    // MARK: - Loading

    nonisolated static func loadPresences(from root: URL,
                                          decoder: JSONDecoder,
                                          now: Date,
                                          ttl: TimeInterval) -> [CodexActivePresence] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return []
        }

        var out: [CodexActivePresence] = []
        for url in items {
            if removeAbandonedOpenCodeTemporaryFile(url, now: now) { continue }
            guard url.pathExtension.lowercased() == "json" else { continue }
            guard let data = try? Data(contentsOf: url) else { continue }
            guard var p = try? decoder.decode(CodexActivePresence.self, from: data) else { continue }
            p.sourceFilePath = url.path
            if removeAbandonedOpenCodeTUIFile(p, at: url, now: now) { continue }
            if p.isStale(now: now, ttl: ttl) { continue }
            if p.source == .opencode, p.publisher == "agent-sessions-opencode-tui" {
                guard p.liveStateHint != nil, let lastSeenAt = p.lastSeenAt, now.timeIntervalSince(lastSeenAt) <= 5,
                      let pid = p.pid, pid > 1, pid <= Int(Int32.max), kill(Int32(pid), 0) == 0 else { continue }
            }
            out.append(p)
        }
        return out
    }

    /// The bundled TUI integration deletes its file on a clean exit only. A killed
    /// or crashed client leaves it behind, so the reader removes files that are
    /// provably abandoned: the publishing process is gone, or it stopped writing
    /// long ago. Only that integration's own files are ever removed.
    /// A live client rewrites its file every second, so after sleep it is recreated
    /// at once even if this removed it.
    nonisolated static let abandonedOpenCodeTUIFileAge: TimeInterval = 10 * 60

    nonisolated static func removeAbandonedOpenCodeTUIFile(_ presence: CodexActivePresence,
                                                           at url: URL, now: Date) -> Bool {
        guard presence.source == .opencode, presence.publisher == "agent-sessions-opencode-tui",
              url.lastPathComponent.hasPrefix("opencode-tui-") else { return false }
        let processGone: Bool = {
            guard let pid = presence.pid, pid > 1, pid <= Int(Int32.max) else { return true }
            return kill(Int32(pid), 0) != 0 && errno == ESRCH
        }()
        let silent = presence.lastSeenAt.map { now.timeIntervalSince($0) > abandonedOpenCodeTUIFileAge } ?? true
        guard processGone || silent else { return false }
        try? FileManager.default.removeItem(at: url)
        return true
    }

    nonisolated static func removeAbandonedOpenCodeTemporaryFile(_ url: URL, now: Date) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix("opencode-tui-"), name.hasSuffix(".json.tmp"),
              let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              now.timeIntervalSince(modifiedAt) > abandonedOpenCodeTUIFileAge else { return false }
        try? FileManager.default.removeItem(at: url)
        return true
    }

    // MARK: - Helpers

    // Internal (not private): called by PresenceEngine.
    nonisolated static func merge(_ existing: CodexActivePresence?, _ incoming: CodexActivePresence) -> CodexActivePresence {
        guard let existing else { return incoming }

        let ta = existing.lastSeenAt ?? .distantPast
        let tb = incoming.lastSeenAt ?? .distantPast
        let winner = tb >= ta ? incoming : existing
        let loser = tb >= ta ? existing : incoming

        var merged = winner

        func prefer(_ a: String?, _ b: String?) -> String? {
            if let a, !a.isEmpty { return a }
            if let b, !b.isEmpty { return b }
            return nil
        }

        merged.publisher = prefer(merged.publisher, loser.publisher)
        merged.kind = prefer(merged.kind, loser.kind)
        merged.source = winner.source
        merged.sessionId = prefer(merged.sessionId, loser.sessionId)
        merged.sessionLogPath = prefer(merged.sessionLogPath, loser.sessionLogPath)
        merged.workspaceRoot = prefer(merged.workspaceRoot, loser.workspaceRoot)
        merged.pid = merged.pid ?? loser.pid
        merged.tty = prefer(merged.tty, loser.tty)
        merged.startedAt = merged.startedAt ?? loser.startedAt
        merged.lastSeenAt = max(ta, tb)
        merged.sourceFilePath = prefer(merged.sourceFilePath, loser.sourceFilePath)
        if merged.liveStateHint != .activeWorking, loser.liveStateHint == .activeWorking {
            merged.liveStateHint = .activeWorking
        } else if merged.liveStateHint == nil {
            merged.liveStateHint = loser.liveStateHint
        }

        if merged.terminal == nil { merged.terminal = loser.terminal }
        if var t = merged.terminal {
            let other = loser.terminal
            t.termProgram = prefer(t.termProgram, other?.termProgram)
            t.itermSessionId = prefer(t.itermSessionId, other?.itermSessionId)
            t.revealUrl = prefer(t.revealUrl, other?.revealUrl)
            t.tabTitle = prefer(t.tabTitle, other?.tabTitle)
            merged.terminal = t
        }

        return merged
    }

    private static func parsePath(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
    }

    // Internal (not private): called by PresenceEngine.
    nonisolated static func normalizedTTY(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/dev/") { return trimmed }
        if trimmed.hasPrefix("dev/") { return "/" + trimmed }
        return "/dev/\(trimmed)"
    }

    nonisolated static func coalescePresencesByTTY(_ presences: [CodexActivePresence]) -> [CodexActivePresence] {
        var byTTYIdentity: [String: CodexActivePresence] = [:]
        var withoutTTY: [CodexActivePresence] = []
        withoutTTY.reserveCapacity(presences.count)

        for presence in presences {
            guard let tty = normalizedTTY(presence.tty) else {
                withoutTTY.append(presence)
                continue
            }
            var normalized = presence
            normalized.tty = tty
            let identity = coalesceIdentity(for: normalized)
            let key = "\(tty)|\(identity)"
            byTTYIdentity[key] = merge(byTTYIdentity[key], normalized)
        }

        var out = Array(byTTYIdentity.values)
        out.append(contentsOf: withoutTTY)
        return out
    }

    nonisolated private static func coalesceIdentity(for presence: CodexActivePresence) -> String {
        if let sid = presence.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sid.isEmpty {
            return sessionLookupKey(source: presence.source, sessionId: sid)
        }
        if let log = presence.sessionLogPath, !log.isEmpty {
            let normalized = normalizePath(log)
            if !normalized.isEmpty { return logLookupKey(source: presence.source, normalizedPath: normalized) }
        }
        if let src = presence.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !src.isEmpty {
            let normalized = normalizePath(src)
            if !normalized.isEmpty { return "\(presence.source.rawValue)|src:\(normalized)" }
        }
        if let pid = presence.pid {
            return "\(presence.source.rawValue)|pid:\(pid)"
        }
        return "\(presence.source.rawValue)|tty-only"
    }

    nonisolated static func reconcileFallbackPresences(_ fallbackPresences: [CodexActivePresence],
                                                       into baseUI: [CodexActivePresence]) -> [CodexActivePresence] {
        var ui = baseUI
        var ttyIndex: [String: Int] = [:]
        ttyIndex.reserveCapacity(ui.count)

        for (idx, presence) in ui.enumerated() {
            if let tty = normalizedTTY(presence.tty) {
                let key = "\(presence.source.rawValue)|\(tty)"
                if ttyIndex[key] == nil {
                    ttyIndex[key] = idx
                }
            }
        }

        for fallback in fallbackPresences {
            if shouldMergeTTYOnlyITermFallback(fallback),
               let tty = normalizedTTY(fallback.tty),
               let idx = ttyIndex["\(fallback.source.rawValue)|\(tty)"] {
                ui[idx] = merge(ui[idx], fallback)
                continue
            }

            let newIndex = ui.count
            ui.append(fallback)
            if let tty = normalizedTTY(fallback.tty),
               ttyIndex["\(fallback.source.rawValue)|\(tty)"] == nil {
                ttyIndex["\(fallback.source.rawValue)|\(tty)"] = newIndex
            }
        }

        return ui
    }

    nonisolated private static func shouldMergeTTYOnlyITermFallback(_ presence: CodexActivePresence) -> Bool {
        guard (presence.publisher ?? "") == "agent-sessions-iterm" else { return false }
        guard normalizedTTY(presence.tty) != nil else { return false }

        if let sid = presence.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            return false
        }
        if let log = presence.sessionLogPath?.trimmingCharacters(in: .whitespacesAndNewlines), !log.isEmpty {
            return false
        }
        if let src = presence.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
            return false
        }
        if presence.pid != nil {
            return false
        }
        return true
    }

    nonisolated static func presenceKey(for presence: CodexActivePresence) -> String {
        if let log = presence.sessionLogPath, !log.isEmpty {
            let normalized = normalizePath(log)
            if !normalized.isEmpty { return logLookupKey(source: presence.source, normalizedPath: normalized) }
        }
        if let sid = presence.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sid.isEmpty { return sessionLookupKey(source: presence.source, sessionId: sid) }
        if let src = presence.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !src.isEmpty { return "\(presence.source.rawValue)|src:\(src)" }
        if let pid = presence.pid { return "\(presence.source.rawValue)|pid:\(pid)" }
        if let tty = normalizedTTY(presence.tty) { return "\(presence.source.rawValue)|tty:\(tty)" }
        return "unknown"
    }

    nonisolated static func logLookupKey(source: SessionSource, normalizedPath: String) -> String {
        "\(source.rawValue)|log:\(normalizedPath)"
    }

    nonisolated static func sessionLookupKey(source: SessionSource, sessionId: String) -> String {
        "\(source.rawValue)|sid:\(sessionId)"
    }

    nonisolated static func liveSessionIDCandidates(for session: Session) -> [String] {
        func cleaned(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var out: [String] = []
        out.reserveCapacity(3)

        func appendUnique(_ raw: String?) {
            guard let value = cleaned(raw), !out.contains(value) else { return }
            out.append(value)
        }

        switch session.source {
        case .codex:
            appendUnique(session.codexInternalSessionIDHint)
            appendUnique(session.codexFilenameUUID)
        case .claude:
            appendUnique(session.codexInternalSessionIDHint)
            appendUnique(extractSessionID(fromLogPath: session.filePath, source: .claude))
        case .opencode:
            appendUnique(session.id)
            // SQLite rows share opencode.db; only legacy session filenames add an ID.
            if session.filePath != "opencode.db", !session.filePath.hasSuffix("/opencode.db") {
                appendUnique(extractSessionID(fromLogPath: session.filePath, source: .opencode))
            }
        default:
            appendUnique(session.id)
        }

        return out
    }

    nonisolated static func activeSubagentCounts(
        presences: [CodexActivePresence],
        sessionsByLogPath: [String: Session],
        now: Date,
        recentWriteWindow: TimeInterval = subagentRecentWriteWindow,
        codexRuntimeStateDBURL: URL? = nil
    ) -> [String: Int] {
        let cutoff = now.addingTimeInterval(-recentWriteWindow)
        let fm = FileManager.default
        var counts: [String: Int] = [:]
        let codexRuntimeSnapshot = codexOpenSubagentSnapshot(stateDBURL: codexRuntimeStateDBURL)

        for presence in presences where presence.source == .claude {
            guard let logPath = presence.sessionLogPath else { continue }
            guard let parentRef = activeSubagentSessionRef(
                forLogPath: logPath,
                source: .claude,
                sessionsByLogPath: sessionsByLogPath
            ) else {
                continue
            }

            let logURL = URL(fileURLWithPath: logPath)
            let subagentsDir = logURL
                .deletingLastPathComponent()
                .appendingPathComponent(logURL.deletingPathExtension().lastPathComponent)
                .appendingPathComponent("subagents")
            guard fm.fileExists(atPath: subagentsDir.path) else { continue }
            guard let contents = try? fm.contentsOfDirectory(
                at: subagentsDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: .skipsHiddenFiles
            ) else { continue }

            let activeCount = contents.reduce(into: 0) { partialResult, file in
                guard file.pathExtension == "jsonl" else { return }
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let mtime, mtime > cutoff {
                    partialResult += 1
                }
            }
            if activeCount > 0 {
                for key in parentRef.lookupKeys {
                    counts[key] = max(counts[key] ?? 0, activeCount)
                }
            }
        }

        for presence in presences where presence.source == .codex {
            let resolved = resolveCodexSubagentPresence(presence, sessionsByLogPath: sessionsByLogPath)
            let runtimeKeys = resolved.runtimeLookupIDs
            if codexRuntimeSnapshot.isAvailable {
                let activeCount = runtimeKeys.compactMap { codexRuntimeSnapshot.countsByParentThreadID[$0] }.max() ?? 0
                if activeCount > 0 {
                    let lookupKeys = resolved.parentRef?.lookupKeys ?? runtimeKeys
                    for key in lookupKeys {
                        counts[key] = max(counts[key] ?? 0, activeCount)
                    }
                }
                continue
            }

            guard resolved.resolvedPaths.count > 1 else { continue }
            let fallbackParentRef = resolved.parentRef
            guard let fallbackParentRef else { continue }

            let parentIDs = Set(fallbackParentRef.runtimeIDs)
            var activeCount = 0

            for resolvedPath in resolved.resolvedPaths {
                guard let childRef = resolvedPath.ref else { continue }
                if !fallbackParentRef.sessionID.isEmpty, childRef.sessionID == fallbackParentRef.sessionID { continue }
                guard let rawParentID = childRef.parentSessionID, parentIDs.contains(rawParentID) else { continue }
                let mtime = modificationDateForPath(resolvedPath.path) ?? .distantPast
                if mtime > cutoff {
                    activeCount += 1
                }
            }

            if activeCount > 0 {
                for key in fallbackParentRef.lookupKeys {
                    counts[key] = max(counts[key] ?? 0, activeCount)
                }
            }
        }

        for presence in presences where presence.source == .opencode {
            let uniquePaths = uniqueSessionLogPaths(from: presence.openSessionLogPaths)
            guard uniquePaths.count > 1 else { continue }

            let resolvedPaths = uniquePaths.map { path in
                (
                    path: path,
                    ref: activeSubagentSessionRef(
                        forLogPath: path,
                        source: presence.source,
                        sessionsByLogPath: sessionsByLogPath
                    )
                )
            }

            let parentRef = resolvedPaths.first(where: { $0.ref?.parentSessionID == nil })?.ref
                ?? presence.sessionLogPath.flatMap {
                    activeSubagentSessionRef(
                        forLogPath: $0,
                        source: presence.source,
                        sessionsByLogPath: sessionsByLogPath
                    )
                }
            guard let parentRef else { continue }

            let parentIDs = Set(parentRef.runtimeIDs)
            var activeCount = 0

            for resolved in resolvedPaths {
                guard let childRef = resolved.ref else { continue }
                if !parentRef.sessionID.isEmpty, childRef.sessionID == parentRef.sessionID { continue }
                guard let rawParentID = childRef.parentSessionID, parentIDs.contains(rawParentID) else { continue }
                let mtime = modificationDateForPath(resolved.path) ?? .distantPast
                if mtime > cutoff {
                    activeCount += 1
                }
            }

            if activeCount > 0 {
                for key in parentRef.lookupKeys {
                    counts[key] = max(counts[key] ?? 0, activeCount)
                }
            }
        }

        return counts
    }

    private struct CodexOpenSubagentSnapshot {
        let isAvailable: Bool
        let countsByParentThreadID: [String: Int]
    }

    private struct CodexRuntimeOpenSubagentEdge {
        let parentThreadID: String
        let childThreadID: String
    }

    nonisolated private static func codexOpenSubagentSnapshot(stateDBURL: URL? = nil) -> CodexOpenSubagentSnapshot {
        guard let dbURL = resolvedCodexRuntimeStateDBURL(explicitURL: stateDBURL) else {
            return CodexOpenSubagentSnapshot(isAvailable: false, countsByParentThreadID: [:])
        }
        guard let edges = readCodexRuntimeOpenSubagentEdges(from: dbURL) else {
            return CodexOpenSubagentSnapshot(isAvailable: false, countsByParentThreadID: [:])
        }
        var counts: [String: Int] = [:]
        for edge in edges {
            let parentThreadID = cleanedSessionIdentifier(edge.parentThreadID) ?? edge.parentThreadID
            counts[parentThreadID, default: 0] += 1
        }
        return CodexOpenSubagentSnapshot(isAvailable: true, countsByParentThreadID: counts)
    }

    // Internal (not private): called by PresenceEngine.
    nonisolated static func runtimeCodexSubagentCountsByPresenceKey(presences: [CodexActivePresence],
                                                                     stateDBURL: URL? = nil) -> [String: Int] {
        let runtimeSnapshot = codexOpenSubagentSnapshot(stateDBURL: stateDBURL)
        guard runtimeSnapshot.isAvailable else { return [:] }

        var countsByPresenceKey: [String: Int] = [:]
        for presence in presences where presence.source == .codex {
            // This path only needs runtime thread IDs for badge counts. It runs
            // after `runtimeSnapshot.isAvailable`, so session log path fallback is
            // intentionally skipped here.
            let runtimeIDs = resolveCodexSubagentPresence(presence, sessionsByLogPath: [:]).runtimeLookupIDs
            guard !runtimeIDs.isEmpty else { continue }
            let activeCount = runtimeIDs.compactMap { runtimeSnapshot.countsByParentThreadID[$0] }.max() ?? 0
            guard activeCount > 0 else { continue }
            countsByPresenceKey[presenceKey(for: presence)] = activeCount
        }
        return countsByPresenceKey
    }

    nonisolated private static func resolvedCodexRuntimeStateDBURL(explicitURL: URL?) -> URL? {
        if let explicitURL { return explicitURL }
        for codexRoot in codexRuntimeRoots() {
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: codexRoot,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            let newestStateDB = urls
                .filter { url in
                    let name = url.lastPathComponent
                    return name.hasPrefix("state_") && name.hasSuffix(".sqlite")
                }
                .sorted { lhs, rhs in
                    let leftDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    let rightDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    if leftDate != rightDate { return leftDate > rightDate }
                    return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedDescending
                }
                .first
            if let newestStateDB {
                return newestStateDB
            }
        }
        return nil
    }

    nonisolated private static func codexRuntimeRoots() -> [URL] {
        var candidates: [URL] = []

        if let sessionsOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.codexSessionsRootOverride),
           let sessionsURL = parseNonisolatedPath(sessionsOverride) {
            candidates.append(sessionsURL.deletingLastPathComponent())
        }

        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"],
           let envURL = parseNonisolatedPath(env) {
            candidates.append(envURL)
        }

        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true))
        var roots: [URL] = []
        var seen: Set<String> = []
        for url in candidates {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                roots.append(url)
            }
        }
        return roots
    }

    nonisolated private static func parseNonisolatedPath(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
    }

    nonisolated private static func readCodexRuntimeOpenSubagentEdges(from dbURL: URL) -> [CodexRuntimeOpenSubagentEdge]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = """
            SELECT parent_thread_id, child_thread_id
            FROM thread_spawn_edges
            WHERE status = 'open';
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var edges: [CodexRuntimeOpenSubagentEdge] = []
        var stepResult = sqlite3_step(stmt)
        while stepResult == SQLITE_ROW {
            let parentThreadID = textColumn(stmt, 0)
            let childThreadID = textColumn(stmt, 1)
            if !parentThreadID.isEmpty, !childThreadID.isEmpty {
                edges.append(CodexRuntimeOpenSubagentEdge(
                    parentThreadID: parentThreadID,
                    childThreadID: childThreadID
                ))
            }
            stepResult = sqlite3_step(stmt)
        }
        guard stepResult == SQLITE_DONE else { return nil }
        return edges
    }

    nonisolated private static func textColumn(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    nonisolated private static func cleanedSessionIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    nonisolated private static func sessionForLogPath(_ rawPath: String,
                                                      source: SessionSource,
                                                      sessionsByLogPath: [String: Session]) -> Session? {
        let normalizedPath = normalizePath(rawPath)
        guard !normalizedPath.isEmpty else { return nil }
        let key = logLookupKey(source: source, normalizedPath: normalizedPath)
        return sessionsByLogPath[key]
    }

    private struct ActiveSubagentSessionRef {
        let sessionID: String
        let parentSessionID: String?
        let lookupKeys: [String]
        let runtimeIDs: [String]
    }

    private typealias ResolvedActiveSubagentPath = (path: String, ref: ActiveSubagentSessionRef?)

    private struct CodexSubagentPresenceResolution {
        let resolvedPaths: [ResolvedActiveSubagentPath]
        let parentRef: ActiveSubagentSessionRef?
        let runtimeLookupIDs: [String]
    }

    nonisolated private static func resolveCodexSubagentPresence(_ presence: CodexActivePresence,
                                                                 sessionsByLogPath: [String: Session]) -> CodexSubagentPresenceResolution {
        let primaryRef = presence.sessionLogPath.flatMap {
            activeSubagentSessionRef(
                forLogPath: $0,
                source: .codex,
                sessionsByLogPath: sessionsByLogPath
            )
        }
        var candidatePaths = presence.openSessionLogPaths
        if let primaryPath = presence.sessionLogPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !primaryPath.isEmpty {
            candidatePaths.insert(primaryPath, at: 0)
        }

        let uniquePaths = uniqueSessionLogPaths(from: candidatePaths)
        let resolvedPaths: [ResolvedActiveSubagentPath] = uniquePaths.map { path in
            (
                path: path,
                ref: activeSubagentSessionRef(
                    forLogPath: path,
                    source: .codex,
                    sessionsByLogPath: sessionsByLogPath
                )
            )
        }

        let parentRef = resolvedPaths.first(where: { $0.ref?.parentSessionID == nil })?.ref
            ?? primaryRef
        let runtimeKeyCandidates = parentRef?.runtimeIDs
            ?? [presence.sessionId, presence.sessionLogPath.flatMap {
                extractSessionID(fromLogPath: $0, source: .codex)
            }].compactMap { $0 }
        let runtimeLookupIDs = Array(Set(runtimeKeyCandidates.compactMap { cleanedSessionIdentifier($0) }))

        return CodexSubagentPresenceResolution(
            resolvedPaths: resolvedPaths,
            parentRef: parentRef,
            runtimeLookupIDs: runtimeLookupIDs
        )
    }

    nonisolated private static func activeSubagentSessionRef(forLogPath rawPath: String,
                                                             source: SessionSource,
                                                             sessionsByLogPath: [String: Session]) -> ActiveSubagentSessionRef? {
        if let session = sessionForLogPath(rawPath, source: source, sessionsByLogPath: sessionsByLogPath) {
            let runtimeIDs = liveSessionIDCandidates(for: session)
            let lookupKeys = Array(Set([session.id] + runtimeIDs))
            return ActiveSubagentSessionRef(
                sessionID: session.id,
                parentSessionID: session.parentSessionID,
                lookupKeys: lookupKeys,
                runtimeIDs: runtimeIDs.isEmpty ? [session.id] : runtimeIDs
            )
        }

        guard let parsed = parseActiveSubagentSessionMeta(fromLogPath: rawPath, source: source) else {
            return nil
        }
        let runtimeIDs = Array(Set([parsed.runtimeSessionID, extractSessionID(fromLogPath: rawPath, source: source)].compactMap { $0 }))
        let lookupKeys = runtimeIDs
        return ActiveSubagentSessionRef(
            sessionID: parsed.runtimeSessionID,
            parentSessionID: parsed.parentSessionID,
            lookupKeys: lookupKeys,
            runtimeIDs: runtimeIDs.isEmpty ? [parsed.runtimeSessionID] : runtimeIDs
        )
    }

    private struct ParsedActiveSubagentSessionMeta {
        let runtimeSessionID: String
        let parentSessionID: String?
    }

    nonisolated private static func parseActiveSubagentSessionMeta(fromLogPath rawPath: String,
                                                                   source: SessionSource) -> ParsedActiveSubagentSessionMeta? {
        guard source == .codex || source == .opencode else { return nil }
        let reader = JSONLReader(url: URL(fileURLWithPath: rawPath))
        var parsed: ParsedActiveSubagentSessionMeta?
        _ = try? reader.forEachLineWhile { line in
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String,
                  type == "session_meta",
                  let payload = obj["payload"] as? [String: Any] else {
                return true
            }

            let runtimeSessionID = (payload["id"] as? String)
                ?? (payload["session_id"] as? String)
                ?? (obj["session_id"] as? String)
            guard let runtimeSessionID, !runtimeSessionID.isEmpty else { return false }

            var parentSessionID: String?
            if let sourceMeta = payload["source"] as? [String: Any],
               let subagentInfo = sourceMeta["subagent"] {
                if let subDict = subagentInfo as? [String: Any],
                   let threadSpawn = subDict["thread_spawn"] as? [String: Any] {
                    parentSessionID = threadSpawn["parent_thread_id"] as? String
                }
                if parentSessionID == nil {
                    // Newer Codex builds (0.145+) also stamp the parent link at
                    // payload top level; guardian rollouts
                    // ({"subagent":{"other":"guardian"}}) have ONLY this form.
                    // Kept identical to SessionIndexer's two parse blocks so a
                    // running subagent is attributed here exactly as the indexed
                    // session list nests it.
                    parentSessionID = payload["parent_thread_id"] as? String
                }
            }

            parsed = ParsedActiveSubagentSessionMeta(
                runtimeSessionID: runtimeSessionID,
                parentSessionID: parentSessionID
            )
            return false
        }
        return parsed
    }

    nonisolated private static func uniqueSessionLogPaths(from rawPaths: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        out.reserveCapacity(rawPaths.count)
        for rawPath in rawPaths {
            let normalizedPath = normalizePath(rawPath)
            guard !normalizedPath.isEmpty else { continue }
            if seen.insert(normalizedPath).inserted {
                out.append(rawPath)
            }
        }
        return out
    }

    nonisolated static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let key = trimmed as NSString
        if let cached = normalizedPathCache.object(forKey: key) {
#if DEBUG
            recordNormalizedPathCacheLookup(hit: true)
#endif
            return cached as String
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        // Preserve symlink-aware canonicalization so registry/session paths join even when roots differ
        // (for example /var/... vs /private/var/...).
        let normalized = URL(fileURLWithPath: expanded, isDirectory: false).standardizedFileURL.path
        normalizedPathCache.setObject(normalized as NSString, forKey: key)
#if DEBUG
        recordNormalizedPathCacheLookup(hit: false)
#endif
        return normalized
    }

    private func lookupCacheEntry(for session: Session) -> SessionLookupCacheEntry {
        let internalSessionIDHint = Self.nonEmptySessionID(session.codexInternalSessionIDHint)
        let runtimeSessionIDs = Self.liveSessionIDCandidates(for: session)
        let accessTick = nextSessionLookupAccessTick()
        if var cached = sessionLookupCacheByID[session.id],
           cached.source == session.source,
           cached.rawFilePath == session.filePath,
           cached.internalSessionIDHint == internalSessionIDHint,
           cached.runtimeSessionIDs == runtimeSessionIDs {
            cached.lastAccessTick = accessTick
            sessionLookupCacheByID[session.id] = cached
            return cached
        }
        let fresh = SessionLookupCacheEntry(
            source: session.source,
            rawFilePath: session.filePath,
            normalizedLogPath: Self.normalizePath(session.filePath),
            internalSessionIDHint: internalSessionIDHint,
            filenameUUID: session.codexFilenameUUID,
            runtimeSessionIDs: runtimeSessionIDs,
            lastAccessTick: accessTick
        )
        sessionLookupCacheByID[session.id] = fresh
        pruneSessionLookupCacheIfNeeded()
        return fresh
    }

    private func nextSessionLookupAccessTick() -> UInt64 {
        sessionLookupAccessTick &+= 1
        return sessionLookupAccessTick
    }

    private func pruneSessionLookupCacheIfNeeded() {
        guard sessionLookupCacheByID.count > Self.sessionLookupCacheHardLimit else { return }
        let removeCount = sessionLookupCacheByID.count - Self.sessionLookupCacheTargetSize
        guard removeCount > 0 else { return }
        let idsToRemove = sessionLookupCacheByID
            .sorted { lhs, rhs in
                if lhs.value.lastAccessTick == rhs.value.lastAccessTick {
                    return lhs.key < rhs.key
                }
                return lhs.value.lastAccessTick < rhs.value.lastAccessTick
            }
            .prefix(removeCount)
            .map(\.key)
        for id in idsToRemove {
            sessionLookupCacheByID.removeValue(forKey: id)
        }
    }

    private static func nonEmptySessionID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func presenceForSessionIDLookup(_ lookup: SessionLookupCacheEntry) -> CodexActivePresence? {
        if lookup.source == .antigravity, lookup.normalizedLogPath.hasSuffix(".jsonl") { return nil }
        for id in lookup.runtimeSessionIDs {
            if let p = latestSnapshot.bySessionID[Self.sessionLookupKey(source: lookup.source, sessionId: id)] {
                return p
            }
        }
        return nil
    }

    nonisolated static func effectivePollIntervalSeconds(appIsActive: Bool,
                                                         hasVisibleConsumer: Bool,
                                                         isCockpitVisible: Bool,
                                                         isPinnedCockpitVisible: Bool) -> TimeInterval {
        guard appIsActive else {
            if isPinnedCockpitVisible || isCockpitVisible {
                return Self.pinnedBackgroundPollInterval
            }
            return Self.backgroundPollInterval
        }
        return hasVisibleConsumer ? Self.defaultPollInterval : Self.backgroundPollInterval
    }

    nonisolated static func shouldProbeITermSessions(appIsActive: Bool,
                                                     hasVisibleConsumer: Bool,
                                                     isCockpitVisible: Bool,
                                                     isPinnedCockpitVisible: Bool) -> Bool {
        guard hasVisibleConsumer else { return false }
        return appIsActive || isPinnedCockpitVisible || isCockpitVisible
    }

    nonisolated static func effectiveStableBackoffPollInterval(baseInterval: TimeInterval,
                                                               consecutiveStableCycles: Int,
                                                               appIsActive: Bool,
                                                               isCockpitVisible: Bool,
                                                               isPinnedCockpitVisible: Bool) -> TimeInterval {
        guard !appIsActive, (isPinnedCockpitVisible || isCockpitVisible) else { return baseInterval }
        guard consecutiveStableCycles >= Self.stableBackoffActivationCycles else { return baseInterval }
        return max(
            Self.stablePinnedBackgroundPollInterval,
            baseInterval
        )
    }

    nonisolated static func shouldResetStablePollBackoff(membershipChanged: Bool,
                                                         liveStateChanged: Bool,
                                                         metadataChanged: Bool) -> Bool {
        membershipChanged || liveStateChanged || metadataChanged
    }

    nonisolated static func nextITermProbeBudget(resumeIndex: Int?) -> (budget: Int, nextResumeIndex: Int?) {
        guard let resumeIndex else {
            return (Self.steadyStateITermProbeBudget, nil)
        }
        guard !Self.resumeProbeBudgets.isEmpty else {
            return (Self.steadyStateITermProbeBudget, nil)
        }
        let bounded = max(0, min(resumeIndex, Self.resumeProbeBudgets.count - 1))
        let budget = Self.resumeProbeBudgets[bounded]
        let next: Int? = (bounded + 1 < Self.resumeProbeBudgets.count) ? (bounded + 1) : nil
        return (budget, next)
    }

    nonisolated static func selectRoundRobinKeys(sortedKeys: [String],
                                                 start: Int,
                                                 budget: Int) -> (selected: [String], nextCursor: Int) {
        guard !sortedKeys.isEmpty else { return ([], 0) }
        let normalizedBudget = max(1, budget)
        let cappedBudget = min(sortedKeys.count, normalizedBudget)
        var out: [String] = []
        out.reserveCapacity(cappedBudget)

        let startIndex = ((start % sortedKeys.count) + sortedKeys.count) % sortedKeys.count
        for offset in 0..<cappedBudget {
            let index = (startIndex + offset) % sortedKeys.count
            out.append(sortedKeys[index])
        }
        let next = (startIndex + cappedBudget) % sortedKeys.count
        return (out, next)
    }

    nonisolated static func selectPinnedBackgroundITermProbeKeys(sortedCandidateKeys: [String],
                                                                 previousLiveStates: [String: CodexLiveState],
                                                                 waitingBudget: Int,
                                                                 start: Int) -> (selected: [String], nextCursor: Int) {
        guard !sortedCandidateKeys.isEmpty else { return ([], 0) }

        let activeKeys = sortedCandidateKeys.filter { previousLiveStates[$0] == .activeWorking }
        let waitingKeys = sortedCandidateKeys.filter { previousLiveStates[$0] != .activeWorking }
        guard !waitingKeys.isEmpty else { return (activeKeys, 0) }

        let waitingSelection = selectRoundRobinKeys(
            sortedKeys: waitingKeys,
            start: start,
            budget: waitingBudget
        )
        return (activeKeys + waitingSelection.selected, waitingSelection.nextCursor)
    }

    nonisolated static func itermProbeCandidateKeys(for presences: [CodexActivePresence]) -> [String] {
        var out: [String] = []
        out.reserveCapacity(presences.count)
        for presence in presences {
            guard presence.source == .codex || presence.source == .claude || presence.source == .antigravity || presence.source == .opencode else { continue }
            guard canAttemptITerm2TailProbe(
                itermSessionId: presence.terminal?.itermSessionId,
                tty: presence.tty,
                termProgram: presence.terminal?.termProgram
            ) else { continue }
            let key = presenceKey(for: presence)
            if key == "unknown" { continue }
            out.append(key)
        }
        return out
    }

    nonisolated static func shouldSuppressTransientEmptyPublish(ui: [CodexActivePresence],
                                                                cockpitVisible: Bool,
                                                                cockpitRecentlyVisible: Bool = false,
                                                                didProbeProcesses: Bool,
                                                                didProbeITerm: Bool,
                                                                registryHadPresences: Bool) -> Bool {
        guard cockpitVisible || cockpitRecentlyVisible else { return false }
        guard ui.isEmpty else { return false }
        guard !registryHadPresences else { return true }
        return !(didProbeProcesses && didProbeITerm)
    }

    /// Supplementary suppression: when presences transition from non-empty to empty
    /// while the cockpit is visible, suppress for a few cycles to ride out transient
    /// probe failures (lsof timing, AppleScript timeout, registry I/O race).
    /// Unlike `resetStablePollBackoff()`, the cycle counter is intentionally NOT
    /// reset during visibility or activation transitions — those are exactly the
    /// moments where transient empty results are most likely.
    nonisolated static func shouldSuppressEmptyTransition(
        uiIsEmpty: Bool,
        hadPreviouslyPublishedPresences: Bool,
        cockpitIsOrWasVisible: Bool,
        consecutiveSuppressedCycles: Int,
        maxSuppressedCycles: Int = 3
    ) -> Bool {
        guard uiIsEmpty else { return false }
        guard hadPreviouslyPublishedPresences else { return false }
        guard cockpitIsOrWasVisible else { return false }
        return consecutiveSuppressedCycles < maxSuppressedCycles
    }

    /// When the iTerm probe ran but returned empty title maps (transient AppleScript
    /// failure), fall back to preserved cached maps to avoid a "—" flash. A probe
    /// that returns GUID-keyed titles but no TTY-keyed titles is NOT a failure —
    /// only fall back when both maps are empty.
    nonisolated static func effectiveITermTitleMaps(
        didProbeITerm: Bool,
        probeTitleByTTY: [String: String],
        probeTitleBySessionGuid: [String: String],
        cachedTitleByTTY: [String: String],
        cachedTitleBySessionGuid: [String: String]
    ) -> (tty: [String: String], guid: [String: String]) {
        if didProbeITerm, probeTitleByTTY.isEmpty, probeTitleBySessionGuid.isEmpty {
            return (cachedTitleByTTY, cachedTitleBySessionGuid)
        }
        return (probeTitleByTTY, probeTitleBySessionGuid)
    }

    nonisolated static func effectiveCachedProcessPresenceTTL(baseTTL: TimeInterval,
                                                              processProbeMinInterval: TimeInterval,
                                                              pollInterval: TimeInterval,
                                                              hasVisibleConsumer: Bool) -> TimeInterval {
        let normalizedBaseTTL = max(0, baseTTL)
        guard hasVisibleConsumer else { return normalizedBaseTTL }

        // Keep cached process presences alive through deferred-probe windows so
        // pinned/background UI does not oscillate between partial and full rows.
        // When the probe interval exceeds the base TTL (deferred-probe modes like
        // pinned/background), use 2x the probe interval to survive a missed or
        // delayed cycle. In foreground mode (short probe intervals), the base TTL
        // already provides sufficient coverage.
        let normalizedProbeInterval = max(0, processProbeMinInterval)
        let normalizedPollInterval = max(0, pollInterval)
        let baseBridge = normalizedProbeInterval + normalizedPollInterval
        let bridgedTTL = normalizedProbeInterval > normalizedBaseTTL
            ? normalizedProbeInterval * 2 + normalizedPollInterval
            : baseBridge
        return max(normalizedBaseTTL, bridgedTTL)
    }

    nonisolated static func processProbeMinIntervalSeconds(registryHasPresences: Bool,
                                                           hasVisibleConsumer: Bool,
                                                           appIsActive: Bool,
                                                           isCockpitVisible: Bool,
                                                           isPinnedCockpitVisible: Bool) -> TimeInterval {
        if hasVisibleConsumer {
            if appIsActive {
                return Self.processProbeMinIntervalRegistryEmptyForeground
            }
            if isPinnedCockpitVisible || isCockpitVisible {
                return Self.pinnedBackgroundProcessProbeMinInterval
            }
            return registryHasPresences
                ? Self.processProbeMinIntervalRegistryPresentBackground
                : Self.processProbeMinIntervalRegistryEmptyBackground
        }
        if registryHasPresences {
            return appIsActive
                ? Self.processProbeMinIntervalRegistryPresentForeground
                : Self.processProbeMinIntervalRegistryPresentBackground
        }
        if appIsActive { return Self.processProbeMinIntervalRegistryEmptyBackground }
        return Self.processProbeMinIntervalRegistryEmptyBackground
    }

    nonisolated static func itermProbeMinIntervalSeconds(appIsActive: Bool,
                                                         isCockpitVisible: Bool,
                                                         isPinnedCockpitVisible: Bool) -> TimeInterval {
        guard !appIsActive else { return 0 }
        if isPinnedCockpitVisible || isCockpitVisible {
            return Self.pinnedBackgroundITermProbeMinInterval
        }
        return Self.backgroundPollInterval
    }

#if DEBUG
    static func debugProbeKindName(for kind: String) -> String {
        kind
    }

    nonisolated private static func recordNormalizedPathCacheLookup(hit: Bool) {
        normalizedPathCacheMetricsLock.lock()
        if hit {
            normalizedPathCacheHitCount &+= 1
        } else {
            normalizedPathCacheMissCount &+= 1
        }
        normalizedPathCacheMetricsLock.unlock()
    }

    nonisolated private static func drainNormalizedPathCacheLookupCounts() -> (hits: UInt64, misses: UInt64) {
        normalizedPathCacheMetricsLock.lock()
        let hits = normalizedPathCacheHitCount
        let misses = normalizedPathCacheMissCount
        normalizedPathCacheHitCount = 0
        normalizedPathCacheMissCount = 0
        normalizedPathCacheMetricsLock.unlock()
        return (hits, misses)
    }

#endif

    nonisolated static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let dt = LenientISO8601.parse(raw) { return dt }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 timestamp: \(raw)")
        }
        return d
    }

    // Internal (not private): called by PresenceEngine.
    nonisolated static func stablePresenceSignatures(for presences: [CodexActivePresence]) -> [String: String] {
        // Key by normalized log path when available, else by session id / source path / pid.
        // Excludes lastSeenAt so heartbeats do not trigger UI churn.
        var out: [String: String] = [:]
        out.reserveCapacity(presences.count)
        for p in presences {
            let normalizedLogPath: String? = {
                guard let log = p.sessionLogPath, !log.isEmpty else { return nil }
                return normalizePath(log)
            }()
            let key: String = {
                if let v = normalizedLogPath, !v.isEmpty { return logLookupKey(source: p.source, normalizedPath: v) }
                if let id = p.sessionId, !id.isEmpty { return sessionLookupKey(source: p.source, sessionId: id) }
                if let src = p.sourceFilePath, !src.isEmpty { return "\(p.source.rawValue)|src:\(src)" }
                if let pid = p.pid { return "\(p.source.rawValue)|pid:\(pid)" }
                if let tty = p.tty, !tty.isEmpty { return "\(p.source.rawValue)|tty:\(tty)" }
                return "unknown"
            }()

            var parts: [String] = []
            parts.reserveCapacity(14)
            parts.append(p.publisher ?? "")
            parts.append(p.kind ?? "")
            parts.append(p.source.rawValue)
            parts.append(p.sessionId ?? "")
            parts.append(normalizedLogPath ?? "")
            parts.append(p.workspaceRoot ?? "")
            parts.append(p.pid.map(String.init) ?? "")
            parts.append(p.tty ?? "")
            parts.append(p.startedAt.map { String($0.timeIntervalSince1970) } ?? "")
            parts.append(p.terminal?.termProgram ?? "")
            parts.append(p.terminal?.itermSessionId ?? "")
            parts.append(p.terminal?.revealUrl ?? "")
            parts.append(p.terminal?.tabTitle ?? "")
            parts.append(p.sourceFilePath ?? "")

            out[key] = parts.joined(separator: "|")
        }
        return out
    }

    // MARK: - iTerm2 Focus

    /// iTerm2's AppleScript session id is the GUID portion; env vars are often `w0t0p0:<GUID>`.
    nonisolated static func itermSessionGuid(from raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let idx = trimmed.lastIndex(of: ":") {
            let next = trimmed.index(after: idx)
            let tail = trimmed[next...].trimmingCharacters(in: .whitespacesAndNewlines)
            return tail.isEmpty ? nil : String(tail)
        }
        return trimmed
    }

    nonisolated static func canAttemptITerm2Focus(itermSessionId: String?, tty: String?, termProgram _: String?) -> Bool {
        if let guid = itermSessionGuid(from: itermSessionId), !guid.isEmpty { return true }
        guard let tty = tty?.trimmingCharacters(in: .whitespacesAndNewlines), !tty.isEmpty else { return false }
        // A concrete TTY is enough to attempt iTerm lookup by session tty, even when
        // TERM_PROGRAM is proxied (for example, tmux/screen inside iTerm).
        return true
    }

    nonisolated static func canAttemptITerm2TailProbe(itermSessionId: String?, tty: String?, termProgram _: String?) -> Bool {
        if let guid = itermSessionGuid(from: itermSessionId), !guid.isEmpty { return true }
        guard let tty = tty?.trimmingCharacters(in: .whitespacesAndNewlines), !tty.isEmpty else { return false }
        return true
    }

    /// Best-effort focus for iTerm2 sessions that works across windows/tabs (and usually Spaces).
    /// Returns `true` if iTerm2 reported the target session was selected.
    nonisolated static func tryFocusITerm2(itermSessionId: String?, tty: String?) -> Bool {
        let guid = itermSessionGuid(from: itermSessionId) ?? ""
        let ttyValue = (tty ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTTY = ttyValue.isEmpty ? "" : ttyValue

        guard !guid.isEmpty || !targetTTY.isEmpty else { return false }

        let scriptLines = [
            "on run argv",
            "set targetGuid to \"\"",
            "set targetTTY to \"\"",
            "if (count of argv) >= 1 then set targetGuid to item 1 of argv",
            "if (count of argv) >= 2 then set targetTTY to item 2 of argv",
            "set targetTTYBase to targetTTY",
            "if targetTTYBase starts with \"/dev/\" then set targetTTYBase to text 6 thru -1 of targetTTYBase",
            "tell application \"iTerm2\"",
            "activate",
            // Pass 1: GUID match only — exact session, no ambiguity
            "if targetGuid is not \"\" then",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "if id of s is targetGuid then",
            "try",
            "select w",
            "end try",
            "try",
            "select t",
            "end try",
            "select s",
            "return \"ok\"",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end if",
            // Pass 2: TTY fallback — only reached when GUID is absent or stale
            "if targetTTYBase is not \"\" then",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "set stty to tty of s",
            "set sttyBase to stty",
            "if sttyBase starts with \"/dev/\" then set sttyBase to text 6 thru -1 of sttyBase",
            "if (stty is targetTTY or stty is targetTTYBase or sttyBase is targetTTYBase) then",
            "try",
            "select w",
            "end try",
            "try",
            "select t",
            "end try",
            "select s",
            "return \"ok\"",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end if",
            "end tell",
            "return \"not found\"",
            "end run"
        ]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = scriptLines.flatMap { ["-e", $0] } + [guid, targetTTY]

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
            process.waitForExit()
        } catch {
            return false
        }

        guard process.terminationStatus == 0 else {
            return false
        }

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let out = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out == "ok"
    }

    // MARK: - Live State Classification

    // Internal (not private): called by PresenceEngine.
    struct LiveStateClassification {
        let liveStates: [String: CodexLiveState]
        let idleReasons: [String: HUDIdleReason]
    }

    nonisolated static func classifyIdleReason(
        tail: String?,
        source: SessionSource,
        lastActivityAt: Date?,
        now: Date
    ) -> HUDIdleReason {
        // Error/stuck: idle for >30 minutes with no detected prompt
        if let lastActivity = lastActivityAt,
           now.timeIntervalSince(lastActivity) > 30 * 60 {
            let hasPrompt = tailHasPrompt(tail, source: source)
            if !hasPrompt {
                return .errorOrStuck
            }
        }
        return .generic
    }

    nonisolated private static func tailHasPrompt(_ tail: String?, source: SessionSource) -> Bool {
        guard let tail, !tail.isEmpty else { return false }
        if source == .claude {
            return hasLikelyClaudePromptNearBottom(tail)
        }
        let normalized = sanitizeITermTail(tail)
        guard !normalized.isEmpty else { return false }
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        guard !nonEmptyLines.isEmpty else { return false }
        return nonEmptyLines.suffix(8).contains(where: { isLikelyPromptLine($0) })
    }

    nonisolated static func classifyITermTail(_ tail: String) -> CodexLiveState? {
        let normalized = sanitizeITermTail(tail)
        guard !normalized.isEmpty else { return nil }
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        let recentWindow = nonEmptyLines.suffix(8)
        let recentLower = recentWindow.joined(separator: "\n").lowercased()
        let lastNonEmptyLine = recentWindow.last ?? ""
        let lastLower = lastNonEmptyLine.lowercased()

        // Evaluate only the near-bottom transcript window to avoid stale history causing false-active sessions.
        let busyMarkers = [
            "• working",
            "• waiting",
            "• running",
            "working for ",
            "waiting for background terminal",
            "background terminal running",
            "esc to interrupt",
            "re-connecting",
            "reconnecting"
        ]
        if busyMarkers.contains(where: { recentLower.contains($0) || lastLower.contains($0) }) {
            return .activeWorking
        }

        let isPromptLine = (lastNonEmptyLine == "›" || lastNonEmptyLine.hasPrefix("› "))
        if isPromptLine {
            return .openIdle
        }

        // Ambiguous non-prompt Codex tails should defer to heuristic fallback.
        return nil
    }

    // Internal for targeted unit tests.
    nonisolated static func classifyGenericITermTail(_ tail: String) -> CodexLiveState? {
        let normalized = sanitizeITermTail(tail)
        guard !normalized.isEmpty else { return nil }

        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        guard !nonEmptyLines.isEmpty else { return nil }

        let recentWindow = nonEmptyLines.suffix(12)
        let lastNonEmptyLine = recentWindow.last ?? ""
        let recentBottomLower = recentWindow.suffix(4).joined(separator: "\n").lowercased()
        let lastTwoLower = recentWindow.suffix(2).joined(separator: "\n").lowercased()

        let strongBusyMarkers = [
            "esc to interrupt",
            "esc interrupt",      // OpenCode TUI omits "to"
            "re-connecting",
            "reconnecting"
        ]
        if strongBusyMarkers.contains(where: { recentBottomLower.contains($0) }) {
            return .activeWorking
        }

        // Prompt at the bottom clears weak/historical busy text once strong
        // live markers are absent in the near-bottom transcript window.
        if isLikelyPromptLine(lastNonEmptyLine) {
            return .openIdle
        }

        // Weaker lexical markers are matched only near the bottom to reduce
        // stale-history false-active stickiness.
        let weakBusyMarkers = [
            "working",
            "running",
            "thinking",
            "processing",
            "generating",
            "applying",
            "analyzing"
        ]
        if weakBusyMarkers.contains(where: { lastTwoLower.contains($0) }) {
            return .activeWorking
        }

        // Ambiguous generic terminal output (no explicit busy marker, no clear prompt):
        // defer to log mtime heuristic instead of forcing active.
        return nil
    }

    // Internal for targeted unit tests.
    nonisolated static func classifyClaudeITermTail(_ tail: String) -> CodexLiveState? {
        let normalized = sanitizeITermTail(tail)
        guard !normalized.isEmpty else { return nil }

        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        guard !nonEmptyLines.isEmpty else { return nil }

        let recentWindow = nonEmptyLines.suffix(16)
        let lastNonEmptyLine = recentWindow.last ?? ""
        let recentBottomLower = recentWindow.suffix(6).joined(separator: "\n").lowercased()

        let strongBusyMarkers = [
            "esc to interrupt",
            "re-connecting",
            "reconnecting"
        ]
        if strongBusyMarkers.contains(where: { recentBottomLower.contains($0) }) {
            return .activeWorking
        }

        if isLikelyClaudePromptLine(lastNonEmptyLine) {
            return .openIdle
        }

        // Weaker lexical markers are matched near the bottom only, and only when
        // prompt detection has already failed.
        let weakBusyMarkers = [
            "working",
            "running",
            "thinking",
            "processing",
            "generating",
            "applying",
            "analyzing"
        ]
        if weakBusyMarkers.contains(where: { recentBottomLower.contains($0) }) {
            return .activeWorking
        }

        // Ambiguous Claude output should defer to probe metadata (is processing/prompt)
        // and then log mtime fallback.
        return nil
    }

    nonisolated private static func isLikelyPromptLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if ["›", ">", "$", "#", "%", "❯", "λ"].contains(trimmed) { return true }
        if let last = trimmed.last, last == "$" || last == "#" || last == "%" {
            return true
        }
        return false
    }

    nonisolated private static func isLikelyClaudePromptLine(_ line: String) -> Bool {
        let promptWhitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{00A0}"))
        let trimmed = line.trimmingCharacters(in: promptWhitespace)
        guard !trimmed.isEmpty else { return false }
        if ["›", ">", "$", "#", "%", "❯", "λ"].contains(trimmed) { return true }
        if trimmed.hasPrefix("❯") || trimmed.hasPrefix("›") {
            let remainder = String(trimmed.dropFirst()).trimmingCharacters(in: promptWhitespace)
            if remainder.isEmpty { return true }
            if remainder.hasPrefix("(") { return true }
        }
        if let last = trimmed.last, last == "$" || last == "#" || last == "%" {
            let body = trimmed.dropLast()
            // Prompt-like tails are typically "… <prompt-char>" (for example "user@host %").
            // This avoids treating status percentages like "78%" as prompt lines.
            if body.last?.isWhitespace == true { return true }
        }
        if let last = trimmed.last, last == "$" || last == "#" {
            return true
        }
        return false
    }

    nonisolated private static func sanitizeITermTail(_ tail: String) -> String {
        let text = tail.replacingOccurrences(of: "\r", with: "")
        var out = ""
        out.reserveCapacity(text.count)

        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\u{001B}" {
                let next = text.index(after: i)
                guard next < text.endIndex else { break }
                let control = text[next]

                // CSI: ESC [ ... final-byte
                if control == "[" {
                    var cursor = text.index(after: next)
                    while cursor < text.endIndex {
                        let scalar = text[cursor].unicodeScalars.first?.value ?? 0
                        if (0x40...0x7E).contains(scalar) {
                            cursor = text.index(after: cursor)
                            break
                        }
                        cursor = text.index(after: cursor)
                    }
                    i = cursor
                    continue
                }

                // OSC: ESC ] ... BEL or ESC \
                if control == "]" {
                    var cursor = text.index(after: next)
                    while cursor < text.endIndex {
                        let current = text[cursor]
                        if current == "\u{0007}" {
                            cursor = text.index(after: cursor)
                            break
                        }
                        if current == "\u{001B}" {
                            let oscNext = text.index(after: cursor)
                            if oscNext < text.endIndex, text[oscNext] == "\\" {
                                cursor = text.index(after: oscNext)
                                break
                            }
                        }
                        cursor = text.index(after: cursor)
                    }
                    i = cursor
                    continue
                }

                // Drop unknown escape sequence introducer.
                i = next
                continue
            }

            out.append(ch)
            i = text.index(after: i)
        }
        return out
    }

    // Internal for targeted unit tests.
    nonisolated static func resolveClaudeStateFromITermProbe(isProcessing: Bool?,
                                                             isAtShellPrompt: Bool?,
                                                             tail: String?) -> CodexLiveState? {
        if isProcessing == true { return .activeWorking }
        if isAtShellPrompt == true { return .openIdle }
        guard let tail else { return nil }
        if let classified = classifyClaudeITermTail(tail) { return classified }
        if hasLikelyClaudePromptNearBottom(tail) { return .openIdle }
        // When iTerm probe metadata is inconclusive (common under tmux wrappers),
        // treat non-prompt tails as active to avoid false-open for long-running output.
        return .activeWorking
    }

    nonisolated private static func hasLikelyClaudePromptNearBottom(_ tail: String) -> Bool {
        let normalized = sanitizeITermTail(tail)
        guard !normalized.isEmpty else { return false }
        let lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        guard !nonEmptyLines.isEmpty else { return false }
        let recentWindow = nonEmptyLines.suffix(8)
        return recentWindow.contains(where: { isLikelyClaudePromptLine($0) })
    }

    // Internal (not private): called by PresenceEngine.
    nonisolated static func lastActivityByPresenceKey(for presences: [CodexActivePresence]) -> [String: Date] {
        var out: [String: Date] = [:]
        out.reserveCapacity(presences.count)
        for presence in presences {
            let key = presenceKey(for: presence)
            guard key != "unknown" else { continue }
            guard let activity = lastActivityAt(logPath: presence.sessionLogPath, sourceFilePath: presence.sourceFilePath) else {
                continue
            }
            if let existing = out[key], existing >= activity { continue }
            out[key] = activity
        }
        return out
    }

    nonisolated private static func modificationDateForPath(_ rawPath: String?) -> Date? {
        guard let rawPath, !rawPath.isEmpty else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: expanded),
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return mtime
    }

    nonisolated private static func lastActivityAt(logPath: String?, sourceFilePath: String?) -> Date? {
        modificationDateForPath(logPath) ?? modificationDateForPath(sourceFilePath)
    }

    nonisolated static func heuristicLiveStateFromLogMTime(logPath: String?,
                                                           sourceFilePath: String? = nil,
                                                           now: Date,
                                                           activeWriteWindow: TimeInterval = 2.5) -> CodexLiveState {
        // Prefer true session log writes when available; source file mtime is a
        // secondary fallback only for providers that omit sessionLogPath.
        let mtime = lastActivityAt(logPath: logPath, sourceFilePath: sourceFilePath)
        guard let mtime else { return .openIdle }
        if now.timeIntervalSince(mtime) <= activeWriteWindow {
            return .activeWorking
        }
        return .openIdle
    }

    // Internal (not private): called by PresenceEngine.
    nonisolated private static func isAntigravityProcessWithoutTurnState(_ presence: CodexActivePresence) -> Bool {
        presence.source == .antigravity && presence.publisher == "agent-sessions-process"
            && presence.sessionLogPath?.lowercased().hasSuffix(".md") != true
    }

    nonisolated static func classifyLiveStates(for presences: [CodexActivePresence],
                                                now: Date,
                                                probeITerm: Bool,
                                                previousLiveStates: [String: CodexLiveState],
                                                probedITermPresenceKeys: Set<String>,
                                                batchProbeResults: [String: ITermProbeResult]) -> LiveStateClassification {
        var out: [String: CodexLiveState] = [:]
        var idleOut: [String: HUDIdleReason] = [:]
        out.reserveCapacity(presences.count)

        for presence in presences {
            let key = presenceKey(for: presence)
            guard key != "unknown" else { continue }

            if isAntigravityProcessWithoutTurnState(presence) {
                out[key] = .openIdle
                continue
            }

            var state: CodexLiveState?
            let probeEligible = probeITerm && canAttemptITerm2TailProbe(
                itermSessionId: presence.terminal?.itermSessionId,
                tty: presence.tty,
                termProgram: presence.terminal?.termProgram
            )
            let shouldProbeThisPresence = probeEligible && probedITermPresenceKeys.contains(key)
            let matchedBatchProbe = batchProbeResults[key]
            if let hintedState = presence.liveStateHint {
                state = hintedState
            } else if shouldProbeThisPresence, presence.source == .codex {
                if let probe = matchedBatchProbe {
                    if let tail = probe.tail {
                        state = classifyITermTail(tail)
                    } else {
                        // When a session is known to exist in iTerm but tail capture fails transiently,
                        // prefer open/idle over mtime heuristics to avoid false-active spikes.
                        state = .openIdle
                    }
                }
            } else if shouldProbeThisPresence, presence.source == .claude {
                if let probe = matchedBatchProbe {
                    state = resolveClaudeStateFromITermProbe(
                        isProcessing: probe.isProcessing,
                        isAtShellPrompt: probe.isAtShellPrompt,
                        tail: probe.tail
                    )
                }
            } else if shouldProbeThisPresence, presence.source == .opencode {
                if let probe = matchedBatchProbe {
                    // iTerm2 `is processing` is the most reliable signal for
                    // TUI apps running in the alternate screen buffer.
                    if probe.isProcessing == true {
                        state = .activeWorking
                    } else if let tail = probe.tail {
                        state = classifyGenericITermTail(tail)
                    }
                    // No match → fall through to mtime heuristic
                }
            }

            var activeWriteWindow = activeWriteWindow(for: presence.source)
            if presence.source == .codex,
               shouldProbeThisPresence,
               state == nil,
               previousLiveStates[key] == .activeWorking {
                // Short grace window for inconclusive tail probes to avoid active->idle flicker.
                activeWriteWindow = max(activeWriteWindow, codexInconclusiveTailActiveGraceWindow)
            }
            let heuristic = heuristicLiveStateFromLogMTime(
                logPath: presence.sessionLogPath,
                sourceFilePath: presence.sourceFilePath,
                now: now,
                activeWriteWindow: activeWriteWindow
            )
            let resolved = resolveLiveState(
                probedState: state,
                previousState: previousLiveStates[key],
                heuristic: heuristic,
                attemptedITermProbe: shouldProbeThisPresence,
                preservePreviousWhenProbeDeferred: probeEligible && !shouldProbeThisPresence
            )
            if let existing = out[key] {
                if resolved.priority > existing.priority {
                    out[key] = resolved
                }
            } else {
                out[key] = resolved
            }

            // Classify idle reason for presences that resolved as idle.
            if resolved == .openIdle {
                let tail = matchedBatchProbe?.tail
                let activityAt = lastActivityAt(logPath: presence.sessionLogPath, sourceFilePath: presence.sourceFilePath)
                idleOut[key] = classifyIdleReason(
                    tail: tail,
                    source: presence.source,
                    lastActivityAt: activityAt,
                    now: now
                )
            }
        }

        // Remove idle reasons for any key that ended up as active due to priority resolution.
        for key in Array(idleOut.keys) where out[key] == .activeWorking {
            idleOut.removeValue(forKey: key)
        }

        return LiveStateClassification(liveStates: out, idleReasons: idleOut)
    }

    // Internal for targeted unit tests.
    nonisolated static func classifyLiveStatesForTesting(for presences: [CodexActivePresence],
                                                         now: Date,
                                                         probeITerm: Bool,
                                                         previousLiveStates: [String: CodexLiveState],
                                                         probedITermPresenceKeys: Set<String>,
                                                         batchProbeResults: [String: ITermProbeResult]) -> [String: CodexLiveState] {
        classifyLiveStates(
            for: presences,
            now: now,
            probeITerm: probeITerm,
            previousLiveStates: previousLiveStates,
            probedITermPresenceKeys: probedITermPresenceKeys,
            batchProbeResults: batchProbeResults
        ).liveStates
    }

    // Internal (not private): PresenceEngine (and ITermProbeTarget below) are used
    // directly by PresenceEngine, which lives in a separate file after the W6 extraction.
    struct ITermProbeTarget {
        let presenceKey: String
        let source: SessionSource
        let guid: String
        let tty: String
    }

    nonisolated static func itermProbeTargets(from presences: [CodexActivePresence],
                                              selectedPresenceKeys: Set<String>,
                                              probeITerm: Bool) -> [ITermProbeTarget] {
        guard probeITerm, !selectedPresenceKeys.isEmpty else { return [] }

        var out: [ITermProbeTarget] = []
        out.reserveCapacity(selectedPresenceKeys.count)
        var seenKeys: Set<String> = []

        for presence in presences {
            let key = presenceKey(for: presence)
            guard selectedPresenceKeys.contains(key), seenKeys.insert(key).inserted else { continue }
            guard presence.source == .codex || presence.source == .claude || presence.source == .antigravity || presence.source == .opencode else { continue }
            let guid = itermSessionGuid(from: presence.terminal?.itermSessionId) ?? ""
            let tty = (presence.tty ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !guid.isEmpty || !tty.isEmpty else { continue }
            out.append(
                ITermProbeTarget(
                    presenceKey: key,
                    source: presence.source,
                    guid: guid,
                    tty: tty
                )
            )
        }

        return out
    }

    nonisolated static func resolveLiveState(probedState: CodexLiveState?,
                                             previousState: CodexLiveState?,
                                             heuristic: CodexLiveState,
                                             attemptedITermProbe: Bool,
                                             preservePreviousWhenProbeDeferred: Bool) -> CodexLiveState {
        if let probedState { return probedState }
        if preservePreviousWhenProbeDeferred, !attemptedITermProbe, let previousState { return previousState }
        return heuristic
    }

    nonisolated private static func activeWriteWindow(for source: SessionSource) -> TimeInterval {
        switch source {
        case .codex:
            return 2.5
        case .claude:
            return 15.0
        case .opencode:
            return 30.0
        default:
            return 2.5
        }
    }

    nonisolated private static func captureITermTail(itermSessionId: String?,
                                                     tty: String?,
                                                     timeout: TimeInterval) -> String? {
        let guid = itermSessionGuid(from: itermSessionId) ?? ""
        let ttyValue = (tty ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTTY = ttyValue.isEmpty ? "" : ttyValue
        guard !guid.isEmpty || !targetTTY.isEmpty else { return nil }

        let scriptLines = [
            "on run argv",
            "set targetGuid to \"\"",
            "set targetTTY to \"\"",
            "if (count of argv) >= 1 then set targetGuid to item 1 of argv",
            "if (count of argv) >= 2 then set targetTTY to item 2 of argv",
            "set targetTTYBase to targetTTY",
            "if targetTTYBase starts with \"/dev/\" then set targetTTYBase to text 6 thru -1 of targetTTYBase",
            "tell application \"iTerm2\"",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "set sid to id of s",
            "set stty to tty of s",
            "set sttyBase to stty",
            "if sttyBase starts with \"/dev/\" then set sttyBase to text 6 thru -1 of sttyBase",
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
            "return txt",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end tell",
            "return \"\"",
            "end run"
        ]

        guard let out = runCommand(
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: scriptLines.flatMap { ["-e", $0] } + [guid, targetTTY],
            timeout: timeout
        ) else {
            return nil
        }
        return String(decoding: out, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct ITermProbeResult: Equatable {
        let tail: String?
        let isProcessing: Bool?
        let isAtShellPrompt: Bool?
    }

    nonisolated static func parseBatchedITermProbeOutput(_ text: String,
                                                         rowSeparator: String = String(UnicodeScalar(0x1E)!),
                                                         fieldSeparator: String = String(UnicodeScalar(0x1F)!)) -> [String: ITermProbeResult] {
        let normalized = text.replacingOccurrences(of: "\r", with: "")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }

        var out: [String: ITermProbeResult] = [:]
        for rawRow in normalized.components(separatedBy: rowSeparator) {
            if rawRow.isEmpty { continue }
            let fields = rawRow.components(separatedBy: fieldSeparator)
            guard fields.count >= 4 else { continue }
            let presenceKey = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !presenceKey.isEmpty else { continue }
            let metadata = parseITermProbeMetadata(fields[1] + "\t" + fields[2])
            let tail = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            out[presenceKey] = ITermProbeResult(
                tail: tail.isEmpty ? nil : tail,
                isProcessing: metadata.isProcessing,
                isAtShellPrompt: metadata.isAtShellPrompt
            )
        }
        return out
    }

    nonisolated private static func captureITermProbeResult(itermSessionId: String?,
                                                            tty: String?,
                                                            timeout: TimeInterval) -> ITermProbeResult? {
        let guid = itermSessionGuid(from: itermSessionId) ?? ""
        let ttyValue = (tty ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTTY = ttyValue.isEmpty ? "" : ttyValue
        guard !guid.isEmpty || !targetTTY.isEmpty else { return nil }

        let scriptLines = [
            "on run argv",
            "set targetGuid to \"\"",
            "set targetTTY to \"\"",
            "if (count of argv) >= 1 then set targetGuid to item 1 of argv",
            "if (count of argv) >= 2 then set targetTTY to item 2 of argv",
            "set targetTTYBase to targetTTY",
            "if targetTTYBase starts with \"/dev/\" then set targetTTYBase to text 6 thru -1 of targetTTYBase",
            "tell application \"iTerm2\"",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "set sid to id of s",
            "set stty to tty of s",
            "set sttyBase to stty",
            "if sttyBase starts with \"/dev/\" then set sttyBase to text 6 thru -1 of sttyBase",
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
            "set sep to (ASCII character 9)",
            "set metadata to ((processing as string) & sep & (atPrompt as string))",
            "return metadata & linefeed & txt",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end tell",
            "return \"\"",
            "end run"
        ]

        guard let out = runCommand(
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: scriptLines.flatMap { ["-e", $0] } + [guid, targetTTY],
            timeout: timeout
        ) else {
            return nil
        }

        let raw = String(decoding: out, as: UTF8.self)
        let normalized = raw.replacingOccurrences(of: "\r", with: "")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var lines = normalized.components(separatedBy: "\n")
        let metadata = lines.isEmpty ? "" : lines.removeFirst()
        let (isProcessing, isAtShellPrompt) = parseITermProbeMetadata(metadata)
        let tail = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        return ITermProbeResult(
            tail: tail.isEmpty ? nil : tail,
            isProcessing: isProcessing,
            isAtShellPrompt: isAtShellPrompt
        )
    }

    // Internal for targeted unit tests.
    nonisolated static func parseITermProbeMetadata(_ metadata: String) -> (isProcessing: Bool?, isAtShellPrompt: Bool?) {
        let trimmed = metadata.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        let normalized = trimmed.replacingOccurrences(of: "tab", with: "\t")
        let parts = normalized.components(separatedBy: "\t")
        let isProcessing = parseAppleScriptBool(parts.first)
        let isAtShellPrompt = parseAppleScriptBool(parts.count > 1 ? parts[1] : nil)
        return (isProcessing, isAtShellPrompt)
    }

    nonisolated private static func parseAppleScriptBool(_ value: String?) -> Bool? {
        guard let value else { return nil }
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "true" { return true }
        if lower == "false" { return false }
        return nil
    }

    // MARK: - Live Session Discovery (Fallback)

    nonisolated static func discoverPresencesFromITermSessions(source: SessionSource,
                                                               now: Date,
                                                               timeout: TimeInterval) -> [CodexActivePresence] {
        let sessions = loadITermSessions(timeout: timeout)
        guard !sessions.isEmpty else { return [] }
        return presencesFromITermSessions(sessions, source: source, now: now)
    }

    nonisolated private static func loadITermSessions(timeout: TimeInterval) -> [ITermSessionInfo] {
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
        guard let out = runCommand(
            executable: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: scriptLines.flatMap { ["-e", $0] },
            timeout: timeout
        ) else {
            return []
        }
        let raw = String(decoding: out, as: UTF8.self)
        return parseITermSessionListOutput(raw)
    }

    nonisolated static func presencesFromITermSessions(_ sessions: [ITermSessionInfo],
                                                        source: SessionSource,
                                                        now: Date) -> [CodexActivePresence] {
        guard !sessions.isEmpty else { return [] }

        var presences: [CodexActivePresence] = []
        presences.reserveCapacity(sessions.count)
        for session in sessions where isLikelyITermSessionName(session.name, source: source) {
            var p = CodexActivePresence()
            p.schemaVersion = 1
            p.publisher = "agent-sessions-iterm"
            p.kind = "interactive"
            p.source = source
            p.tty = normalizedTTY(session.tty)
            p.startedAt = nil
            p.lastSeenAt = now
            var t = CodexActivePresence.Terminal()
            t.termProgram = "iTerm2"
            t.itermSessionId = session.sessionID
            let trimmedName = (session.displayName ?? session.name).trimmingCharacters(in: .whitespacesAndNewlines)
            t.tabTitle = trimmedName.isEmpty ? nil : trimmedName
            p.terminal = t
            presences.append(p)
        }
        return presences
    }

    // Live-process scan complements iTerm discovery by attaching PID/cwd/log metadata.
    nonisolated static func discoverPresencesFromRunningProcesses(source: SessionSource,
                                                                  processName: String,
                                                                  now: Date,
                                                                  sessionsRoots: [String],
                                                                  timeout: TimeInterval) -> [CodexActivePresence] {
        let user = NSUserName()
        return discoverPresencesFromLsofQuery(
            source: source,
            queryArguments: ["-w", "-a", "-c", processName, "-u", user, "-nP", "-F", "pftn"],
            now: now,
            sessionsRoots: sessionsRoots,
            timeout: timeout
        )
    }

    // Fallback for CLIs whose live executable name may not be stable for `lsof -c`.
    // We match terminal-backed commands from `ps`, then hydrate metadata via `lsof -p`.
    nonisolated static func discoverPresencesFromRunningCommands(source: SessionSource,
                                                                 commandNeedles: [String],
                                                                 now: Date,
                                                                 sessionsRoots: [String],
                                                                 timeout: TimeInterval) -> [CodexActivePresence] {
        let psPath = "/bin/ps"
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: psPath) else { return [] }
        guard let psOut = runCommand(
            executable: URL(fileURLWithPath: psPath),
            arguments: ["axww", "-o", "pid=,tty=,command="],
            timeout: timeout
        ) else {
            return []
        }
        let psText = String(decoding: psOut, as: UTF8.self)
        let infos = parsePSCommandListOutput(psText)
        let pids = infos
            .filter { info in
                guard info.tty != nil else { return false }
                return commandContainsNeedle(info.command, needles: commandNeedles)
            }
            .map(\.pid)
        guard !pids.isEmpty else { return [] }

        let user = NSUserName()
        let pidCSV = Array(Set(pids)).sorted().map(String.init).joined(separator: ",")
        return discoverPresencesFromLsofQuery(
            source: source,
            queryArguments: ["-w", "-a", "-p", pidCSV, "-u", user, "-nP", "-F", "pftn"],
            now: now,
            sessionsRoots: sessionsRoots,
            timeout: timeout
        )
    }

    nonisolated private static func discoverPresencesFromLsofQuery(source: SessionSource,
                                                                   queryArguments: [String],
                                                                   now: Date,
                                                                   sessionsRoots: [String],
                                                                   timeout: TimeInterval) -> [CodexActivePresence] {
        let lsofPath = "/usr/sbin/lsof"
        let psPath = "/bin/ps"
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: lsofPath), fm.isExecutableFile(atPath: psPath) else { return [] }

        let roots = sessionsRoots.map(normalizePath)
        guard let lsofOut = runCommand(
            executable: URL(fileURLWithPath: lsofPath),
            arguments: queryArguments,
            timeout: timeout
        ) else {
            return []
        }

        let lsofText = String(decoding: lsofOut, as: UTF8.self)
        var infos = parseLsofMachineOutput(lsofText, sessionsRoots: roots, source: source)
        if infos.isEmpty { return [] }

        // Enrich with iTerm session ids via `ps eww -p ...` (env vars).
        let pidCSV = infos.keys.sorted().map(String.init).joined(separator: ",")
        if let psOut = runCommand(
            executable: URL(fileURLWithPath: psPath),
            arguments: ["eww", "-p", pidCSV],
            timeout: timeout
        ) {
            let psText = String(decoding: psOut, as: UTF8.self)
            let env = parsePSEnvironmentOutput(psText)
            for (pid, meta) in env {
                if infos[pid] != nil {
                    infos[pid]?.termProgram = meta.termProgram
                    infos[pid]?.itermSessionId = meta.itermSessionId
                }
            }
        }

        var out: [CodexActivePresence] = []
        out.reserveCapacity(infos.count)
        for info in infos.values {
            var p = CodexActivePresence()
            p.schemaVersion = 1
            p.publisher = "agent-sessions-process"
            p.kind = "interactive"
            p.source = source
            p.sessionId = info.sessionID
            p.sessionLogPath = info.sessionLogPath
            p.workspaceRoot = info.cwd
            p.pid = info.pid
            p.tty = normalizedTTY(info.tty)
            p.startedAt = nil
            p.lastSeenAt = now
            var t = CodexActivePresence.Terminal()
            t.termProgram = info.termProgram
            t.itermSessionId = info.itermSessionId
            // Don't precompute revealUrl; CodexActivePresence will synthesize from itermSessionId.
            p.terminal = t
            out.append(p)
        }
        return out
    }

    /// Compatibility wrapper for existing call sites/tests.
    nonisolated static func discoverPresencesFromRunningCodexProcesses(now: Date,
                                                                       sessionsRoots: [String],
                                                                       timeout: TimeInterval) -> [CodexActivePresence] {
        discoverPresencesFromRunningProcesses(
            source: .codex,
            processName: "codex",
            now: now,
            sessionsRoots: sessionsRoots,
            timeout: timeout
        )
    }

    // MARK: - Command Runner

    struct PSProcessEnvMeta: Equatable, Sendable {
        var termProgram: String?
        var itermSessionId: String?
    }

    struct PSCommandInfo: Equatable, Sendable {
        var pid: Int
        var tty: String?
        var command: String
    }

    struct LsofPIDInfo: Equatable, Sendable {
        var pid: Int
        var cwd: String?
        var tty: String?
        var sessionID: String?
        var sessionLogPath: String?
        var sessionLogFD: Int = Int.max       // Numeric FD of sessionLogPath (for lowest-FD selection)
        var openSessionLogPaths: [String] = []  // All JSONL files open by this PID
        var antigravityPresenceIDs: Set<String> = []
        var termProgram: String?
        var itermSessionId: String?
    }

    struct ITermSessionInfo: Equatable, Sendable {
        var sessionID: String
        var tty: String?
        var name: String
        var displayName: String?
    }

    /// Run a local command with a small timeout. Returns stdout on success.
    nonisolated private static func runCommand(executable: URL, arguments: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        // Drain stdout in the background; `readDataToEndOfFile` blocks until the process closes stdout.
        var outData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = DispatchTime.now() + timeout
        if group.wait(timeout: deadline) == .timedOut {
            process.terminate()
            // If SIGTERM doesn't work quickly, force-kill.
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            _ = group.wait(timeout: .now() + 0.25)
            return nil
        }

        // Allow non-zero exit codes; `lsof` can return 1 when no matches.
        return outData
    }

    // MARK: - Parsers (Testable)

    nonisolated static func parseITermSessionListOutput(_ text: String) -> [ITermSessionInfo] {
        var out: [ITermSessionInfo] = []
        out.reserveCapacity(16)

        func parseLine(_ line: String, separator: String) -> ITermSessionInfo? {
            let fields = line.components(separatedBy: separator)
            guard fields.count >= 3 else { return nil }

            let sid = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else { return nil }
            let ttyRaw = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let sessionName = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let tabName: String
            let windowName: String
            if fields.count > 4 {
                tabName = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
                windowName = fields[4].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                tabName = ""
                windowName = fields.count > 3 ? fields[3].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            let matchName = firstNonEmpty([sessionName, tabName, windowName])
            let displayName = preferredITermDisplayName(
                sessionName: sessionName,
                tabName: tabName,
                windowName: windowName
            )
            return ITermSessionInfo(
                sessionID: sid,
                tty: ttyRaw.isEmpty ? nil : ttyRaw,
                name: matchName,
                displayName: displayName
            )
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if let parsed = parseLine(line, separator: "\t") ?? parseLine(line, separator: "tab") {
                out.append(parsed)
            }
        }

        return out
    }

    nonisolated private static func firstNonEmpty(_ candidates: [String]) -> String {
        for candidate in candidates {
            if !candidate.isEmpty { return candidate }
        }
        return ""
    }

    nonisolated private static func preferredITermDisplayName(sessionName: String,
                                                              tabName: String,
                                                              windowName: String) -> String? {
        let session = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let tab = tabName.trimmingCharacters(in: .whitespacesAndNewlines)
        let window = windowName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSession = normalizeITermSessionNameForMatching(session)
        let shouldPreferContainerTitle = genericITermSessionNameTokens.contains(normalizedSession)

        if !tab.isEmpty, !equalsIgnoringCaseAndDiacritics(tab, session) {
            return tab
        }
        if shouldPreferContainerTitle,
           !window.isEmpty,
           !equalsIgnoringCaseAndDiacritics(window, session) {
            return window
        }

        let fallback = firstNonEmpty([session, tab, window])
        return fallback.isEmpty ? nil : fallback
    }

    nonisolated private static func equalsIgnoringCaseAndDiacritics(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    nonisolated private static let genericITermSessionNameTokens: Set<String> = [
        "codex",
        "claude",
        "claude code",
        "opencode",
        "open code",
        "zsh",
        "bash",
        "fish",
        "sh",
        "shell"
    ]

    nonisolated static func itermTabTitleByTTY(_ sessions: [ITermSessionInfo]) -> [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(sessions.count)
        for session in sessions {
            guard let tty = normalizedTTY(session.tty) else { continue }
            let title = (session.displayName ?? session.name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            if out[tty] == nil {
                out[tty] = title
            }
        }
        return out
    }

    nonisolated static func itermTabTitleBySessionGuid(_ sessions: [ITermSessionInfo]) -> [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(sessions.count)
        for session in sessions {
            guard let guid = itermSessionGuid(from: session.sessionID), !guid.isEmpty else { continue }
            let title = (session.displayName ?? session.name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            if out[guid] == nil {
                out[guid] = title
            }
        }
        return out
    }

    nonisolated static func enrichPresencesWithITermTabTitles(_ presences: [CodexActivePresence],
                                                              tabTitleByTTY: [String: String],
                                                              tabTitleBySessionGuid: [String: String] = [:]) -> [CodexActivePresence] {
        guard !tabTitleByTTY.isEmpty || !tabTitleBySessionGuid.isEmpty else { return presences }
        var out: [CodexActivePresence] = []
        out.reserveCapacity(presences.count)

        for var presence in presences {
            guard presence.source == .codex || presence.source == .claude || presence.source == .antigravity || presence.source == .opencode else {
                out.append(presence)
                continue
            }
            let existingTitle = presence.terminal?.tabTitle?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let guid = itermSessionGuid(from: presence.terminal?.itermSessionId)
            let lookupTitle = firstNonEmpty([
                guid.flatMap { tabTitleBySessionGuid[$0] } ?? "",
                normalizedTTY(presence.tty).flatMap { tabTitleByTTY[$0] } ?? ""
            ])
            if lookupTitle.isEmpty, !existingTitle.isEmpty {
                out.append(presence)
                continue
            }
            if lookupTitle.isEmpty {
                out.append(presence)
                continue
            }
            if !existingTitle.isEmpty, equalsIgnoringCaseAndDiacritics(existingTitle, lookupTitle) {
                out.append(presence)
                continue
            }
            var terminal = presence.terminal ?? CodexActivePresence.Terminal()
            terminal.tabTitle = lookupTitle
            presence.terminal = terminal
            out.append(presence)
        }

        return out
    }

    nonisolated static func isLikelyCodexITermSessionName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let normalized = normalizeITermSessionNameForMatching(rawName)
        guard !normalized.isEmpty else { return false }
        if normalized == "codex" { return true }
        if normalized.hasSuffix(" codex") { return true }
        if trimmed.hasPrefix("codex ") { return true }
        return false
    }

    nonisolated static func isLikelyClaudeITermSessionName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let normalized = normalizeITermSessionNameForMatching(rawName)
        guard !normalized.isEmpty else { return false }
        if normalized == "claude" || normalized == "claude code" { return true }
        if normalized.hasSuffix(" claude") || normalized.hasSuffix(" claude code") { return true }
        if trimmed.hasPrefix("claude ") || trimmed.hasPrefix("claude-code ") { return true }
        return false
    }

    nonisolated static func isLikelyOpenCodeITermSessionName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let normalized = normalizeITermSessionNameForMatching(rawName)
        guard !normalized.isEmpty else { return false }
        if normalized == "opencode" { return true }
        if normalized.hasSuffix(" opencode") { return true }
        if trimmed.hasPrefix("opencode ") { return true }
        return false
    }

    nonisolated static func isLikelyAntigravityITermSessionName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let normalized = normalizeITermSessionNameForMatching(rawName)
        guard !normalized.isEmpty else { return false }
        if normalized == "agy" || normalized == "antigravity" || normalized == "antigravity cli" { return true }
        if normalized.hasSuffix(" agy") || normalized.hasSuffix(" antigravity") || normalized.hasSuffix(" antigravity cli") { return true }
        if trimmed.hasPrefix("agy ") || trimmed.hasPrefix("antigravity ") { return true }
        return false
    }

    nonisolated private static func normalizeITermSessionNameForMatching(_ rawName: String) -> String {
        let lowered = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return "" }

        var sanitized = String()
        sanitized.reserveCapacity(lowered.count)
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                sanitized.unicodeScalars.append(scalar)
            } else {
                sanitized.append(" ")
            }
        }

        return sanitized
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    nonisolated static func isLikelyITermSessionName(_ rawName: String, source: SessionSource) -> Bool {
        switch source {
        case .codex:
            return isLikelyCodexITermSessionName(rawName)
        case .claude:
            return isLikelyClaudeITermSessionName(rawName)
        case .antigravity:
            return isLikelyAntigravityITermSessionName(rawName)
        case .opencode:
            return isLikelyOpenCodeITermSessionName(rawName)
        default:
            return false
        }
    }

    nonisolated static func parseLsofMachineOutput(_ text: String, sessionsRoots: [String]) -> [Int: LsofPIDInfo] {
        parseLsofMachineOutput(text, sessionsRoots: sessionsRoots, source: .codex)
    }

    /// - Parameter headlessEligiblePIDs: PIDs already vetted as agent CLI runs without a
    ///   controlling terminal (see `headlessAgentPIDs`). They are kept even though no tty
    ///   turns up on their stdio fds; everything else still has to look like a live terminal.
    nonisolated static func parseLsofMachineOutput(_ text: String,
                                                   sessionsRoots: [String],
                                                   source: SessionSource,
                                                   headlessEligiblePIDs: Set<Int> = [],
                                                   desktopEligiblePIDs: Set<Int> = []) -> [Int: LsofPIDInfo] {
        var infos: [Int: LsofPIDInfo] = [:]

        var currentPID: Int? = nil
        var currentFD: String? = nil
        var currentType: String? = nil
        var currentAccess: String? = nil

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tag = rawLine.first else { continue }
            let value = rawLine.dropFirst()

            switch tag {
            case "p":
                if let pid = Int(value) {
                    currentPID = pid
                    infos[pid, default: LsofPIDInfo(pid: pid)].pid = pid
                } else {
                    currentPID = nil
                }
                currentFD = nil
                currentType = nil
                currentAccess = nil

            case "f":
                currentFD = String(value)
                currentType = nil
                currentAccess = nil

            case "a":
                currentAccess = String(value)

            case "t":
                currentType = String(value)

            case "n":
                guard let pid = currentPID else { continue }
                let name = String(value)
                var info = infos[pid] ?? LsofPIDInfo(pid: pid)

                // `cwd` record
                if currentFD == "cwd", currentType == "DIR" {
                    info.cwd = name
                    infos[pid] = info
                    continue
                }

                // Heuristic: tty device appears on stdio fd 0/1/2 (often reported as 0u/1w/2r), type CHR.
                let isStdioFD: Bool = {
                    guard let fd = currentFD else { return false }
                    let leadingDigits = fd.prefix { $0.isNumber }
                    guard !leadingDigits.isEmpty, let value = Int(leadingDigits) else { return false }
                    return (0...2).contains(value)
                }()
                if info.tty == nil,
                   isStdioFD,
                   currentType == "CHR" {
                    if let ttyName = normalizedTTY(name),
                       (ttyName.hasPrefix("/dev/ttys") || ttyName.hasPrefix("/dev/pts/")) {
                        info.tty = ttyName
                        infos[pid] = info
                        continue
                    }
                    infos[pid] = info
                    continue
                }

                // Session log path: pick the lowest numeric FD among matching session logs.
                // The parent session's JSONL is typically opened first (lowest FD), while
                // subagent files get higher FDs. This makes selection deterministic.
                if source == .antigravity, currentType == "REG", currentAccess == "u" || currentAccess == "w",
                   let fd = currentFD, Int(fd) != nil, let root = sessionsRoots.first,
                   let id = antigravityPresenceID(name, cliRoot: root) {
                    info.antigravityPresenceIDs.insert(id)
                    infos[pid] = info
                    continue
                }
                if matchesSessionLogPath(name, source: source, sessionsRoots: sessionsRoots) {
                    if source == .antigravity, name.hasSuffix(".jsonl"), currentType != "REG" { continue }
                    // A desktop backend may also read historical transcripts. Only
                    // writable descriptors identify threads it currently owns.
                    if desktopEligiblePIDs.contains(pid), currentAccess != "w", currentAccess != "u" {
                        continue
                    }
                    if !info.openSessionLogPaths.contains(name) {
                        info.openSessionLogPaths.append(name)
                    }
                    let fdNum: Int = {
                        guard let fd = currentFD else { return Int.max }
                        let digits = fd.prefix { $0.isNumber }
                        return Int(digits) ?? Int.max
                    }()
                    if fdNum < info.sessionLogFD {
                        info.sessionLogFD = fdNum
                        info.sessionLogPath = name
                        info.sessionID = extractSessionID(fromLogPath: name, source: source)
                    }
                    infos[pid] = info
                }

            default:
                continue
            }
        }

        if source == .antigravity {
            infos = infos.mapValues { info in
                var info = info
                let paths = antigravityTranscriptPaths(info)
                if let path = paths.first, paths.count == 1 {
                    info.sessionLogPath = path
                    info.sessionID = extractSessionID(fromLogPath: path, source: .antigravity)
                } else if paths.count > 1 {
                    info.sessionLogPath = nil
                    info.sessionID = nil
                }
                return info
            }
        }

        // Keep only entries that look like a live session.
        // Some open Codex sessions have not opened a rollout JSONL yet; keep tty-only rows.
        // Headless CLI runs have no tty at all — they are admitted on the strength of the
        // caller's `ps` vetting, and still need a cwd or session log to be identifiable.
        return infos.filter { pid, v in
            if source == .codex, desktopEligiblePIDs.contains(pid) {
                return v.sessionLogPath != nil
            }
            let looksLive = v.tty != nil || headlessEligiblePIDs.contains(pid)
            return looksLive && (v.sessionLogPath != nil || v.cwd != nil || !v.antigravityPresenceIDs.isEmpty)
        }
    }

    nonisolated private static func matchesSessionLogPath(_ path: String,
                                                          source: SessionSource,
                                                          sessionsRoots: [String]) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if source == .antigravity, ext == "jsonl" {
            guard let root = AntigravitySessionDiscovery.transcriptRoot(for: path) else { return false }
            return sessionsRoots.first.map(AntigravitySessionDiscovery.normalizedPath) == root
        }
        let fileName = (path as NSString).lastPathComponent.lowercased()
        let normalizedPath = normalizePath(path)
        guard !normalizedPath.isEmpty else { return false }
        let underRoot = sessionsRoots.contains(where: { root in
            let normalizedRoot = normalizePath(root)
            guard !normalizedRoot.isEmpty else { return false }
            let rootPrefix = normalizedRoot.hasSuffix("/") ? normalizedRoot : (normalizedRoot + "/")
            return normalizedPath == normalizedRoot || normalizedPath.hasPrefix(rootPrefix)
        })
        guard underRoot else { return false }

        switch source {
        case .codex:
            return ext == "jsonl" && fileName.hasPrefix("rollout-")
        case .claude:
            if !(ext == "jsonl" || ext == "ndjson") { return false }
            if fileName == "history.jsonl" { return false }
            return true
        case .opencode:
            return ext == "json" && fileName.hasPrefix("ses_")
        case .antigravity:
            return ext == "md"
        default:
            return false
        }
    }

    nonisolated private static func extractSessionID(fromLogPath path: String, source: SessionSource) -> String? {
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        switch source {
        case .claude:
            // Claude session files are typically <UUID>.jsonl under ~/.claude/projects/<project>/.
            // Keep it strict so arbitrary filenames are not treated as session ids.
            if UUID(uuidString: base) != nil { return base }
            return nil
        case .opencode:
            if base.hasPrefix("ses_") {
                return String(base.dropFirst("ses_".count))
            }
            return nil
        case .antigravity:
            let url = URL(fileURLWithPath: path)
            if AntigravitySessionDiscovery.transcriptRoot(for: path) != nil {
                return AntigravityTranscriptParser.conversationID(for: url)
            }
            return AntigravitySessionIDHelper.artifactID(fromArtifactURL: url)
        default:
            return nil
        }
    }

    nonisolated private static func antigravityTranscriptPaths(_ info: LsofPIDInfo) -> [String] {
        Set<String>(info.openSessionLogPaths.compactMap {
            guard AntigravitySessionDiscovery.transcriptRoot(for: $0) != nil else { return nil }
            return AntigravitySessionDiscovery.normalizedPath($0)
        }).sorted()
    }

    /// A descriptor held by the CLI is evidence of ownership. Presence files
    /// remain on disk after exit, so their existence alone proves nothing.
    nonisolated private static func antigravityPresenceID(_ path: String, cliRoot: String) -> String? {
        let presence = URL(fileURLWithPath: cliRoot).deletingLastPathComponent().appendingPathComponent("presence")
        let file = URL(fileURLWithPath: AntigravitySessionDiscovery.normalizedPath(path))
        let id = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension == "lock", UUID(uuidString: id) != nil,
              file.deletingLastPathComponent().path == AntigravitySessionDiscovery.normalizedPath(presence.path) else { return nil }
        return id
    }

    nonisolated static func antigravityProcessStartedAt(_ pid: Int) -> Date? {
        guard let pid = Int32(exactly: pid) else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Bind only a unique CLI presence file, open transcript or verified local resume target.
    /// Keep legacy Markdown associations when there is no transcript evidence.
    nonisolated static func bindAntigravityCLIInfos(
        _ infos: [Int: LsofPIDInfo], commands: [PSCommandInfo], cliRoot: String?,
        processForPID: (Int) -> AntigravityProcess? = antigravityProcessArguments,
        isRegularFile: (URL) -> Bool = { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    ) -> [Int: LsofPIDInfo] {
        let commandByPID = Dictionary(commands.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var candidates: [LsofPIDInfo] = []
        let normalizedCLIRoot = cliRoot.map(AntigravitySessionDiscovery.normalizedPath)
        var processInfos = infos
        for command in commands where processInfos[command.pid] == nil {
            processInfos[command.pid] = LsofPIDInfo(pid: command.pid, tty: command.tty)
        }
        for var info in processInfos.values {
            if let command = commandByPID[info.pid] { info.tty = command.tty }
            let isHeadless = info.tty == nil
            let process = processForPID(info.pid)
            if let process {
                guard !isPathInsideAppBundle(process.executablePath),
                      isAntigravitySessionCommand(process.arguments) else { continue }
            } else {
                // lsof was scoped to the current user. When kernel argv is
                // unavailable, only keep observed TTYs from direct commands.
                guard !isHeadless, infos[info.pid] != nil, let command = commandByPID[info.pid],
                      isAntigravitySessionCommand(splitCommandTokens(command.command)) else { continue }
            }
            let invocation = process.flatMap { antigravityInvocation($0.arguments) }
            if isHeadless, invocation == nil { continue }
            let paths = antigravityTranscriptPaths(info).filter {
                AntigravitySessionDiscovery.transcriptRoot(for: $0) == normalizedCLIRoot
            }
            if let path = info.sessionLogPath, AntigravitySessionDiscovery.transcriptRoot(for: path) != nil {
                info.sessionLogPath = nil
                info.sessionID = nil
            }
            if !info.antigravityPresenceIDs.isEmpty {
                // A TTY can switch conversations after launch. Its current
                // presence descriptor takes precedence over the resume flag.
                info.sessionLogPath = nil
                info.sessionID = nil
                if info.antigravityPresenceIDs.count == 1, let id = info.antigravityPresenceIDs.first,
                   let cliRoot, let path = antigravityResumeTranscript(id, cliRoot: cliRoot, isRegularFile: isRegularFile),
                   paths.isEmpty || paths.contains(path) {
                    info.sessionLogPath = path
                    info.sessionID = id
                }
            } else if paths.count == 1 {
                info.sessionLogPath = paths[0]
                info.sessionID = extractSessionID(fromLogPath: paths[0], source: .antigravity)
            } else if let cliRoot, let id = invocation?.conversationID,
                      let path = antigravityResumeTranscript(id, cliRoot: cliRoot, isRegularFile: isRegularFile),
                      paths.isEmpty || paths.contains(path) {
                info.sessionLogPath = path
                info.sessionID = id
            } else if paths.count > 1 {
                info.sessionLogPath = nil
                info.sessionID = nil
            }
            if !isHeadless || (info.sessionLogPath.flatMap(AntigravitySessionDiscovery.transcriptRoot) != nil && info.sessionID != nil) {
                candidates.append(info)
            }
        }

        var assignedLogPaths: Set<String> = []
        var result: [Int: LsofPIDInfo] = [:]
        for info in candidates.sorted(by: {
            if ($0.tty != nil) != ($1.tty != nil) { return $0.tty != nil }
            return $0.pid < $1.pid
        }) {
            if let path = info.sessionLogPath,
               !assignedLogPaths.insert(AntigravitySessionDiscovery.normalizedPath(path)).inserted { continue }
            result[info.pid] = info
        }
        return result
    }

    struct AntigravityProcess {
        let executablePath: String
        let arguments: [String]
    }

    private struct AntigravityInvocation {
        var conversationID: String?
    }

    /// The kernel supplies argument boundaries. The display string from ps loses
    /// them, so prompt text can look like a real --conversation flag there.
    nonisolated private static func antigravityProcessArguments(_ pid: Int) -> AntigravityProcess? {
        guard let processID = Int32(exactly: pid) else { return nil }
        var mib = [CTL_KERN, KERN_PROCARGS2, processID]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0,
              length > MemoryLayout<Int32>.size, length <= 1024 * 1024 else { return nil }
        var data = Data(count: length)
        guard data.withUnsafeMutableBytes({ sysctl(&mib, 3, $0.baseAddress, &length, nil, 0) }) == 0,
              length > MemoryLayout<Int32>.size, length <= data.count else { return nil }
        return data.withUnsafeBytes { bytes in
            let count = Int(bytes.loadUnaligned(as: Int32.self))
            guard (1...8192).contains(count) else { return nil }
            var start = MemoryLayout<Int32>.size
            guard let endOfExecutable = bytes[start..<length].firstIndex(of: 0),
                  let executable = String(bytes: bytes[start..<endOfExecutable], encoding: .utf8),
                  executable.hasPrefix("/") else { return nil }
            start = endOfExecutable + 1
            while start < length, bytes[start] == 0 { start += 1 }

            var result: [String] = []
            for _ in 0..<count {
                guard start < length, let end = bytes[start..<length].firstIndex(of: 0),
                      let argument = String(bytes: bytes[start..<end], encoding: .utf8) else { return nil }
                result.append(argument)
                start = end + 1
            }
            return AntigravityProcess(executablePath: executable, arguments: result)
        }
    }

    nonisolated private static func isAntigravitySessionCommand(_ argv: [String]) -> Bool {
        guard let executable = argv.first, ["agy", "antigravity"].contains(commandBasename(executable)),
              !isPathInsideAppBundle(executable) else { return false }
        guard argv.count > 1 else { return true }
        let first = argv[1].split(separator: "=", maxSplits: 1).first
        guard let first, first.hasPrefix("-") else { return false }
        return !["--help", "-h", "--version", "-v"].contains(first)
    }

    nonisolated private static func antigravityInvocation(_ argv: [String]) -> AntigravityInvocation? {
        let valueOptions: Set<String> = [
            "--add-dir", "--agent", "--effort", "--input-format", "--json-schema", "--log-file",
            "--mode", "--model", "--output-format", "--project", "--settings", "--print-timeout",
            "--print", "--prompt", "-p"
        ]
        let switches: Set<String> = ["--disable-slash-commands", "--sandbox",
                                     "--dangerously-skip-permissions", "--new-project", "--remote-control"]
        var index = 1
        var invocation = AntigravityInvocation()
        while index < argv.count {
            let option = argv[index].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            index += 1
            guard let flag = option.first.map(String.init) else { return nil }
            if switches.contains(flag) { continue }
            // Unknown options, subcommands and nonlocal/conflicting selectors
            // cannot prove an explicit local resume.
            guard flag == "--conversation" || valueOptions.contains(flag) else { return nil }
            let value: String
            if option.count == 2 {
                value = String(option[1])
            } else {
                guard index < argv.count else { return nil }
                value = argv[index]
                index += 1
            }
            if flag == "--conversation" {
                guard invocation.conversationID == nil else { return nil }
                invocation.conversationID = value
            }
        }
        return invocation
    }

    nonisolated private static func antigravityResumeTranscript(
        _ id: String, cliRoot: String, isRegularFile: (URL) -> Bool
    ) -> String? {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
            || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        let root = AntigravitySessionDiscovery.normalizedPath(cliRoot)
        let url = URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
        let path = AntigravitySessionDiscovery.normalizedPath(url.path)
        // The file must still resolve inside the CLI root with the requested ID.
        guard AntigravitySessionDiscovery.transcriptRoot(for: path) == root,
              AntigravityTranscriptParser.conversationID(for: URL(fileURLWithPath: path)) == id,
              isRegularFile(url) else { return nil }
        return path
    }

    /// Scan the Claude project directory for JSONL session files, sorted newest-first.
    /// Used to infer session log paths when lsof can't find the file open.
    nonisolated static func claudeSessionLogCandidates(cwd: String, claudeRoot: String, recencyCutoff: Date? = nil) -> [(path: String, sessionID: String?)] {
        let encoded = cwd.replacingOccurrences(of: "/", with: "-")
        let projectDir = URL(fileURLWithPath: claudeRoot)
            .appendingPathComponent("projects")
            .appendingPathComponent(encoded)

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: projectDir.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        guard let contents = try? fm.contentsOfDirectory(
            at: projectDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var candidates: [(url: URL, date: Date)] = []
        for file in contents {
            let ext = file.pathExtension.lowercased()
            guard ext == "jsonl" || ext == "ndjson" else { continue }
            guard file.lastPathComponent.lowercased() != "history.jsonl" else { continue }
            let mdate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if let cutoff = recencyCutoff, mdate < cutoff { continue }
            candidates.append((file, mdate))
        }

        candidates.sort { $0.date > $1.date }
        return candidates.map { ($0.url.path, extractSessionID(fromLogPath: $0.url.path, source: .claude)) }
    }

    nonisolated static func parsePSEnvironmentOutput(_ text: String) -> [Int: PSProcessEnvMeta] {
        var out: [Int: PSProcessEnvMeta] = [:]
        for (idx, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            // Skip header
            if idx == 0, line.contains("PID") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first, let pid = Int(first) else { continue }

            let raw = String(line)
            func extract(_ key: String) -> String? {
                guard let r = raw.range(of: key + "=") else { return nil }
                let after = raw[r.upperBound...]
                return after.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
            }

            let iterm = extract("ITERM_SESSION_ID") ?? extract("TERM_SESSION_ID")
            let termProgram = extract("TERM_PROGRAM")
            if iterm == nil && termProgram == nil { continue }
            out[pid] = PSProcessEnvMeta(
                termProgram: termProgram,
                itermSessionId: iterm
            )
        }
        return out
    }

    nonisolated static func parsePSCommandListOutput(_ text: String) -> [PSCommandInfo] {
        var out: [PSCommandInfo] = []
        out.reserveCapacity(24)

        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            let fields = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 3, let pid = Int(fields[0]) else { continue }

            let ttyRaw = String(fields[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tty = ttyRaw == "??" || ttyRaw.isEmpty ? nil : ttyRaw
            let command = String(fields[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { continue }

            out.append(PSCommandInfo(pid: pid, tty: tty, command: command))
        }

        return out
    }

    nonisolated static func commandContainsNeedle(_ command: String, needles: [String]) -> Bool {
        let normalizedNeedles = Set(
            needles
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedNeedles.isEmpty else { return false }

        let tokens = splitCommandTokens(command)
        guard !tokens.isEmpty else { return false }

        for candidate in executableNeedleCandidates(from: tokens, depth: 0) {
            if normalizedNeedles.contains(candidate) { return true }
        }
        return false
    }

    nonisolated private static func executableNeedleCandidates(from tokens: [String], depth: Int) -> [String] {
        executableTokenPaths(from: tokens, depth: depth).map(commandBasename)
    }

    /// The unshortened executable tokens a command resolves to, in the same order
    /// `executableNeedleCandidates` yields their basenames. Callers that need to
    /// judge *where* the executable lives (rather than what it is called) use this.
    nonisolated private static func executableTokenPaths(from tokens: [String], depth: Int) -> [String] {
        guard !tokens.isEmpty, depth < 2 else { return [] }
        var index = 0

        while index < tokens.count, isEnvironmentAssignmentToken(tokens[index]) {
            index += 1
        }

        if index < tokens.count, commandBasename(tokens[index]) == "env" {
            index += 1
            while index < tokens.count {
                let token = tokens[index]
                if token.hasPrefix("-") {
                    index += 1
                    continue
                }
                if isEnvironmentAssignmentToken(token) {
                    index += 1
                    continue
                }
                break
            }
        }

        guard index < tokens.count else { return [] }
        let executableToken = tokens[index]
        let executable = commandBasename(executableToken)
        guard !executable.isEmpty else { return [] }

        var out: [String] = [executableToken]
        out.reserveCapacity(3)

        if shellExecutables.contains(executable),
           let commandString = shellCommandString(from: tokens, startAt: index + 1) {
            let nested = splitCommandTokens(commandString)
            out.append(contentsOf: executableTokenPaths(from: nested, depth: depth + 1))
            return out
        }

        if wrapperExecutables.contains(executable),
           let wrapped = firstWrappedExecutableToken(from: tokens, startAt: index + 1, wrapperExecutable: executable) {
            out.append(wrapped)
        }
        return out
    }

    /// True when the command's resolved executable lives inside a macOS `.app` bundle.
    ///
    /// Agent CLIs are matched by scanning `ps` command lines for a needle, but a GUI
    /// app can basename to the same needle: `/Applications/Claude.app/Contents/MacOS/Claude`
    /// and each `Claude Helper` renderer both reduce to "claude". A controlling terminal
    /// used to be the thing separating them, which also (wrongly) excluded headless CLI
    /// runs. Bundle location separates them without depending on a tty.
    nonisolated static func isAppBundleExecutable(_ command: String) -> Bool {
        let paths = executableTokenPaths(from: splitCommandTokens(command), depth: 0)
        guard !paths.isEmpty else { return false }
        return paths.contains(where: isPathInsideAppBundle)
    }

    nonisolated private static func isPathInsideAppBundle(_ token: String) -> Bool {
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !stripped.isEmpty else { return false }
        return stripped.lowercased().contains(".app/contents/")
    }

    /// PIDs matching an agent needle that have *no* controlling terminal.
    ///
    /// These are CLI runs started by launchd, a shell script, or another app —
    /// `claude -p` with stdin on a pipe — so `ps` reports their tty as `??`. GUI
    /// app-bundle executables are excluded because they share the needle basename.
    nonisolated static func headlessAgentPIDs(from infos: [PSCommandInfo], needles: [String]) -> [Int] {
        let pids = infos.lazy
            .filter { $0.tty == nil }
            .filter { commandContainsNeedle($0.command, needles: needles) }
            .filter { !isAppBundleExecutable($0.command) }
            .map(\.pid)
        return Array(Set(pids)).sorted()
    }

    struct AgentProcessMatches {
        var headlessCodex: Set<Int> = []
        var claude: Set<Int> = []
        var headlessClaude: Set<Int> = []
        var openCode: Set<Int> = []
        var headlessOpenCode: Set<Int> = []
        var antigravity: Set<Int> = []
        var headlessAntigravity: Set<Int> = []
    }

    /// Resolve each command once for a presence poll. GUI backends still have
    /// their own discovery paths.
    nonisolated static func agentProcessMatches(from infos: [PSCommandInfo]) -> AgentProcessMatches {
        var matches = AgentProcessMatches()
        for info in infos {
            let paths = executableTokenPaths(from: splitCommandTokens(info.command), depth: 0)
            let hasTTY = info.tty != nil
            guard hasTTY || !paths.contains(where: isPathInsideAppBundle) else { continue }
            for command in paths.lazy.map(commandBasename) {
                switch command {
                case "codex" where !hasTTY:
                    matches.headlessCodex.insert(info.pid)
                case "claude", "claude-code":
                    matches.claude.insert(info.pid)
                    if !hasTTY { matches.headlessClaude.insert(info.pid) }
                case "opencode":
                    matches.openCode.insert(info.pid)
                    if !hasTTY { matches.headlessOpenCode.insert(info.pid) }
                case "agy", "antigravity":
                    if hasTTY { matches.antigravity.insert(info.pid) }
                    else { matches.headlessAntigravity.insert(info.pid) }
                default:
                    break
                }
            }
        }
        return matches
    }

    /// Match the bundled backend, including installations whose app was renamed.
    /// GUI renderers and unrelated `codex` commands are not session owners.
    nonisolated static func codexDesktopPIDs(from infos: [PSCommandInfo]) -> Set<Int> {
        Set(infos.compactMap { info in
            let command = info.command.trimmingCharacters(in: .whitespacesAndNewlines)
            // ps does not quote executable paths containing spaces.
            guard let end = command.range(of: ".app/Contents/Resources/codex"),
                  command.hasPrefix("/") || command.hasPrefix("\"/") || command.hasPrefix("'/") else { return nil }
            let executable = String(command[..<end.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            guard !executable.contains(" /"), !executable.contains(" -") else { return nil }
            let remainder = command[end.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard remainder.first?.isWhitespace == true else { return nil }
            let arguments = splitCommandTokens(remainder)
            guard arguments.contains("app-server") else { return nil }
            return info.pid
        })
    }

    /// Unlike a CLI process, one desktop backend owns several independent threads.
    nonisolated static func codexDesktopPresences(from infos: [Int: LsofPIDInfo],
                                                 eligiblePIDs: Set<Int>,
                                                 now: Date) -> [CodexActivePresence] {
        var result: [CodexActivePresence] = []
        for pid in eligiblePIDs.sorted() {
            guard let info = infos[pid] else { continue }
            for path in Set(info.openSessionLogPaths).sorted() {
                let basename = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                let id = String(basename.suffix(36))
                guard basename.hasPrefix("rollout-"), UUID(uuidString: id) != nil else { continue }
                var presence = CodexActivePresence()
                presence.schemaVersion = 1
                presence.publisher = "agent-sessions-process"
                presence.kind = "desktop"
                presence.source = .codex
                presence.sessionId = id
                presence.sessionLogPath = path
                presence.openSessionLogPaths = [path]
                presence.pid = pid
                presence.lastSeenAt = now
                result.append(presence)
            }
        }
        return result
    }

    nonisolated private static func splitCommandTokens(_ command: String) -> [String] {
        var out: [String] = []
        out.reserveCapacity(8)
        var current = ""
        current.reserveCapacity(command.count)
        var quote: Character?
        var escaping = false

        for ch in command {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }

            if ch == "\\" && quote != "'" {
                escaping = true
                continue
            }

            if let currentQuote = quote {
                if ch == currentQuote {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }

            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }

            if ch == " " || ch == "\t" {
                self.appendToken(current, into: &out)
                current.removeAll(keepingCapacity: true)
                continue
            }
            current.append(ch)
        }

        if escaping { current.append("\\") }
        self.appendToken(current, into: &out)
        return out
    }

    nonisolated private static func appendToken(_ token: String, into out: inout [String]) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        out.append(trimmed)
    }

    nonisolated private static func commandBasename(_ token: String) -> String {
        let stripped = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !stripped.isEmpty else { return "" }
        return URL(fileURLWithPath: stripped).lastPathComponent.lowercased()
    }

    nonisolated private static func isEnvironmentAssignmentToken(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        let key = token[..<eq]
        guard !key.isEmpty else { return false }
        guard key.first == "_" || (key.first?.isLetter ?? false) else { return false }
        return key.dropFirst().allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    nonisolated private static func firstWrappedExecutableToken(from tokens: [String],
                                                                startAt start: Int,
                                                                wrapperExecutable: String) -> String? {
        guard start < tokens.count else { return nil }
        var idx = start
        var canSkipWrapperSubcommand = true
        let skipSubcommands = wrapperSubcommandSkips[wrapperExecutable] ?? []
        while idx < tokens.count {
            let token = tokens[idx]
            if token.hasPrefix("-") {
                idx += 1
                continue
            }
            if isEnvironmentAssignmentToken(token) {
                idx += 1
                continue
            }
            if canSkipWrapperSubcommand, skipSubcommands.contains(commandBasename(token)) {
                canSkipWrapperSubcommand = false
                idx += 1
                continue
            }
            canSkipWrapperSubcommand = false
            return token
        }
        return nil
    }

    nonisolated private static func shellCommandString(from tokens: [String], startAt start: Int) -> String? {
        guard start < tokens.count else { return nil }
        var idx = start
        while idx < tokens.count {
            let token = tokens[idx]
            if token == "-c" || token == "-lc" || token == "-ic" || token == "-lxc" || token == "-xc" {
                let next = idx + 1
                return next < tokens.count ? tokens[next] : nil
            }
            idx += 1
        }
        return nil
    }

    nonisolated private static let shellExecutables: Set<String> = [
        "bash", "sh", "zsh", "fish", "ksh", "dash", "tcsh"
    ]

    nonisolated private static let wrapperExecutables: Set<String> = [
        "node", "bun", "deno", "python", "python3", "ruby", "perl", "npx", "pnpm", "npm", "yarn", "yarnpkg", "uv", "uvx", "tsx"
    ]

    nonisolated private static let wrapperSubcommandSkips: [String: Set<String>] = [
        "pnpm": ["dlx", "exec"],
        "npm": ["exec", "x"],
        "yarn": ["dlx", "exec"],
        "yarnpkg": ["dlx", "exec"]
    ]
}

private enum LenientISO8601 {
    private static let lock = NSLock()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parse(_ s: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let d = fractional.date(from: s) { return d }
        return plain.date(from: s)
    }
}
