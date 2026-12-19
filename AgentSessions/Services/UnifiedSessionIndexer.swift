import Foundation
import Combine
import SwiftUI
#if os(macOS)
import IOKit.ps
#endif

/// Composite snapshot of all monitored files in a source's directories.
/// Changes to ANY tracked file (not just the global latest) produce a different snapshot.
struct DirectorySignatureSnapshot: Equatable {
    let fileCount: Int
    /// Hasher uses a per-process random seed (SE-0206), so this value is only
    /// meaningful for comparisons within the same process lifetime.
    let combinedHash: Int
    let newestModifiedAt: Date?

    static let empty = DirectorySignatureSnapshot(fileCount: 0, combinedHash: 0, newestModifiedAt: nil)

    static func from(_ signatures: [(path: String, modifiedAt: Date)],
                     revisions: [SessionFileStat] = []) -> DirectorySignatureSnapshot {
        guard !signatures.isEmpty else { return .empty }
        var hasher = Hasher()
        for sig in signatures.sorted(by: { $0.path < $1.path }) {
            hasher.combine(sig.path)
            hasher.combine(sig.modifiedAt)
        }
        for revision in revisions { hasher.combine(revision) }
        return DirectorySignatureSnapshot(
            fileCount: signatures.count,
            combinedHash: hasher.finalize(),
            newestModifiedAt: signatures.max(by: { $0.modifiedAt < $1.modifiedAt })?.modifiedAt
        )
    }
}

/// Keeps the frequent OpenCode monitor on metadata reads after the database
/// schema has been validated once. A valid database stays cached across normal
/// WAL appends; an invalid database also keys on WAL metadata so a schema first
/// created in WAL is rechecked before its eventual checkpoint.
private final class OpenCodeDatabaseValidationCache: @unchecked Sendable {
    private struct FileToken: Equatable {
        let modifiedAt: Date
        let size: Int
        let resourceIdentifier: String
    }

    private struct Entry {
        let database: FileToken
        let wal: FileToken?
        let isValid: Bool
    }

    private let lock = NSLock()
    private var entriesByPath: [String: Entry] = [:]

    func isValid(database: URL, customRoot: String?) -> Bool {
        guard let databaseToken = token(for: database) else { return false }
        let walToken = token(for: URL(fileURLWithPath: database.path + "-wal"))

        lock.lock()
        if let cached = entriesByPath[database.path], cached.database == databaseToken {
            if cached.isValid || cached.wal == walToken {
                lock.unlock()
                return cached.isValid
            }
        }
        lock.unlock()

        let valid = OpenCodeBackendDetector.isSQLiteAvailable(customRoot: customRoot)
        lock.lock()
        if valid {
            entriesByPath[database.path] = Entry(database: databaseToken, wal: walToken, isValid: true)
        } else {
            // The boolean detector also reports SQLite BUSY/IO/prepare errors as
            // false. Do not pin a transient read failure to unchanged metadata.
            entriesByPath.removeValue(forKey: database.path)
        }
        lock.unlock()
        return valid
    }

    private func token(for url: URL) -> FileToken? {
        let values = try? url.resourceValues(forKeys: [
            .contentModificationDateKey,
            .fileSizeKey,
            .fileResourceIdentifierKey,
            .isRegularFileKey
        ])
        guard values?.isRegularFile == true,
              let modifiedAt = values?.contentModificationDate,
              let size = values?.fileSize else { return nil }
        return FileToken(
            modifiedAt: modifiedAt,
            size: size,
            resourceIdentifier: String(describing: values?.fileResourceIdentifier)
        )
    }
}

/// Aggregates all agent sessions into a single list with unified filters and search.
final class UnifiedSessionIndexer: ObservableObject {
    private static let openCodeDatabaseValidationCache = OpenCodeDatabaseValidationCache()
    enum CoreIndexingDisplayMode: Equatable {
        case idle
        case indexing
        case syncing
    }

    struct FocusedSessionRefreshIntervals {
        let activeOnAC: TimeInterval
        let activeOnBattery: TimeInterval
        let inactiveOnAC: TimeInterval
        let inactiveOnBattery: TimeInterval
    }

    private static let defaultFocusedSessionRefreshIntervals = FocusedSessionRefreshIntervals(
        activeOnAC: 8,
        activeOnBattery: 12,
        inactiveOnAC: 20,
        inactiveOnBattery: 60
    )
    private static let focusedSessionRefreshIntervalsBySource: [SessionSource: FocusedSessionRefreshIntervals] = [
        .codex: FocusedSessionRefreshIntervals(
            activeOnAC: 4,
            activeOnBattery: 8,
            inactiveOnAC: 20,
            inactiveOnBattery: 60
        ),
        .claude: FocusedSessionRefreshIntervals(
            activeOnAC: 6,
            activeOnBattery: 10,
            inactiveOnAC: 25,
            inactiveOnBattery: 60
        )
    ]
    /// Focused-monitor freshness token. Internal (not private) so the provider-neutral
    /// logical-signature helper below is unit-testable per source.
    struct FileSignature: Equatable {
        let path: String
        let modifiedAt: Date
        let size: Int64
        /// Directory-artifact manifest revision (see
        /// `SessionSourceDescriptor.artifactRevision`). nil for ordinary file stats —
        /// the default keeps every existing construction site unchanged while the
        /// revision participates in `Equatable` state wherever it is set.
        let manifestRevision: String?

        init(path: String,
             modifiedAt: Date,
             size: Int64,
             manifestRevision: String? = nil) {
            self.path = path
            self.modifiedAt = modifiedAt
            self.size = size
            self.manifestRevision = manifestRevision
        }
    }

    private struct FocusedSessionContext: Equatable {
        let source: SessionSource
        let sessionID: String
        let filePath: String
    }

    // Internal rather than private (SPEC §3.4 visibility amendment): `SourceRuntime` lives
    // in another file and names this enum in `ProviderHandle.reloadFocusedSession`. Nothing
    // depended on the privateness — every use is still inside this file.
    enum FocusedReloadTrigger {
        case selection
        case monitor
        case manual
    }

    // MARK: - ProviderHandle (SPEC §3.4)
    //
    // The type-erased pipeline surface one source exposes. Built by that source's
    // `makeRuntime` (next to its descriptor) and carried on `SourceRuntime`.
    //
    // RETAIN-CYCLE RULE: every closure captures the concrete indexer instance and nothing
    // else — no `self`, no catalog, no view — so this indexer's `deinit` keeps running even
    // though it holds the handles.
    //
    // As of Task 7 this is the ONLY surface this indexer has onto a provider: there are no
    // concrete indexer properties left, every pipeline is an array fold over
    // `orderedSources.map { handle($0).x }`, and every former per-source switch is a
    // handle or dictionary read.
    struct ProviderHandle {
        enum SearchIdentitySnapshots {
            case notApplicable
            case provider(@MainActor () -> SearchIngestService.IdentitySnapshot?)

            var isApplicable: Bool {
                if case .provider = self { return true }
                return false
            }

            @MainActor
            func current() -> SearchIngestService.IdentitySnapshot? {
                guard case .provider(let snapshot) = self else { return nil }
                return snapshot()
            }
        }

        enum SearchLivePathSnapshots {
            case notApplicable
            case provider(@MainActor () -> Set<String>?)

            var isApplicable: Bool {
                if case .provider = self { return true }
                return false
            }

            @MainActor
            func current() -> Set<String>? {
                guard case .provider(let snapshot) = self else { return nil }
                return snapshot()
            }
        }

        let allSessions: AnyPublisher<[Session], Never>
        let isIndexing: AnyPublisher<Bool, Never>
        let isProcessingTranscripts: AnyPublisher<Bool, Never>
        let filesProcessed: AnyPublisher<Int, Never>
        let totalFiles: AnyPublisher<Int, Never>
        let indexingError: AnyPublisher<String?, Never>
        let launchPhase: AnyPublisher<LaunchPhase, Never>
        let currentSessions: @MainActor () -> [Session]
        let currentIsIndexing: @MainActor () -> Bool
        let currentLaunchPhase: @MainActor () -> LaunchPhase
        let searchIdentitySnapshots: SearchIdentitySnapshots
        let searchLivePathSnapshots: SearchLivePathSnapshots
        /// **Contract: this must publish `isIndexing = true` before it returns.**
        ///
        /// `performProviderRefresh` calls it and then immediately polls `currentIsIndexing()`
        /// to learn when the refresh finished, because only then is the session list current
        /// enough to hand to search ingest. An indexer that defers the flag — a main-queue
        /// hop, a `Task`, a debounce — makes that first poll read `false`, so the wait loop
        /// exits after zero iterations and the caller proceeds as if the refresh were done.
        /// The damage is silent and provider-local: the launch/manual kick ingests the
        /// *pre-refresh* list (empty at launch), and on the `.monitor` path the before/after
        /// `SessionListFingerprint` pair straddles a wait that never waited, comes out equal,
        /// and suppresses the kick outright. That source's search corpus then stops advancing
        /// while its session list stays perfectly correct — nothing fails, nothing logs.
        /// Claude shipped exactly this and went nine days without indexing a session for
        /// search. Pinned for Claude by
        /// `SessionProviderCatalogTests.testRefreshPublishesIsIndexingBeforeItReturns`; a new
        /// source owes the same contract, so set the flag synchronously the way
        /// `SessionIndexer.refresh` does rather than inside a deferred publish.
        let refresh: @MainActor (IndexRefreshMode, IndexRefreshTrigger, IndexRefreshExecutionProfile) -> Void
        /// Cancels the provider's current core refresh and waits for its detached worker
        /// to exit. Explicit work uses this only when replacing a monitor lease, so stale
        /// persistence cannot race the replacement generation.
        let cancelRefreshAndWait: @Sendable () async -> Void
        /// Maps the trigger onto this indexer's own nominal `ReloadReason` internally.
        /// NO enablement guard here — callers guard (SPEC §3.4).
        let reloadFocusedSession: @MainActor (_ sessionID: String, _ force: Bool, _ trigger: FocusedReloadTrigger) -> Void

        init(allSessions: AnyPublisher<[Session], Never>,
             isIndexing: AnyPublisher<Bool, Never>,
             isProcessingTranscripts: AnyPublisher<Bool, Never>,
             filesProcessed: AnyPublisher<Int, Never>,
             totalFiles: AnyPublisher<Int, Never>,
             indexingError: AnyPublisher<String?, Never>,
             launchPhase: AnyPublisher<LaunchPhase, Never>,
             currentSessions: @escaping @MainActor () -> [Session],
             currentIsIndexing: @escaping @MainActor () -> Bool,
             currentLaunchPhase: @escaping @MainActor () -> LaunchPhase,
             searchIdentitySnapshots: SearchIdentitySnapshots,
             searchLivePathSnapshots: SearchLivePathSnapshots = .notApplicable,
             refresh: @escaping @MainActor (IndexRefreshMode, IndexRefreshTrigger, IndexRefreshExecutionProfile) -> Void,
             cancelRefreshAndWait: @escaping @Sendable () async -> Void = {},
             reloadFocusedSession: @escaping @MainActor (String, Bool, FocusedReloadTrigger) -> Void) {
            self.allSessions = allSessions
            self.isIndexing = isIndexing
            self.isProcessingTranscripts = isProcessingTranscripts
            self.filesProcessed = filesProcessed
            self.totalFiles = totalFiles
            self.indexingError = indexingError
            self.launchPhase = launchPhase
            self.currentSessions = currentSessions
            self.currentIsIndexing = currentIsIndexing
            self.currentLaunchPhase = currentLaunchPhase
            self.searchIdentitySnapshots = searchIdentitySnapshots
            self.searchLivePathSnapshots = searchLivePathSnapshots
            self.refresh = refresh
            self.cancelRefreshAndWait = cancelRefreshAndWait
            self.reloadFocusedSession = reloadFocusedSession
        }
    }


    /// Limits the number of providers doing filesystem/parsing work at once. The individual
    /// indexers still own their cancellation and per-file yielding, but a launch with every
    /// provider enabled must not turn those small worker pools into one large process-wide
    /// burst.
    private actor ProviderRefreshLimiter {
        private let maximumConcurrent: Int
        private var active = 0

        init(maximumConcurrent: Int) {
            self.maximumConcurrent = max(1, maximumConcurrent)
        }

        func acquire() async -> Bool {
            while active >= maximumConcurrent {
                guard !Task.isCancelled else { return false }
                do {
                    try await Task.sleep(nanoseconds: 50_000_000)
                } catch {
                    return false
                }
            }
            guard !Task.isCancelled else { return false }
            active += 1
            return true
        }

        func tryAcquire() -> Bool {
            guard active < maximumConcurrent else { return false }
            active += 1
            return true
        }

        func release() {
            active = max(0, active - 1)
        }
    }

    @MainActor
    final class ProviderRefreshCoordinator {
        enum RequestResult: Equatable {
            case startNow(UUID)
            case scheduleAfter(TimeInterval, UUID)
            case queued
            /// A higher-priority explicit request receives a new lease and starts now.
            /// Every continuation of the displaced monitor carries its old lease, so it
            /// can neither launch, ingest, nor finish the replacement.
            case replaceMonitor(UUID)
        }

        enum FinishResult: Equatable {
            case stale
            case idle
            case followUp(delay: TimeInterval, trigger: IndexRefreshTrigger, lease: UUID)
        }

        private struct State {
            var inFlight: Bool = false
            var activeLease: UUID?
            var activeTrigger: IndexRefreshTrigger?
            var pendingTrigger: IndexRefreshTrigger?
            var lastStartedAt: Date? = nil
        }

        private let coalesceWindowSeconds: TimeInterval
        private var states: [SessionSource: State] = [:]

        init(coalesceWindowSeconds: TimeInterval) {
            self.coalesceWindowSeconds = max(0, coalesceWindowSeconds)
        }

        func request(source: SessionSource,
                     trigger: IndexRefreshTrigger,
                     now: Date = Date()) -> RequestResult {
            var state = states[source] ?? State()
            if state.inFlight {
                if state.activeTrigger == .monitor,
                   trigger == .manual || trigger == .cleanup {
                    let replacementLease = UUID()
                    state.pendingTrigger = Self.higherPriority(state.pendingTrigger, .monitor)
                    state.activeLease = replacementLease
                    state.activeTrigger = trigger
                    states[source] = state
                    return .replaceMonitor(replacementLease)
                }
                state.pendingTrigger = Self.higherPriority(state.pendingTrigger, trigger)
                states[source] = state
                return .queued
            }

            if let last = state.lastStartedAt {
                let elapsed = now.timeIntervalSince(last)
                if elapsed < coalesceWindowSeconds {
                    let delay = max(0, coalesceWindowSeconds - elapsed)
                    let lease = UUID()
                    state.inFlight = true
                    state.activeLease = lease
                    state.activeTrigger = trigger
                    state.pendingTrigger = nil
                    states[source] = state
                    return .scheduleAfter(delay, lease)
                }
            }

            let lease = UUID()
            state.inFlight = true
            state.activeLease = lease
            state.activeTrigger = trigger
            state.pendingTrigger = nil
            states[source] = state
            return .startNow(lease)
        }

        func activeTrigger(source: SessionSource, lease: UUID) -> IndexRefreshTrigger? {
            guard let state = states[source], state.activeLease == lease else { return nil }
            return state.activeTrigger
        }

        func owns(source: SessionSource, lease: UUID) -> Bool {
            states[source]?.activeLease == lease
        }

        /// Records an actual provider launch, not a coalescing reservation. This keeps
        /// a monitor abandoned by scrolling from moving the next eligible start time.
        func beginProviderLaunch(source: SessionSource,
                                 lease: UUID,
                                 now: Date = Date()) -> IndexRefreshTrigger? {
            guard var state = states[source], state.inFlight,
                  state.activeLease == lease,
                  let trigger = state.activeTrigger else { return nil }
            state.lastStartedAt = now
            states[source] = state
            return trigger
        }

        func finish(source: SessionSource,
                    lease: UUID,
                    now: Date = Date()) -> FinishResult {
            var state = states[source] ?? State()
            guard state.activeLease == lease else { return .stale }
            state.inFlight = false
            state.activeLease = nil
            state.activeTrigger = nil
            let pendingTrigger = state.pendingTrigger
            state.pendingTrigger = nil
            states[source] = state

            guard let pendingTrigger else { return .idle }
            let elapsed = now.timeIntervalSince(state.lastStartedAt ?? .distantPast)
            let delay = max(0, coalesceWindowSeconds - elapsed)
            let nextLease = UUID()
            state.inFlight = true
            state.activeLease = nextLease
            state.activeTrigger = pendingTrigger
            states[source] = state
            return .followUp(delay: delay, trigger: pendingTrigger, lease: nextLease)
        }

        static func higherPriority(_ existing: IndexRefreshTrigger?,
                                   _ incoming: IndexRefreshTrigger) -> IndexRefreshTrigger {
            guard let existing else { return incoming }
            return priority(incoming) > priority(existing) ? incoming : existing
        }

        private static func priority(_ trigger: IndexRefreshTrigger) -> Int {
            switch trigger {
            case .monitor: return 0
            case .providerEnabled: return 1
            case .launch: return 2
            case .manual: return 3
            case .cleanup: return 4
            }
        }
    }

    // Lightweight favorites store (UserDefaults overlay)
    struct FavoritesStore {
        struct Snapshot {
            let legacyIDs: Set<String>
            let scopedKeys: Set<StarredSessionKey>

            func contains(id: String, source: SessionSource) -> Bool {
                if scopedKeys.contains(.init(source: source, id: id)) { return true }
                return legacyIDs.contains(id)
            }
        }

        init(defaults: UserDefaults = .standard) {
            store = StarredSessionsStore(defaults: defaults)
        }
        private(set) var store: StarredSessionsStore
        func contains(id: String, source: SessionSource) -> Bool { store.contains(id: id, source: source) }
        mutating func toggle(id: String, source: SessionSource) -> Bool { store.toggle(id: id, source: source) }
        func snapshot() -> Snapshot {
            Snapshot(legacyIDs: store.legacyIDs, scopedKeys: store.scopedKeys)
        }
    }

    /// Which providers were switched on at the instant an aggregation pass was assembled.
    ///
    /// Keyed by source rather than twelve named `Bool`s: the aggregation pipeline reads
    /// enablement as a dictionary now, so a new source needs no field here at all.
    /// An absent key reads as disabled, which is also what the empty snapshot means.
    struct AgentEnablementSnapshot {
        let enabled: [SessionSource: Bool]

        func isEnabled(_ source: SessionSource) -> Bool { enabled[source] ?? false }
    }

    /// One aggregation pass's inputs: every source's current session list, keyed by source
    /// (registry order is re-imposed by `mergedAggregationResult`, which walks
    /// `SessionSource.allCases`), plus the favorites overlay and the enablement snapshot.
    struct SessionAggregationWork {
        let lists: [SessionSource: [Session]]
        let favoritesSnapshot: FavoritesStore.Snapshot
        let favoritesVersion: UInt64
        let enablement: AgentEnablementSnapshot

        static let empty = SessionAggregationWork(
            lists: [:],
            favoritesSnapshot: FavoritesStore.Snapshot(legacyIDs: [], scopedKeys: []),
            favoritesVersion: 0,
            enablement: AgentEnablementSnapshot(enabled: [:])
        )
    }
    struct SessionAggregationResult {
        let sessions: [Session]
        let favoritesVersion: UInt64
    }
    /// Small membership key for the unified search dataset. Contains BOTH the
    /// source and the session id so the same id under different sources counts
    /// as distinct. Deliberately excludes cwd, title, and events.
    struct SearchDatasetMembershipKey: Hashable, Sendable {
        let source: SessionSource
        let id: String
    }
    /// Pure membership seam: derives the dataset membership from sessions.
    static func searchDatasetMembership(for sessions: [Session]) -> Set<SearchDatasetMembershipKey> {
        Set(sessions.map { SearchDatasetMembershipKey(source: $0.source, id: $0.id) })
    }
    /// Pure revision seam: returns the advanced revision when membership
    /// differs, otherwise nil. Reorder and metadata-only changes compare equal.
    static func advancedSearchDatasetMembershipRevision(from old: Set<SearchDatasetMembershipKey>,
                                                        to new: Set<SearchDatasetMembershipKey>,
                                                        current: UInt64) -> UInt64? {
        guard old != new else { return nil }
        return current &+ 1
    }
    /// Centralized authoritative publish for `allSessions`. Compares the new
    /// (source, id) membership with the stored membership and increments
    /// `searchDatasetMembershipRevision` only on addition/removal/source+id
    /// change. All authoritative array replacements must route through here.
    private func publishUnifiedAllSessions(_ sessions: [Session]) {
        allSessions = sessions
        let newMembership = Self.searchDatasetMembership(for: sessions)
        if let advanced = Self.advancedSearchDatasetMembershipRevision(from: storedSearchDatasetMembership,
                                                                       to: newMembership,
                                                                       current: searchDatasetMembershipRevision) {
            storedSearchDatasetMembership = newMembership
            searchDatasetMembershipRevision = advanced
        }
    }
    struct CoreIndexingProgress: Equatable {
        let processed: Int
        let total: Int
        let activeSources: Int
        let totalSources: Int

        static let empty = CoreIndexingProgress(processed: 0, total: 0, activeSources: 0, totalSources: 0)

        var percent: Int? {
            guard total > 0 else { return nil }
            let clamped = min(max(processed, 0), total)
            return Int((Double(clamped) / Double(total)) * 100.0)
        }
    }
    struct CoreProviderSnapshot {
        let source: SessionSource
        let enabled: Bool
        let indexing: Bool
        let processed: Int
        let total: Int
    }
    @Published private(set) var allSessions: [Session] = []
    /// Monotonically increasing revision for the unified dataset membership.
    /// Advances only when the set of (source, id) pairs changes (addition,
    /// removal, or source+id change). Reorder and metadata/hydration
    /// replacement with identical membership leave it unchanged.
    @Published private(set) var searchDatasetMembershipRevision: UInt64 = 0
    private var storedSearchDatasetMembership: Set<SearchDatasetMembershipKey> = []
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var launchState: LaunchState = .idle

    // Filters (unified)
    @Published var query: String = ""
    @Published var queryDraft: String = ""
    @Published var dateFrom: Date? = nil
    @Published var dateTo: Date? = nil
    @Published var selectedModel: String? = nil
    @Published var selectedKinds: Set<SessionEventKind> = Set(SessionEventKind.allCases)
    @Published var projectSelection: ProjectSelection? = nil
    @Published private(set) var hiddenProjectRoots = HiddenProjects.roots()
    @Published var hasCommandsOnly: Bool = UserDefaults.standard.bool(forKey: "UnifiedHasCommandsOnly") {
        didSet {
            UserDefaults.standard.set(hasCommandsOnly, forKey: "UnifiedHasCommandsOnly")
            recomputeNow()
        }
    }
    @Published var showArchivedCodexDesktopOnly: Bool = UserDefaults.standard.bool(forKey: PreferencesKey.Unified.showArchivedCodexDesktopOnly) {
        didSet {
            UserDefaults.standard.set(showArchivedCodexDesktopOnly, forKey: PreferencesKey.Unified.showArchivedCodexDesktopOnly)
            recomputeNow()
        }
    }
    @Published var showArchivedClaudeDesktopOnly: Bool = UserDefaults.standard.bool(forKey: PreferencesKey.Unified.showArchivedClaudeDesktopOnly) {
        didSet {
            UserDefaults.standard.set(showArchivedClaudeDesktopOnly, forKey: PreferencesKey.Unified.showArchivedClaudeDesktopOnly)
            recomputeNow()
        }
    }

    /// Read-only overlay of Claude Desktop + Cowork sidecar records, keyed by cliSessionId
    /// (== a session's codexInternalSessionIDHint for Code-tab transcripts).
    @Published private(set) var claudeArchive: [String: ClaudeDesktopSidecarRecord] = [:]

    func isArchivedClaudeDesktop(_ session: Session) -> Bool {
        guard session.source == .claude, let key = session.claudeArchiveJoinKey else { return false }
        return claudeArchive[key]?.isArchived == true
    }

    func claudeArchiveSidecarPath(for session: Session) -> String? {
        guard session.source == .claude, let key = session.claudeArchiveJoinKey else { return nil }
        return claudeArchive[key]?.sidecarPath
    }

    /// The name Claude Desktop shows for this session (sidecar `title`), if any. AS otherwise
    /// derives the list title from the first user prompt, which differs from the Desktop name.
    func claudeDesktopTitle(for session: Session) -> String? {
        guard session.source == .claude, let key = session.claudeArchiveJoinKey else { return nil }
        guard let title = claudeArchive[key]?.title, !title.isEmpty else { return nil }
        return title
    }

    var archivedClaudeSessionIDs: Set<String> {
        Set(claudeArchive.compactMap { $0.value.isArchived ? $0.key : nil })
    }

    func rebuildClaudeArchiveOverlay() {
        let records = ClaudeDesktopSessionTitles.records(roots: ClaudeDesktopSessionTitles.defaultRoots())
        if records != claudeArchive { claudeArchive = records }
    }

    func applyOptimisticClaudeArchive(_ record: ClaudeDesktopSidecarRecord, for key: String) {
        claudeArchive[key] = record
    }

    /// The source-filter state every pipeline and policy read below consults, and the one
    /// the named `include…` properties write through.
    ///
    /// The named properties stay because views bind to them (`$unified.includeCodex` etc.); this
    /// dictionary is their backing store, so `isIncluded(_:)` is a lookup rather than a
    /// twelve-arm switch and the filter pipelines fold one publisher instead of a
    /// `CombineLatest` pyramid. Complete by construction — one entry per `SessionSource`.
    @Published private(set) var includedBySource: [SessionSource: Bool] =
        Dictionary(uniqueKeysWithValues: SessionSource.allCases.map { ($0, UnifiedSessionIndexer.storedInclude($0)) })

    /// Every provider's current enabled state — the single source of truth for "which
    /// providers are on right now", mirrored out to the named `…AgentEnabled` properties
    /// that views bind to. Read by `isAgentEnabled`, `enabledAnalyticsSources()`, the
    /// enablement-sync diff, and (as `$enablementBySource`) every aggregation pipeline.
    @Published private(set) var enablementBySource: [SessionSource: Bool] =
        Dictionary(uniqueKeysWithValues: SessionSource.allCases.map { ($0, AgentEnablement.isEnabled($0)) })

    /// K2: the persisted key is the descriptor's `includeKey`, i.e. the same
    /// `PreferencesKey.Include.*` literal each property used to name inline.
    private static func storedInclude(_ source: SessionSource) -> Bool {
        let key = SessionSourceRegistry.descriptor(for: source).includeKey
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// The shared body of all named `include…` `didSet`s: persist, update the backing
    /// dictionary (which is what republishes the filter pipelines), recompute.
    private func applyInclude(_ source: SessionSource, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: SessionSourceRegistry.descriptor(for: source).includeKey)
        if includedBySource[source] != value { includedBySource[source] = value }
        recomputeNow()
    }

    // Source filters (persisted with @Published for Combine compatibility)
    @Published var includeCodex: Bool = UnifiedSessionIndexer.storedInclude(.codex) {
        didSet { applyInclude(.codex, includeCodex) }
    }
    @Published var includeClaude: Bool = UnifiedSessionIndexer.storedInclude(.claude) {
        didSet { applyInclude(.claude, includeClaude) }
    }
    @Published var includeAntigravity: Bool = UnifiedSessionIndexer.storedInclude(.antigravity) {
        didSet { applyInclude(.antigravity, includeAntigravity) }
    }
    @Published var includeOpenCode: Bool = UnifiedSessionIndexer.storedInclude(.opencode) {
        didSet { applyInclude(.opencode, includeOpenCode) }
    }
    @Published var includeHermes: Bool = UnifiedSessionIndexer.storedInclude(.hermes) {
        didSet { applyInclude(.hermes, includeHermes) }
    }
    @Published var includeCopilot: Bool = UnifiedSessionIndexer.storedInclude(.copilot) {
        didSet { applyInclude(.copilot, includeCopilot) }
    }
    @Published var includeDroid: Bool = UnifiedSessionIndexer.storedInclude(.droid) {
        didSet { applyInclude(.droid, includeDroid) }
    }
    @Published var includeOpenClaw: Bool = UnifiedSessionIndexer.storedInclude(.openclaw) {
        didSet { applyInclude(.openclaw, includeOpenClaw) }
    }
    @Published var includeCursor: Bool = UnifiedSessionIndexer.storedInclude(.cursor) {
        didSet { applyInclude(.cursor, includeCursor) }
    }
    @Published var includePi: Bool = UnifiedSessionIndexer.storedInclude(.pi) {
        didSet { applyInclude(.pi, includePi) }
    }
    @Published var includeKimi: Bool = UnifiedSessionIndexer.storedInclude(.kimi) {
        didSet { applyInclude(.kimi, includeKimi) }
    }
    @Published var includeGrok: Bool = UnifiedSessionIndexer.storedInclude(.grok) {
        didSet { applyInclude(.grok, includeGrok) }
    }
    @Published var includeQwen: Bool = UnifiedSessionIndexer.storedInclude(.qwen) {
        didSet { applyInclude(.qwen, includeQwen) }
    }
    @Published var includeDevin: Bool = UnifiedSessionIndexer.storedInclude(.devin) {
        didSet { applyInclude(.devin, includeDevin) }
    }
    @Published var includeFx: Bool = UnifiedSessionIndexer.storedInclude(.fx) {
        didSet { applyInclude(.fx, includeFx) }
    }
    @Published var includeCline: Bool = UnifiedSessionIndexer.storedInclude(.cline) {
        didSet { applyInclude(.cline, includeCline) }
    }
    @Published var includeDeepSeekHarness: Bool = UnifiedSessionIndexer.storedInclude(.deepseekHarness) {
        didSet { applyInclude(.deepseekHarness, includeDeepSeekHarness) }
    }

    // Global agent enablement (drives app-wide availability). These twelve are read-only
    // mirrors of `enablementBySource` for the views that bind to them by name; the
    // dictionary is what the pipelines and policies consult.
    //
    // SPEC §8.3: `openClawAgentEnabled` used to seed itself from a bespoke
    // `object(forKey:) as? Bool ?? false` read instead of `AgentEnablement.isEnabled`,
    // the only provider that deviated. It now follows the same rule as the other eleven.
    @Published private(set) var codexAgentEnabled: Bool = AgentEnablement.isEnabled(.codex)
    @Published private(set) var claudeAgentEnabled: Bool = AgentEnablement.isEnabled(.claude)
    @Published private(set) var antigravityAgentEnabled: Bool = AgentEnablement.isEnabled(.antigravity)
    @Published private(set) var openCodeAgentEnabled: Bool = AgentEnablement.isEnabled(.opencode)
    @Published private(set) var hermesAgentEnabled: Bool = AgentEnablement.isEnabled(.hermes)
    @Published private(set) var copilotAgentEnabled: Bool = AgentEnablement.isEnabled(.copilot)
    @Published private(set) var droidAgentEnabled: Bool = AgentEnablement.isEnabled(.droid)
    @Published private(set) var openClawAgentEnabled: Bool = AgentEnablement.isEnabled(.openclaw)
    @Published private(set) var cursorAgentEnabled: Bool = AgentEnablement.isEnabled(.cursor)
    @Published private(set) var piAgentEnabled: Bool = AgentEnablement.isEnabled(.pi)
    @Published private(set) var kimiAgentEnabled: Bool = AgentEnablement.isEnabled(.kimi)
    @Published private(set) var grokAgentEnabled: Bool = AgentEnablement.isEnabled(.grok)
    @Published private(set) var qwenAgentEnabled: Bool = AgentEnablement.isEnabled(.qwen)
    @Published private(set) var devinAgentEnabled: Bool = AgentEnablement.isEnabled(.devin)
    @Published private(set) var fxAgentEnabled: Bool = AgentEnablement.isEnabled(.fx)
    @Published private(set) var clineAgentEnabled: Bool = AgentEnablement.isEnabled(.cline)
    @Published private(set) var deepSeekHarnessAgentEnabled: Bool = AgentEnablement.isEnabled(.deepseekHarness)

    /// Providers detected on disk that the user hasn't been notified about yet.
    @Published private(set) var newlyAvailableProviders: [SessionSource] = []

    // Sorting
    struct SessionSortDescriptor: Equatable { let key: Key; let ascending: Bool; enum Key { case modified, msgs, repo, title, agent, size } }
    @Published var sortDescriptor: SessionSortDescriptor = .init(key: .modified, ascending: false)

    // Indexing state aggregation
    @Published private(set) var isIndexing: Bool = false {
        didSet {
            guard oldValue != isIndexing else { return }
            let metrics = SearchResponsivenessMetrics.shared
            if isIndexing { discoveryMetricSpan = metrics.beginSpan(.discovery) }
            else if let span = discoveryMetricSpan { metrics.end(span); discoveryMetricSpan = nil }
        }
    }
    private var discoveryMetricSpan: SearchResponsivenessSpan?
    @Published private(set) var isProcessingTranscripts: Bool = false
    @Published private(set) var coreIndexingProgress: CoreIndexingProgress = .empty
    @Published private(set) var coreIndexingDisplayMode: CoreIndexingDisplayMode = .idle
    @Published private(set) var indexingError: String? = nil
    @Published var showFavoritesOnly: Bool = UserDefaults.standard.bool(forKey: "ShowFavoritesOnly") {
        didSet {
            UserDefaults.standard.set(showFavoritesOnly, forKey: "ShowFavoritesOnly")
            recomputeNow()
        }
    }

    @AppStorage("HideZeroMessageSessions") private var hideZeroMessageSessionsPref: Bool = true {
        didSet { recomputeNow() }
    }
    @AppStorage("HideLowMessageSessions") private var hideLowMessageSessionsPref: Bool = true {
        didSet { recomputeNow() }
    }
    @AppStorage(PreferencesKey.showHousekeepingSessions) private var showHousekeepingSessionsPref: Bool = false {
        didSet { recomputeNow() }
    }

    /// Every source's type-erased pipeline surface, from the catalog this indexer was built
    /// with. This replaces the twelve concrete indexer properties: nothing below names a
    /// provider class any more, so a new source adds no line to this file.
    private let handles: [SessionSource: ProviderHandle]

    /// Registry order — the order every array fold below emits in, the order
    /// `mergedAggregationResult` appends in, and the order `indexingError` prefers in.
    private let orderedSources: [SessionSource] = SessionSource.allCases

    /// Non-optional by design, matching `SessionProviderCatalog`'s own subscript: `init`
    /// refuses to build without a handle for every source, so a miss here is a wiring bug.
    private func handle(_ source: SessionSource) -> ProviderHandle {
        guard let handle = handles[source] else {
            preconditionFailure("UnifiedSessionIndexer has no handle for \(source)")
        }
        return handle
    }

    private static let aggregationQueue = DispatchQueue(label: "UnifiedSessionIndexer.Aggregation", qos: .userInitiated)
    private var cancellables = Set<AnyCancellable>()
    /// Key-filtered defaults observers: the raw `didChangeNotification` fires on
    /// every process-wide defaults write (incl. AppKit window/splitview
    /// bookkeeping); these narrow to only the keys each subscriber consults so
    /// unrelated writes no longer trigger a full recompute. See
    /// AgentSessions/Support/FilteredDefaultsObserver.swift.
    private var enablementSyncDefaultsObserver: FilteredDefaultsObserver?
    private var recomputeDefaultsObserver: FilteredDefaultsObserver?
    private var favorites = FavoritesStore()
    private var favoritesSnapshotVersion: UInt64 = 0
    private let favoritesAggregationVersion = CurrentValueSubject<UInt64, Never>(0)
    private var hasPublishedInitialSessions = false
    @Published private(set) var analyticsPhase: AnalyticsIndexPhase = .idle
    @Published private(set) var analyticsBuildProgress: AnalyticsBuildProgress = .empty
    @Published private(set) var analyticsLastBuiltAt: Date? = nil
    @Published private(set) var analyticsIsStale: Bool = false
    @MainActor private var analyticsProgressBySource: [String: (processed: Int, total: Int)] = [:]
    private var analyticsBuildTask: Task<Void, Never>?
    var isAnalyticsIndexing: Bool { analyticsPhase == .queued || analyticsPhase == .building }
    private static let analyticsSupportedSources = AnalyticsSourceSupport.rawValues
    private static var analyticsBackfillVersion: Int { AnalyticsIndexPhase.backfillVersion }
    private static let analyticsLastBuiltAtDefaultsKey = "AnalyticsLastBuiltAt"
    private let providerRefreshCoordinator: ProviderRefreshCoordinator
    private let providerRefreshLimiter = ProviderRefreshLimiter(maximumConcurrent: 2)
    /// Sources requested by the current unified refresh that are waiting for a bounded
    /// provider slot or are already refreshing. This keeps the footer in an indexing state
    /// during the queue gap between two providers, when no individual provider publisher has
    /// started the next scan yet.
    private var pendingProviderRefreshSources: Set<SessionSource> = []
    /// One `SearchIngestService` (and its `IndexDB` handle) for this indexer's lifetime,
    /// shared across every source's search-ingest run — mirrors `AnalyticsIndexer`'s
    /// DB-per-build pattern but held rather than reopened each time. Created eagerly in
    /// `init` (not `lazy`) because `performProviderRefresh` runs on detached background
    /// tasks for multiple sources concurrently; a `lazy var` first-access race there would
    /// be undefined behavior. `nil` only if opening the DB failed at launch.
    private let searchIngestService: SearchIngestService?
    private let searchIngestCoordinator = SearchIngestCoordinatorBox()
    private let backgroundNewSessionMonitorIntervalSeconds: UInt64 = 60
    private let foregroundNewSessionMonitorIntervalSeconds: UInt64 = 5 * 60
    private let backgroundMonitorRefreshMinimumIntervalSeconds: TimeInterval = 3 * 60
    private let foregroundMonitorRefreshMinimumIntervalSeconds: TimeInterval = 10 * 60
    private let openCodeForegroundMonitorRefreshMinimumIntervalSeconds: TimeInterval = 10
    private let openCodeBackgroundMonitorRefreshMinimumIntervalSeconds: TimeInterval = 60
    private var newSessionMonitorTask: Task<Void, Never>? = nil
#if DEBUG
    private var newSessionMonitorStartCount: Int = 0
#endif
    private var focusedSessionMonitorTask: Task<Void, Never>? = nil
    private var lastSeenCodexSnapshot: DirectorySignatureSnapshot? = nil
    private var lastSeenClaudeSnapshot: DirectorySignatureSnapshot? = nil
    private var lastSeenOpenCodeSnapshot: DirectorySignatureSnapshot? = nil
    private var lastSeenAntigravitySummarySnapshot: DirectorySignatureSnapshot? = nil
    private var focusedSessionContext: FocusedSessionContext? = nil
    private var lastFocusedSignatureBySource: [SessionSource: FileSignature] = [:]
    private var consecutiveMissingFocusedSignatureCountBySource: [SessionSource: Int] = [:]
    private var lastMonitorRefreshBySource: [SessionSource: Date] = [:]
    private var pendingMonitorRefreshSnapshotBySource: [SessionSource: DirectorySignatureSnapshot] = [:]
    private var pendingRefreshTriggersWhileInactive: [SessionSource: IndexRefreshTrigger] = [:]
    private var pendingManualFocusedReloadSources: Set<SessionSource> = []
    private var hasInitializedNewSessionMonitorBaseline: Bool = false
    private var appIsActive: Bool = false

    // Debouncing for expensive operations
    private var recomputeDebouncer: DispatchWorkItem? = nil

    /// Bumped (main-only) on every authoritative filter publish to `sessions`.
    /// The sort-only fast path captures this at snapshot time and skips its
    /// republish if a fresher filter pass landed while it sorted off-main —
    /// otherwise a stale re-sorted snapshot could clobber correct membership.
    private var sessionsFilterGeneration: Int = 0
    
    /// Production entry point: every handle comes from the catalog's runtimes, unchanged.
    @MainActor
    convenience init(catalog: SessionProviderCatalog) {
        self.init(handles: catalog.runtimes.mapValues(\.handle))
    }

    /// Designated init over the type-erased handles alone (SPEC §3.4).
    ///
    /// Internal rather than private so tests can build an indexer over synthetic handles —
    /// no provider indexers, no session directories, no `AvailabilityContext.live()`. It is
    /// not a weaker path than `init(catalog:)`: that convenience init feeds this one the
    /// catalog's own handles, and the completeness precondition below holds for both.
    @MainActor
    init(handles: [SessionSource: ProviderHandle]) {
        precondition(Set(handles.keys) == Set(SessionSource.allCases),
                     "UnifiedSessionIndexer needs a handle for every SessionSource; missing \(Set(SessionSource.allCases).subtracting(handles.keys))")
        self.handles = handles
        self.providerRefreshCoordinator = ProviderRefreshCoordinator(coalesceWindowSeconds: 10)
        self.searchIngestService = (try? IndexDB()).map { db in
            SearchIngestService(db: db, economicsIndexer: { session in
                guard SessionTelemetryEngine.dispatchableSources.contains(session.source),
                      !session.isHousekeeping,
                      let evidence = await SessionTelemetryEngine.shared.economicsIndexEvidence(for: session) else {
                    return
                }
                let referenceDate = [session.modifiedAt, session.startTime, session.endTime]
                    .compactMap { $0 }
                    .max() ?? session.modifiedAt
                let entry = EconomicsTelemetryIndexEntry(
                    source: session.source,
                    sessionID: session.id,
                    revisionKey: evidence.revisionKey,
                    parserVersion: evidence.telemetry.parserVersion,
                    durableAccountHash: evidence.durableAccountHash,
                    referenceDate: referenceDate,
                    telemetry: evidence.telemetry
                )
                try? await db.upsertEconomicsTelemetry(entry)
            })
        }
        self.analyticsLastBuiltAt = UserDefaults.standard.object(forKey: Self.analyticsLastBuiltAtDefaultsKey) as? Date

        syncAgentEnablementFromDefaults()
        // Observe UserDefaults changes to sync external toggles (Preferences) to this model.
        // Tracked keys: only the ones this closure actually reads/passes to
        // syncAgentEnablementFromDefaults(), which reads every per-agent
        // enablement key via AgentEnablement.enablementKey(for:).
        let enablementSyncObserver = FilteredDefaultsObserver(keys: [
            "UnifiedHasCommandsOnly",
            PreferencesKey.Unified.showArchivedCodexDesktopOnly
        ] + AgentEnablement.allEnablementKeys)
        self.enablementSyncDefaultsObserver = enablementSyncObserver
        enablementSyncObserver.publisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                let v = UserDefaults.standard.bool(forKey: "UnifiedHasCommandsOnly")
                if v != self.hasCommandsOnly { self.hasCommandsOnly = v }
                let archivedOnly = UserDefaults.standard.bool(forKey: PreferencesKey.Unified.showArchivedCodexDesktopOnly)
                if archivedOnly != self.showArchivedCodexDesktopOnly { self.showArchivedCodexDesktopOnly = archivedOnly }
                self.syncAgentEnablementFromDefaults()
            }
            .store(in: &cancellables)

        // Registry-ordered locals. Every fold below maps over these two, so the pipelines
        // carry no per-source names at all and the emitted arrays zip back against
        // `sources` positionally. Captured as locals rather than through `self` so the
        // stored closures never retain this indexer (SPEC §3.4 retain-cycle rule).
        // (the force-unwrap is what the completeness precondition above buys)
        let sources = orderedSources
        let ordered = sources.map { handles[$0]! }
        // One publisher instead of the legacy twelve-way `CombineLatest` pyramid: the
        // named `…AgentEnabled` properties are mirrors of this dictionary now.
        let agentEnabledFlags = $enablementBySource

        // Merge underlying allSessions whenever any changes
        Publishers.combineLatestArray(ordered.map(\.allSessions))
            .combineLatest(agentEnabledFlags, favoritesAggregationVersion)
            .receive(on: DispatchQueue.main)
            .map { [weak self] sourceLists, enabled, favoritesVersion -> SessionAggregationWork in
                guard let self else { return .empty }
                return SessionAggregationWork(
                    lists: Dictionary(uniqueKeysWithValues: zip(sources, sourceLists)),
                    favoritesSnapshot: self.favorites.snapshot(),
                    favoritesVersion: favoritesVersion,
                    enablement: AgentEnablementSnapshot(enabled: enabled)
                )
            }
            .receive(on: Self.aggregationQueue)
            .map(Self.mergedAggregationResult(from:))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] result in
                guard let self,
                      Self.shouldPublishAggregationResult(result, currentFavoritesVersion: self.favoritesSnapshotVersion) else { return }
                self.publishAfterCurrentUpdate { [weak self] in
                    guard let self,
                          Self.shouldPublishAggregationResult(result, currentFavoritesVersion: self.favoritesSnapshotVersion) else { return }
                    self.publishUnifiedAllSessions(result.sessions)
                    self.rebuildClaudeArchiveOverlay()
                }
            }
            .store(in: &cancellables)

        // isIndexing reflects any enabled indexer working
        Publishers.combineLatestArray(ordered.map(\.isIndexing))
            .combineLatest(agentEnabledFlags)
            .map { states, enabled in
                zip(sources, states).contains { source, indexing in (enabled[source] ?? false) && indexing }
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.publishAfterCurrentUpdate { [weak self] in
                    guard let self else { return }
                    let hasQueuedRefresh = !self.pendingProviderRefreshSources.isEmpty
                    self.isIndexing = value || hasQueuedRefresh
                    if value == false && !hasQueuedRefresh {
                        self.coreIndexingDisplayMode = .idle
                    }
                }
            }
            .store(in: &cancellables)

        // Aggregate core indexing progress across every provider, in registry order
        // (K14): three parallel folds — processed, totals, indexing — zipped back against
        // `sources` into one `CoreProviderSnapshot` row per provider. `aggregateProgress`
        // then ignores the disabled rows exactly as before.
        Publishers.CombineLatest3(
            Publishers.combineLatestArray(ordered.map(\.filesProcessed)),
            Publishers.combineLatestArray(ordered.map(\.totalFiles)),
            Publishers.combineLatestArray(ordered.map(\.isIndexing))
        )
        .combineLatest(agentEnabledFlags)
        .map { metrics, enabled in
            let (processed, totals, indexing) = metrics
            let snapshots = sources.enumerated().map { index, source in
                CoreProviderSnapshot(source: source,
                                     enabled: enabled[source] ?? false,
                                     indexing: indexing[index],
                                     processed: processed[index],
                                     total: totals[index])
            }
            return Self.aggregateProgress(from: snapshots)
        }
        .receive(on: DispatchQueue.main)
        .sink { [weak self] progress in
            self?.publishAfterCurrentUpdate { [weak self] in
                self?.coreIndexingProgress = progress
            }
        }
        .store(in: &cancellables)

        // isProcessingTranscripts reflects any enabled indexer processing transcripts
        Publishers.combineLatestArray(ordered.map(\.isProcessingTranscripts))
            .combineLatest(agentEnabledFlags)
            .map { states, enabled in
                zip(sources, states).contains { source, processing in (enabled[source] ?? false) && processing }
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.publishAfterCurrentUpdate { [weak self] in
                    self?.isProcessingTranscripts = value
                }
            }
            .store(in: &cancellables)

        // Forward the first error a still-enabled provider is reporting, in registry
        // order (K14) — the same preference the hand-nested `firstEnabledIndexingError`
        // chain expressed, minus the tuple surgery.
        Publishers.combineLatestArray(ordered.map(\.indexingError))
            .combineLatest(agentEnabledFlags)
            .map { errors, enabled in
                zip(sources, errors)
                    .compactMap { source, error in (enabled[source] ?? false) ? error : nil }
                    .first
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.publishAfterCurrentUpdate { [weak self] in
                    self?.indexingError = value
                }
            }
            .store(in: &cancellables)

        // Debounced filtering and sorting pipeline (runs off main thread)
        let inputs = Publishers.CombineLatest4(
            $query.removeDuplicates(),
            $dateFrom.removeDuplicates(by: OptionalDateEquality.eq),
            $dateTo.removeDuplicates(by: OptionalDateEquality.eq),
            $selectedModel.removeDuplicates()
        )
        let includes = $includedBySource
        Publishers.CombineLatest4(inputs, $selectedKinds.removeDuplicates(), $allSessions, includes.combineLatest(agentEnabledFlags))
            .receive(on: FeatureFlags.backgroundIngestQueue)
            .map { [weak self] combined -> [Session] in
                guard let self else { return [] }
                let (input, kinds, all, combinedFlags) = combined
                let (q, from, to, model) = input
                let (included, enabled) = combinedFlags
                // One policy, one place: `activeSources` is the same enabled-AND-included
                // conjunction `applyFiltersAndSort`, `updateLaunchState` and
                // `allowedSearchSources()` read, so list, launch state and search can no
                // longer disagree about a source.
                let active = Self.activeSources(included: included, enabled: enabled)

                // Start from all sessions, then apply the same filters we use elsewhere.
                var base = all
                if active.count < SessionSource.allCases.count {
                    base = base.filter { active.contains($0.source) }
                }

                let filters = Filters(query: q,
                                      dateFrom: from,
                                      dateTo: to,
                                      model: model,
                                      kinds: kinds,
                                      repoName: nil,
                                      pathContains: nil,
                                      archivedCodexDesktopOnly: self.showArchivedCodexDesktopOnly,
                                      archivedClaudeDesktopOnly: self.showArchivedClaudeDesktopOnly,
                                      archivedClaudeSessionIDs: self.archivedClaudeSessionIDs,
                                      sideChatsOnly: false,
                                      selectedProjectIdentity: self.projectSelection?.identity,
                                      hiddenProjectRoots: self.hiddenProjectRoots)
                var results = FilterEngine.filterSessions(base, filters: filters)

                if self.showFavoritesOnly { results = results.filter { $0.isFavorite } }
                if self.hideZeroMessageSessionsPref { results = results.filter { $0.isSideChat || $0.messageCount > 0 || CursorSessionIndexer.isDBOnlySession($0) } }
                if self.hideLowMessageSessionsPref { results = results.filter { Self.passesLowMessageVisibilityFilter($0) } }
                if !self.showHousekeepingSessionsPref { results = results.filter { !$0.isHousekeeping } }

                // Sort by the current descriptor; sort-only changes are handled by a separate
                // subscription (below) so they don't re-run the whole filter pipeline.
                results = self.applySort(results, descriptor: self.sortDescriptor)
                return results
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] results in
                guard let self else { return }
                self.publishAfterCurrentUpdate {
                    self.sessions = results
                    self.sessionsFilterGeneration &+= 1
                    if !self.hasPublishedInitialSessions {
                        self.hasPublishedInitialSessions = true
                    }
                    self.updateLaunchState()
                }
            }
            .store(in: &cancellables)

        // Sort-only changes: re-sort the already-filtered `sessions` off-main and republish,
        // WITHOUT re-running filterSessions + the filter passes. Clicking a column header only
        // reorders the same set; re-filtering thousands of sessions per click made sort lethargic.
        $sortDescriptor
            .dropFirst()
            .removeDuplicates()
            .map { [weak self] desc -> ([Session], SessionSortDescriptor, Int) in
                // Capture the current filtered set AND its generation together on main.
                (self?.sessions ?? [], desc, self?.sessionsFilterGeneration ?? 0)
            }
            .receive(on: DispatchQueue.global(qos: .userInitiated))
            .map { [weak self] triple -> ([Session], Int) in
                (self?.applySort(triple.0, descriptor: triple.1) ?? triple.0, triple.2)
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] payload in
                guard let self else { return }
                let (sorted, capturedGeneration) = payload
                self.publishAfterCurrentUpdate {
                    // A filter pass may have republished a fresher `sessions` while we
                    // sorted off-main. That pass already applied the current sort
                    // descriptor, so our snapshot is stale — skip to avoid clobbering it.
                    guard self.sessionsFilterGeneration == capturedGeneration else { return }
                    self.sessions = sorted
                }
            }
            .store(in: &cancellables)

        // Refresh list filters when their stored preferences change.
        let recomputeObserver = FilteredDefaultsObserver(keys: [
            "HideZeroMessageSessions",
            "HideLowMessageSessions",
            PreferencesKey.showHousekeepingSessions,
            HiddenProjects.defaultsKey
        ])
        self.recomputeDefaultsObserver = recomputeObserver
        recomputeObserver.mainPublisher
            .sink { [weak self] in
                guard let self else { return }
                let hiddenRoots = HiddenProjects.roots()
                if hiddenRoots != self.hiddenProjectRoots {
                    self.hiddenProjectRoots = hiddenRoots
                }
                self.recomputeNow()
            }
            .store(in: &cancellables)

        // SPEC §8.1: this fold covers every registered provider. The pyramid it replaces combined
        // ten — `kimi` and `grok` were never added to it — so their launch phases could not
        // move `launchState` at all.
        Publishers.combineLatestArray(ordered.map(\.launchPhase))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateLaunchState()
            }
            .store(in: &cancellables)

        // The source-filter side-channel: a source excluded from the list is not allowed to
        // block launch readiness, so `updateLaunchState` re-runs when inclusion changes.
        $includedBySource
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateLaunchState()
            }
            .store(in: &cancellables)

        updateLaunchState()

        // When probe cleanups succeed, mark analytics stale so they re-derive on next view.
        // Avoid calling refresh() here — probe cleanup runs during an in-flight manual refresh
        // and the coalesced second pass causes a redundant "0/N" indexing run.
        // Combine sinks, not `addObserver(queue:)` blocks: those are `@Sendable`, and this
        // non-Sendable class cannot be captured in them without a concurrency warning.
        NotificationCenter.default.publisher(for: CodexProbeCleanup.didRunCleanupNotification)
            .merge(with: NotificationCenter.default.publisher(for: ClaudeProbeProject.didRunCleanupNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self = self else { return }
                if let info = note.userInfo as? [String: Any], let status = info["status"] as? String, status == "success" {
                    if self.analyticsLastBuiltAt != nil { self.analyticsIsStale = true }
                }
            }
            .store(in: &cancellables)
        // A restore performed elsewhere (e.g. the transcript strip control) edits the
        // sidecar directly; refresh the overlay so the archived pill/filter reflect it.
        NotificationCenter.default.publisher(for: .claudeArchiveDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildClaudeArchiveOverlay()
            }
            .store(in: &cancellables)
        rebuildClaudeArchiveOverlay()
    }

    func isAgentEnabled(_ source: SessionSource) -> Bool {
        enablementBySource[source] ?? false
    }

    /// The source-filter toggle for `source`, as a function of the source rather than twelve
    /// separately-named properties. A dictionary read since Task 7 — the twelve-arm switch
    /// that bridged to the `include<Provider>` properties is gone, and those properties now
    /// write through `includedBySource`.
    func isIncluded(_ source: SessionSource) -> Bool {
        includedBySource[source] ?? true
    }

    /// THE enabled-AND-included conjunction (SPEC §3.5). Everything that needs "is this
    /// source contributing right now" derives from this one place: the list filter
    /// (`applyFiltersAndSort` and its pipeline twin), launch readiness
    /// (`updateLaunchState`) and the search allow-list. It used to be written out three
    /// separate times, which is how the list and search drifted apart.
    static func activeSources(included: [SessionSource: Bool],
                              enabled: [SessionSource: Bool]) -> Set<SessionSource> {
        Set(SessionSource.allCases.filter { (enabled[$0] ?? false) && (included[$0] ?? true) })
    }

    /// Instance form of `activeSources`, over the current dictionaries.
    func isSourceActive(_ source: SessionSource) -> Bool {
        isAgentEnabled(source) && isIncluded(source)
    }

    /// Which sources a search may return results from (SPEC §3.5): globally enabled *and*
    /// included by the source filter — the same conjunction the list and the launch state
    /// use, so they can no longer disagree about a source.
    ///
    /// Lives on the indexer rather than in a view because all three production call sites need
    /// it and `UnifiedSearchFiltersView` cannot reach a helper private to `UnifiedSessionsView`.
    func searchCandidates() -> [Session] {
        allSessions.filter { session in
            if showFavoritesOnly, !session.isFavorite { return false }
            if hasCommandsOnly, !Self.passesHasCommandsFilter(session) { return false }
            if !showHousekeepingSessionsPref, session.isHousekeeping { return false }
            if hideZeroMessageSessionsPref, !session.isSideChat, session.messageCount == 0,
               session.source != .opencode, !CursorSessionIndexer.isDBOnlySession(session) { return false }
            if hideLowMessageSessionsPref, !Self.passesLowMessageVisibilityFilter(session) { return false }
            return true
        }
    }

    func allowedSearchSources() -> Set<SessionSource> {
        Self.activeSources(included: includedBySource, enabled: enablementBySource)
    }

    func syncAgentEnablementFromDefaults(defaults: UserDefaults = .standard) {
        let beforeSources = enabledAnalyticsSources()
        let previous = enablementBySource
        let next = Dictionary(uniqueKeysWithValues: SessionSource.allCases.map {
            ($0, AgentEnablement.isEnabled($0, defaults: defaults))
        })
        applyEnablement(next)

        let afterSources = enabledAnalyticsSources()
        if analyticsLastBuiltAt != nil && !afterSources.subtracting(beforeSources).isEmpty {
            analyticsIsStale = true
        }

        for source in orderedSources where previous[source] == false && next[source] == true {
            requestProviderRefresh(source: source, reason: "provider-enabled", trigger: .providerEnabled)
        }
    }

    /// Publishes a new enablement map and mirrors it out to the named properties the
    /// views bind to. The dictionary is the value the pipelines observe; those properties are a
    /// read-only projection of it.
    private func applyEnablement(_ next: [SessionSource: Bool]) {
        if next != enablementBySource { enablementBySource = next }
        func value(_ source: SessionSource) -> Bool { next[source] ?? false }
        if value(.codex) != codexAgentEnabled { codexAgentEnabled = value(.codex) }
        if value(.claude) != claudeAgentEnabled { claudeAgentEnabled = value(.claude) }
        if value(.antigravity) != antigravityAgentEnabled { antigravityAgentEnabled = value(.antigravity) }
        if value(.opencode) != openCodeAgentEnabled { openCodeAgentEnabled = value(.opencode) }
        if value(.hermes) != hermesAgentEnabled { hermesAgentEnabled = value(.hermes) }
        if value(.copilot) != copilotAgentEnabled { copilotAgentEnabled = value(.copilot) }
        if value(.droid) != droidAgentEnabled { droidAgentEnabled = value(.droid) }
        if value(.openclaw) != openClawAgentEnabled { openClawAgentEnabled = value(.openclaw) }
        if value(.cursor) != cursorAgentEnabled { cursorAgentEnabled = value(.cursor) }
        if value(.pi) != piAgentEnabled { piAgentEnabled = value(.pi) }
        if value(.kimi) != kimiAgentEnabled { kimiAgentEnabled = value(.kimi) }
        if value(.grok) != grokAgentEnabled { grokAgentEnabled = value(.grok) }
        if value(.qwen) != qwenAgentEnabled { qwenAgentEnabled = value(.qwen) }
        if value(.devin) != devinAgentEnabled { devinAgentEnabled = value(.devin) }
        if value(.fx) != fxAgentEnabled { fxAgentEnabled = value(.fx) }
        if value(.cline) != clineAgentEnabled { clineAgentEnabled = value(.cline) }
        if value(.deepseekHarness) != deepSeekHarnessAgentEnabled {
            deepSeekHarnessAgentEnabled = value(.deepseekHarness)
        }
    }

    /// Detects providers whose data exists on disk but the user has not yet
    /// been notified about.  Called once at startup after migration.
    func detectNewlyAvailableProviders(defaults: UserDefaults = .standard) {
        let available = Set(SessionSource.allCases.filter { AgentEnablement.isAvailable($0, defaults: defaults) })
        let candidates = AgentEnablement.newlyAvailableProviders(
            availableSources: available,
            defaults: defaults
        )
        if candidates != newlyAvailableProviders {
            newlyAvailableProviders = candidates
        }
    }

    /// Called when the user taps Enable or Dismiss on a detection banner.
    func dismissNewProviderBanner(for source: SessionSource, enable: Bool, defaults: UserDefaults = .standard) {
        if enable {
            AgentEnablement.setEnabled(source, enabled: true, defaults: defaults)
        }
        AgentEnablement.markProvidersAsKnown([source], defaults: defaults)
        newlyAvailableProviders.removeAll { $0 == source }
        if enable {
            syncAgentEnablementFromDefaults(defaults: defaults)
        }
    }

    func refresh(trigger: IndexRefreshTrigger = .manual) {
        LaunchProfiler.log("Unified.refresh: request enqueued")
        let enabledSources = orderedSources.filter { isAgentEnabled($0) }
        guard !enabledSources.isEmpty else { return }

        pendingProviderRefreshSources.formUnion(enabledSources)
        switch trigger {
        case .launch, .manual:
            coreIndexingDisplayMode = .indexing
        case .monitor, .providerEnabled, .cleanup:
            if coreIndexingDisplayMode != .indexing {
                coreIndexingDisplayMode = .syncing
            }
        }
        if !isIndexing {
            isIndexing = true
        }

        for source in enabledSources {
            requestProviderRefresh(source: source, reason: "unified-refresh", trigger: trigger)
        }
    }

    static func aggregateProgress(from snapshots: [CoreProviderSnapshot]) -> CoreIndexingProgress {
        let enabledRows = snapshots.filter(\.enabled)
        guard !enabledRows.isEmpty else {
            return CoreIndexingProgress.empty
        }
        let anyIndexing = enabledRows.contains(where: \.indexing)
        guard anyIndexing else {
            return CoreIndexingProgress.empty
        }

        let activeRows = enabledRows.filter(\.indexing)
        let processed = activeRows.reduce(into: 0) { partial, provider in
            let rowProcessed = max(0, provider.processed)
            let rowTotal = max(0, provider.total)
            partial += min(rowProcessed, rowTotal > 0 ? rowTotal : rowProcessed)
        }
        let total = activeRows.reduce(into: 0) { partial, provider in
            let rowTotal = max(0, provider.total)
            let rowProcessed = max(0, provider.processed)
            partial += max(rowTotal, rowProcessed)
        }

        return CoreIndexingProgress(
            processed: processed,
            total: total,
            activeSources: activeRows.count,
            totalSources: enabledRows.count
        )
    }

    func rebuildCoreIndex() {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let db = try IndexDB()
                for source in SessionSource.allCases {
                    try await db.purgeSource(source.rawValue)
                }
            } catch {
                #if DEBUG
                print("[Indexing] Core rebuild purge failed: \(error)")
                #endif
            }
            await MainActor.run { [weak self] in
                self?.refresh(trigger: .cleanup)
            }
        }
    }

    @MainActor
    func setFocusedSession(_ session: Session?) {
        let newContext = session.map {
            FocusedSessionContext(source: $0.source, sessionID: $0.id, filePath: $0.filePath)
        }
        if focusedSessionContext == newContext { return }

        focusedSessionContext = newContext
        focusedSessionMonitorTask?.cancel()
        focusedSessionMonitorTask = nil

        guard let context = newContext else {
            lastFocusedSignatureBySource.removeAll()
            consecutiveMissingFocusedSignatureCountBySource.removeAll()
            return
        }
        guard Self.supportsFocusedSessionMonitoring(source: context.source) else {
            lastFocusedSignatureBySource.removeAll()
            consecutiveMissingFocusedSignatureCountBySource.removeAll()
            return
        }

        let initialSignature = focusedFileSignature(for: context)
        updateFocusedSignatureBaseline(for: context.source, signature: initialSignature)
        refreshFocusedSession(context: context, trigger: .selection)

        focusedSessionMonitorTask = Task.detached(priority: .utility) { [weak self, context] in
            await self?.runFocusedSessionMonitorLoop(context: context)
        }
    }

    @MainActor
    func setAppActive(_ active: Bool) {
        let stateChanged = appIsActive != active
        appIsActive = active
        if newSessionMonitorTask == nil {
            // One long-lived loop reads the current foreground/background cadence
            // before every sleep. Restarting it on every activation edge reset the
            // elapsed directory-scan budget and could starve a full scan forever.
            let task = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.runNewSessionMonitorLoop()
            }
            newSessionMonitorTask = task
#if DEBUG
            newSessionMonitorStartCount += 1
#endif
        }

        guard stateChanged else { return }
        if active {

            let pending = pendingRefreshTriggersWhileInactive
            pendingRefreshTriggersWhileInactive.removeAll()
            if !pending.isEmpty {
                for (source, trigger) in pending {
                    requestProviderRefresh(source: source, reason: "deferred-foreground", trigger: trigger)
                }
            }

            if let context = focusedSessionContext,
               Self.supportsFocusedSessionMonitoring(source: context.source) {
                focusedSessionMonitorTask?.cancel()
                focusedSessionMonitorTask = Task.detached(priority: .utility) { [weak self, context] in
                    await self?.runFocusedSessionMonitorLoop(context: context)
                }
            }
        } else {
            if focusedSessionMonitorTask == nil,
               let context = focusedSessionContext,
               Self.supportsFocusedSessionMonitoring(source: context.source) {
                focusedSessionMonitorTask = Task.detached(priority: .utility) { [weak self, context] in
                    await self?.runFocusedSessionMonitorLoop(context: context)
                }
            }
        }
    }

    private func runNewSessionMonitorLoop() async {
        let needsBaseline = await MainActor.run { [weak self] in
            self?.hasInitializedNewSessionMonitorBaseline == false
        }
        if needsBaseline {
            var baselineWasDeferred = false
            while !Task.isCancelled {
                baselineWasDeferred = await TranscriptScrollSignal.shared.waitUntilQuiet()
                    || baselineWasDeferred
                guard !Task.isCancelled else { return }
                if await checkForNewSessions(establishBaselineIfNeeded: true) {
                    if baselineWasDeferred {
                        // A session may have appeared after the launch refresh but
                        // before this delayed baseline. Reconcile once after quiet so
                        // that file is not silently absorbed into the baseline.
                        for source in [SessionSource.codex, .claude, .opencode] {
                            requestProviderRefresh(
                                source: source,
                                reason: "deferred-monitor-baseline-catchup",
                                trigger: .monitor
                            )
                        }
                    }
                    break
                }
                baselineWasDeferred = true
            }
        }
        let monitorClock = ContinuousClock()
        var lastFullScanCompletedAt = monitorClock.now
        while !Task.isCancelled {
            let tickSeconds = await MainActor.run { [weak self] () -> UInt64 in
                guard let self else { return 30 }
                // OpenCode's small DB/WAL stat check keeps Quota Meter current without
                // walking the Codex/Claude directory trees on the live cadence. In the
                // background its refresh is capped at once a minute, so wake less often.
                return self.appIsActive ? 10 : 30
            }
            try? await Task.sleep(nanoseconds: tickSeconds * 1_000_000_000)
            if Task.isCancelled { break }
            while !Task.isCancelled {
                await TranscriptScrollSignal.shared.waitUntilQuiet()
                guard !Task.isCancelled else { break }
                await kickDueSearchIngestRetries()
                guard !Task.isCancelled else { break }
                if await checkForNewOpenCodeSessions() { break }
            }
            let intervalSeconds = await MainActor.run { [weak self] () -> UInt64 in
                guard let self else { return 60 }
                return self.appIsActive
                    ? self.foregroundNewSessionMonitorIntervalSeconds
                    : self.backgroundNewSessionMonitorIntervalSeconds
            }
            if monitorClock.now - lastFullScanCompletedAt >= .seconds(Int64(intervalSeconds)) {
                // Once due, wait on the actual quiet deadline instead of going
                // back to the 10/30-second timer. Otherwise short bursts around
                // every timer tick can starve a scan despite long quiet gaps.
                while !Task.isCancelled,
                      monitorClock.now - lastFullScanCompletedAt >= .seconds(Int64(intervalSeconds)) {
                    await TranscriptScrollSignal.shared.waitUntilQuiet()
                    guard !Task.isCancelled else { break }
                    if await checkForNewSessions() {
                        lastFullScanCompletedAt = monitorClock.now
                    }
                }
            }
        }
    }

#if DEBUG
    @MainActor
    func debugNewSessionMonitorStartCount() -> Int {
        newSessionMonitorStartCount
    }

    @MainActor
    func debugCancelNewSessionMonitor() {
        newSessionMonitorTask?.cancel()
        newSessionMonitorTask = nil
    }
#endif

    @discardableResult
    private func checkForNewOpenCodeSessions() async -> Bool {
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        let customRoot = UserDefaults.standard.string(forKey: PreferencesKey.Paths.opencodeSessionsRootOverride)
        let resolvedRoot = customRoot?.isEmpty == false ? customRoot : nil
        let snapshot: DirectorySignatureSnapshot
        if let databaseSnapshot = Self.openCodeDatabaseSnapshot(customRoot: resolvedRoot) {
            snapshot = databaseSnapshot
        } else {
            // Legacy JSON discovery recursively enumerates the root. Keep that
            // fallback out of an active transcript scroll; the SQLite stat path
            // above remains cheap enough for the live cadence.
            guard !TranscriptScrollSignal.shared.isScrolling else { return false }
            snapshot = Self.openCodeLegacyDirectorySnapshot(customRoot: resolvedRoot)
        }
        guard !Task.isCancelled else { return false }
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        return await MainActor.run { [weak self] in
            guard let self, !TranscriptScrollSignal.shared.isScrolling else { return false }
            self.processSnapshotDelta(source: .opencode, snapshot: snapshot,
                                      lastSnapshot: &self.lastSeenOpenCodeSnapshot)
            return true
        }
    }

    private func runFocusedSessionMonitorLoop(context: FocusedSessionContext) async {
        while !Task.isCancelled {
            let shouldContinue = await MainActor.run { [weak self] in
                guard let self, let currentContext = self.focusedSessionContext else { return false }
                return currentContext == context && Self.supportsFocusedSessionMonitoring(source: currentContext.source)
            }
            guard shouldContinue else { return }

            await performFocusedSessionCheck(context: context, trigger: .monitor)

            let intervalSeconds = await MainActor.run { [weak self] in
                self?.focusedSessionMonitorSleepSeconds(for: context.source)
                    ?? Self.focusedSessionRefreshIntervalSeconds(for: context.source, appIsActive: false, onAC: false)
            }
            try? await Task.sleep(nanoseconds: UInt64(intervalSeconds * 1_000_000_000))
        }
    }

    @discardableResult
    private func checkForNewSessions(establishBaselineIfNeeded: Bool = false) async -> Bool {
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        let codexSnapshot = detectCodexDirectorySnapshot()
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        let claudeSnapshot = detectClaudeDirectorySnapshot()
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        let customRoot = UserDefaults.standard.string(forKey: PreferencesKey.Paths.opencodeSessionsRootOverride)
        let resolvedOpenCodeRoot = customRoot?.isEmpty == false ? customRoot : nil
        let openCodeSnapshot: DirectorySignatureSnapshot
        if let databaseSnapshot = Self.openCodeDatabaseSnapshot(customRoot: resolvedOpenCodeRoot) {
            openCodeSnapshot = databaseSnapshot
        } else {
            guard !TranscriptScrollSignal.shared.isScrolling else { return false }
            openCodeSnapshot = Self.openCodeLegacyDirectorySnapshot(customRoot: resolvedOpenCodeRoot)
        }
        guard !Task.isCancelled else { return false }
        guard !TranscriptScrollSignal.shared.isScrolling else { return false }
        let antigravityOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.antigravitySessionsRootOverride)
        let antigravityDiscovery = AntigravitySessionDiscovery(customRoot: antigravityOverride)
        let antigravitySnapshot = DirectorySignatureSnapshot.from(antigravityDiscovery.summaryMonitorSignatures())
        return await MainActor.run { [weak self] in
            guard let self, !TranscriptScrollSignal.shared.isScrolling else { return false }
            if establishBaselineIfNeeded && !self.hasInitializedNewSessionMonitorBaseline {
                self.lastSeenCodexSnapshot = codexSnapshot
                self.lastSeenClaudeSnapshot = claudeSnapshot
                self.lastSeenOpenCodeSnapshot = openCodeSnapshot
                self.lastSeenAntigravitySummarySnapshot = antigravitySnapshot
                self.pendingMonitorRefreshSnapshotBySource[.opencode] = nil
                self.pendingMonitorRefreshSnapshotBySource[.codex] = nil
                self.pendingMonitorRefreshSnapshotBySource[.claude] = nil
                self.hasInitializedNewSessionMonitorBaseline = true
                return true
            }
            if !self.hasInitializedNewSessionMonitorBaseline {
                self.hasInitializedNewSessionMonitorBaseline = true
            }

            self.processSnapshotDelta(source: .codex, snapshot: codexSnapshot,
                                      lastSnapshot: &self.lastSeenCodexSnapshot)
            self.processSnapshotDelta(source: .claude, snapshot: claudeSnapshot,
                                      lastSnapshot: &self.lastSeenClaudeSnapshot)
            self.processSnapshotDelta(source: .opencode, snapshot: openCodeSnapshot,
                                      lastSnapshot: &self.lastSeenOpenCodeSnapshot)
            self.processSnapshotDelta(source: .antigravity, snapshot: antigravitySnapshot,
                                      lastSnapshot: &self.lastSeenAntigravitySummarySnapshot)
            return true
        }
    }

    static let openCodeCostStorageDidChange = Notification.Name("OpenCodeCostStorageDidChange")

    @MainActor
    private func processSnapshotDelta(source: SessionSource,
                                      snapshot: DirectorySignatureSnapshot,
                                      lastSnapshot: inout DirectorySignatureSnapshot?) {
        if snapshot != lastSnapshot {
            let lostOpenCodeStore = source == .opencode && (lastSnapshot?.fileCount ?? 0) > 0
            lastSnapshot = snapshot
            if source == .opencode {
                NotificationCenter.default.post(name: Self.openCodeCostStorageDidChange, object: nil)
            }
            // A disappearing OpenCode store must refresh the list to publish pinned copies.
            // Skip an initial empty scan so startup doesn't refresh an absent provider.
            self.pendingMonitorRefreshSnapshotBySource[source] =
                snapshot.fileCount > 0 || lostOpenCodeStore ? snapshot : nil
        }
        if self.pendingMonitorRefreshSnapshotBySource[source] != nil,
           self.shouldTriggerMonitorRefresh(source: source, now: Date()) {
            self.requestProviderRefresh(source: source, reason: "directory-snapshot-delta", trigger: .monitor)
        }
    }

    /// Time-gated and transient ingest failures can become retryable without a
    /// provider directory/WAL fingerprint changing. Check the service's durable
    /// in-process obligation from the recurring monitor tick itself, not only
    /// after a provider refresh that may never be requested again.
    private func kickDueSearchIngestRetries(now: Date = Date()) async {
        guard let service = searchIngestService,
              !Task.isCancelled,
              !TranscriptScrollSignal.shared.isScrolling else { return }
        let enabledSources = await MainActor.run {
            SessionSource.allCases.filter { AgentEnablement.isEnabled($0) }
        }
        await Self.dispatchDueSearchIngestRetries(
            service: service,
            sources: enabledSources,
            now: now
        ) { [weak self] source in
            guard let self,
                  !TranscriptScrollSignal.shared.isScrolling,
                  AgentEnablement.isEnabled(source) else { return }
            self.kickSearchIngest(source: source, retryOnly: true)
        }
    }

    @discardableResult
    static func dispatchDueSearchIngestRetries(
        service: SearchIngestService,
        sources: [SessionSource],
        now: Date,
        kick: @escaping @MainActor @Sendable (SessionSource) -> Void
    ) async -> [SessionSource] {
        let dueSources = await dueSearchIngestRetrySources(
            service: service,
            sources: sources,
            now: now
        )
        guard !Task.isCancelled, !dueSources.isEmpty else { return dueSources }
        await MainActor.run {
            for source in dueSources {
                kick(source)
            }
        }
        return dueSources
    }

    static func dueSearchIngestRetrySources(
        service: SearchIngestService,
        sources: [SessionSource],
        now: Date
    ) async -> [SessionSource] {
        var due: [SessionSource] = []
        due.reserveCapacity(sources.count)
        for source in sources {
            if await service.retryIsDue(for: source, now: now) {
                due.append(source)
            }
        }
        return due
    }

    @MainActor
    private func shouldTriggerMonitorRefresh(source: SessionSource, now: Date) -> Bool {
        // OpenCode's WAL changes on every streamed write, and its refresh is not
        // deferred while inactive (Quota Meter titles). Refresh it often only while
        // the app is active; in the background once a minute is enough for titles.
        let minimumInterval = source == .opencode
            ? (appIsActive ? openCodeForegroundMonitorRefreshMinimumIntervalSeconds
                : openCodeBackgroundMonitorRefreshMinimumIntervalSeconds)
            : (appIsActive
                ? foregroundMonitorRefreshMinimumIntervalSeconds
                : backgroundMonitorRefreshMinimumIntervalSeconds)
        if let last = lastMonitorRefreshBySource[source],
           now.timeIntervalSince(last) < minimumInterval {
            return false
        }
        lastMonitorRefreshBySource[source] = now
        return true
    }

    private func detectLatestCodexSignature() -> FileSignature? {
        let root = codexSessionsRoot()
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        var newest: FileSignature? = nil

        for offset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let comps = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
            let folder = root
                .appendingPathComponent(String(format: "%04d", y))
                .appendingPathComponent(String(format: "%02d", m))
                .appendingPathComponent(String(format: "%02d", d))

            guard let signature = mostRecentFileSignature(in: folder, matching: { file in
                file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension.lowercased() == "jsonl"
            }) else {
                continue
            }
            if newest == nil || signature.modifiedAt > newest!.modifiedAt {
                newest = signature
            }
        }

        return newest
    }

    private func detectCodexDirectorySnapshot() -> DirectorySignatureSnapshot {
        let root = codexSessionsRoot()
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        var allSignatures: [(path: String, modifiedAt: Date)] = []

        for offset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let comps = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
            let folder = root
                .appendingPathComponent(String(format: "%04d", y))
                .appendingPathComponent(String(format: "%02d", m))
                .appendingPathComponent(String(format: "%02d", d))

            allSignatures.append(contentsOf: collectFileSignatures(in: folder, matching: { file in
                file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension.lowercased() == "jsonl"
            }))
        }

        return DirectorySignatureSnapshot.from(allSignatures)
    }

    /// Watch SQLite's WAL as well as the database: live writes need not checkpoint.
    static func openCodeDatabaseSnapshot(customRoot: String?) -> DirectorySignatureSnapshot? {
        let discovery = OpenCodeSessionDiscovery(customRoot: customRoot)
        guard let database = discovery.databaseURL(),
              openCodeDatabaseValidationCache.isValid(database: database, customRoot: customRoot) else { return nil }
        let files = ["", "-wal"].compactMap { suffix -> (path: String, revision: SessionFileStat)? in
            let url = URL(fileURLWithPath: database.path + suffix)
            guard let revision = SessionFileStat.preciseMetadata(at: url) else { return nil }
            return (url.path, revision)
        }
        return DirectorySignatureSnapshot.from(files.map {
            ($0.path, Date(timeIntervalSince1970: Double($0.revision.mtime) / 1_000_000_000))
        }, revisions: files.map(\.revision))
    }

    static func openCodeDirectorySnapshot(customRoot: String?) -> DirectorySignatureSnapshot {
        if let databaseSnapshot = openCodeDatabaseSnapshot(customRoot: customRoot) {
            return databaseSnapshot
        }
        return openCodeLegacyDirectorySnapshot(customRoot: customRoot)
    }

    static func openCodeLegacyDirectorySnapshot(customRoot: String?) -> DirectorySignatureSnapshot {
        let discovery = OpenCodeSessionDiscovery(customRoot: customRoot)
        return DirectorySignatureSnapshot.from(discovery.discoverSessionFiles().compactMap { url in
            guard let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            return (url.path, modifiedAt)
        })
    }

    private static func fileSignature(atPath path: String) -> FileSignature? {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
        guard values?.isRegularFile == true else { return nil }
        var modifiedAt = values?.contentModificationDate ?? .distantPast
        // SQLite in WAL mode (OpenCode, Hermes, Cursor) appends to `-wal` and only touches
        // the main db file on checkpoint, so its mtime can lag live writes by minutes.
        // Fold the sidecars in so a live DB-backed session still trips the monitor.
        if url.pathExtension.lowercased() == "db" {
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: path + suffix)
                if let date = (try? sidecar.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   date > modifiedAt {
                    modifiedAt = date
                }
            }
        }
        let size = Int64(values?.fileSize ?? 0)
        return FileSignature(path: path, modifiedAt: modifiedAt, size: size)
    }

    private func detectLatestClaudeSignature() -> FileSignature? {
        let projectsRoot = claudeProjectsRoot()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        guard let children = try? fm.contentsOfDirectory(at: projectsRoot,
                                                         includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else {
            return nil
        }

        var directories: [(url: URL, modifiedAt: Date)] = []
        directories.reserveCapacity(children.count)
        for child in children {
            let values = try? child.resourceValues(forKeys: keys)
            guard values?.isDirectory == true else { continue }
            directories.append((child, values?.contentModificationDate ?? .distantPast))
        }

        let sorted = directories.sorted { lhs, rhs in lhs.modifiedAt > rhs.modifiedAt }
        let selected = Array(sorted.prefix(5)).map(\.url)
        if !selected.isEmpty {
            return mostRecentSignature(in: selected, fileLimitPerDirectory: 500)
        }
        return mostRecentSignature(in: [projectsRoot], fileLimitPerDirectory: 500)
    }

    private func detectClaudeDirectorySnapshot() -> DirectorySignatureSnapshot {
        let projectsRoot = claudeProjectsRoot()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        guard let children = try? fm.contentsOfDirectory(at: projectsRoot,
                                                         includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else {
            return .empty
        }

        var directories: [(url: URL, modifiedAt: Date)] = []
        directories.reserveCapacity(children.count)
        for child in children {
            let values = try? child.resourceValues(forKeys: keys)
            guard values?.isDirectory == true else { continue }
            directories.append((child, values?.contentModificationDate ?? .distantPast))
        }

        let sorted = directories.sorted { lhs, rhs in lhs.modifiedAt > rhs.modifiedAt }
        let selected = Array(sorted.prefix(5)).map(\.url)
        let scanDirs = selected.isEmpty ? [projectsRoot] : selected
        return collectDirectorySnapshot(in: scanDirs, fileLimitPerDirectory: 500)
    }

    private func codexSessionsRoot() -> URL {
        if let custom = UserDefaults.standard.string(forKey: PreferencesKey.Paths.codexSessionsRootOverride),
           !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env).appendingPathComponent("sessions")
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions")
    }

    private func claudeProjectsRoot() -> URL {
        let defaults = UserDefaults.standard
        let custom = defaults.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride) ?? defaults.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride) ?? ""
        let claudeRoot: URL
        if !custom.isEmpty {
            claudeRoot = URL(fileURLWithPath: custom)
        } else {
            claudeRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
        }
        let projects = claudeRoot.appendingPathComponent("projects")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: projects.path, isDirectory: &isDir), isDir.boolValue {
            return projects
        }
        return claudeRoot
    }

    private func mostRecentSignature(in directories: [URL], fileLimitPerDirectory: Int) -> FileSignature? {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let scanCap = fileLimitPerDirectory * 10
        var newest: FileSignature? = nil

        for directory in directories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let enumerator = fm.enumerator(at: directory,
                                                 includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles]) else {
                continue
            }

            var scanned = 0
            var matched = 0
            for case let file as URL in enumerator {
                let values = try? file.resourceValues(forKeys: keys)
                guard values?.isRegularFile == true else { continue }
                scanned += 1
                if scanned > scanCap { break }
                let ext = file.pathExtension.lowercased()
                guard ext == "jsonl" || ext == "ndjson" else { continue }
                matched += 1
                if matched > fileLimitPerDirectory { break }
                let modifiedAt = values?.contentModificationDate ?? .distantPast
                let signature = FileSignature(path: file.path,
                                              modifiedAt: modifiedAt,
                                              size: Int64(values?.fileSize ?? 0))
                if newest == nil || signature.modifiedAt > newest!.modifiedAt {
                    newest = signature
                }
            }
        }

        return newest
    }

    private func mostRecentFileSignature(in folder: URL,
                                         matching predicate: (URL) -> Bool) -> FileSignature? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        guard let items = try? fm.contentsOfDirectory(at: folder,
                                                      includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                                                      options: [.skipsHiddenFiles]) else {
            return nil
        }

        var newest: FileSignature? = nil
        for file in items where predicate(file) {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let signature = FileSignature(path: file.path,
                                          modifiedAt: values?.contentModificationDate ?? .distantPast,
                                          size: Int64(values?.fileSize ?? 0))
            if newest == nil || signature.modifiedAt > newest!.modifiedAt {
                newest = signature
            }
        }
        return newest
    }

    private func collectFileSignatures(in folder: URL,
                                       matching predicate: (URL) -> Bool) -> [(path: String, modifiedAt: Date)] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        guard let items = try? fm.contentsOfDirectory(at: folder,
                                                      includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else {
            return []
        }

        var result: [(path: String, modifiedAt: Date)] = []
        for file in items where predicate(file) {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            result.append((path: file.path, modifiedAt: values?.contentModificationDate ?? .distantPast))
        }
        return result
    }

    private func collectDirectorySnapshot(in directories: [URL],
                                          fileLimitPerDirectory: Int) -> DirectorySignatureSnapshot {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        let scanCap = fileLimitPerDirectory * 10
        var allSignatures: [(path: String, modifiedAt: Date)] = []

        for directory in directories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let enumerator = fm.enumerator(at: directory,
                                                 includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles]) else {
                continue
            }

            var scanned = 0
            var matched = 0
            for case let file as URL in enumerator {
                let values = try? file.resourceValues(forKeys: keys)
                guard values?.isRegularFile == true else { continue }
                scanned += 1
                if scanned > scanCap { break }
                let ext = file.pathExtension.lowercased()
                guard ext == "jsonl" || ext == "ndjson" else { continue }
                matched += 1
                if matched > fileLimitPerDirectory { break }
                let modifiedAt = values?.contentModificationDate ?? .distantPast
                allSignatures.append((path: file.path, modifiedAt: modifiedAt))
            }
        }

        return DirectorySignatureSnapshot.from(allSignatures)
    }

    private func requestProviderRefresh(source: SessionSource,
                                        reason: String,
                                        trigger: IndexRefreshTrigger = .manual) {
        Task.detached(priority: .utility) { [weak self] in
            if trigger == .monitor {
                await TranscriptScrollSignal.shared.waitUntilQuiet()
                guard !Task.isCancelled else { return }
            }
            await self?.enqueueProviderRefresh(source: source, reason: reason, trigger: trigger)
        }
    }

    private func enqueueProviderRefresh(source: SessionSource,
                                        reason: String,
                                        trigger: IndexRefreshTrigger) async {
        if trigger == .manual, Self.supportsFocusedSessionMonitoring(source: source) {
            _ = await MainActor.run { [weak self] in
                self?.pendingManualFocusedReloadSources.insert(source)
            }
        }
        let request = await providerRefreshCoordinator.request(source: source, trigger: trigger)
        switch request {
        case .queued:
            return
        case .replaceMonitor(let lease):
            await handle(source).cancelRefreshAndWait()
            await runProviderRefreshSequence(source: source,
                                             reason: "\(reason)-replaces-monitor",
                                             trigger: trigger,
                                             lease: lease,
                                             delay: nil)
        case .startNow(let lease):
            await runProviderRefreshSequence(source: source,
                                             reason: reason,
                                             trigger: trigger,
                                             lease: lease,
                                             delay: nil)
        case .scheduleAfter(let delay, let lease):
            await runProviderRefreshSequence(source: source,
                                             reason: reason,
                                             trigger: trigger,
                                             lease: lease,
                                             delay: delay)
        }
    }

    private func runProviderRefreshSequence(source: SessionSource,
                                            reason: String,
                                            trigger: IndexRefreshTrigger,
                                            lease: UUID,
                                            delay: TimeInterval?) async {
        if let delay, delay > 0 {
            if trigger == .monitor {
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .nanoseconds(Int64(delay * 1_000_000_000)))
                while clock.now < deadline, !Task.isCancelled {
                    let stillOwns = await MainActor.run {
                        providerRefreshCoordinator.owns(source: source, lease: lease)
                    }
                    guard stillOwns else { return }
                    if TranscriptScrollSignal.shared.isScrolling {
                        requestProviderRefresh(source: source,
                                               reason: "\(reason)-coalesce-scroll-deferred",
                                               trigger: trigger)
                        await finishProviderRefreshSequence(source: source, reason: reason, lease: lease)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            } else {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        guard !Task.isCancelled else {
            await finishProviderRefreshSequence(source: source, reason: reason, lease: lease)
            return
        }
        let stillOwns = await MainActor.run {
            providerRefreshCoordinator.owns(source: source, lease: lease)
        }
        guard stillOwns else { return }
        await performProviderRefresh(source: source, reason: reason, trigger: trigger, lease: lease)

        await finishProviderRefreshSequence(source: source, reason: reason, lease: lease)
    }

    private func finishProviderRefreshSequence(source: SessionSource,
                                               reason: String,
                                               lease: UUID) async {
        let result = await providerRefreshCoordinator.finish(source: source, lease: lease)
        switch result {
        case .stale:
            return
        case .followUp(let delay, let trigger, let nextLease):
            await runProviderRefreshSequence(source: source,
                                             reason: "\(reason)-coalesced-\(trigger.rawValue)",
                                             trigger: trigger,
                                             lease: nextLease,
                                             delay: delay)
        case .idle:
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.pendingProviderRefreshSources.remove(source)
                guard self.pendingProviderRefreshSources.isEmpty,
                      !self.orderedSources.contains(where: { self.handle($0).currentIsIndexing() }) else {
                    return
                }
                self.isIndexing = false
                self.coreIndexingDisplayMode = .idle
            }
        }
    }

    private func performProviderRefresh(source: SessionSource,
                                        reason: String,
                                        trigger: IndexRefreshTrigger,
                                        lease: UUID) async {
        if trigger == .monitor, TranscriptScrollSignal.shared.isScrolling {
            requestProviderRefresh(source: source, reason: "\(reason)-pre-ready-scroll-deferred", trigger: trigger)
            return
        }
        await AppReadyGate.waitUntilReady()
        guard !Task.isCancelled else { return }
        let stillOwnsAfterReady = await MainActor.run {
            providerRefreshCoordinator.owns(source: source, lease: lease)
        }
        guard stillOwnsAfterReady else { return }
        if trigger == .monitor, TranscriptScrollSignal.shared.isScrolling {
            requestProviderRefresh(source: source, reason: "\(reason)-post-ready-scroll-deferred", trigger: trigger)
            return
        }
        var acquiredProviderPermit = false
        if trigger != .manual && trigger != .cleanup {
            if trigger == .monitor {
                while !Task.isCancelled {
                    let stillOwns = await MainActor.run {
                        providerRefreshCoordinator.owns(source: source, lease: lease)
                    }
                    guard stillOwns else { return }
                    if TranscriptScrollSignal.shared.isScrolling {
                        requestProviderRefresh(source: source,
                                               reason: "\(reason)-permit-scroll-deferred",
                                               trigger: trigger)
                        return
                    }
                    if await providerRefreshLimiter.tryAcquire() {
                        acquiredProviderPermit = true
                        break
                    }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                guard !Task.isCancelled else { return }
            } else {
                guard await providerRefreshLimiter.acquire() else {
                    LaunchProfiler.log("Unified.refresh[\(source.rawValue)]: cancelled while waiting for bounded provider slot")
                    return
                }
                acquiredProviderPermit = true
            }
        }
        defer {
            if acquiredProviderPermit {
                Task { await providerRefreshLimiter.release() }
            }
        }

        let launch = await MainActor.run { [weak self] () -> (trigger: IndexRefreshTrigger, observedChange: Bool)? in
            guard let self else { return nil }
            guard self.providerRefreshCoordinator.owns(source: source, lease: lease) else { return nil }
            guard self.shouldRefreshSource(source) else { return nil }
            if trigger == .monitor, TranscriptScrollSignal.shared.isScrolling {
                // The provider coordinator still owns this source until the
                // current sequence finishes. Requeueing here coalesces one
                // follow-up that will retry at the quiet boundary.
                self.requestProviderRefresh(
                    source: source,
                    reason: "\(reason)-scroll-deferred",
                    trigger: trigger
                )
                return nil
            }
            // Quota Meter remains visible while the terminal is foreground. Its
            // OpenCode titles need the newly discovered sessions in that state too.
            if !self.appIsActive && source != .opencode && trigger != .manual && trigger != .launch {
                self.pendingRefreshTriggersWhileInactive[source] = ProviderRefreshCoordinator.higherPriority(
                    self.pendingRefreshTriggersWhileInactive[source],
                    trigger
                )
                LaunchProfiler.log("Unified.refresh[\(source.rawValue)]: deferred (inactive, trigger=\(trigger.rawValue))")
                return nil
            }
            guard let launchedTrigger = self.providerRefreshCoordinator.beginProviderLaunch(source: source, lease: lease) else {
                return nil
            }
            let observedChange = self.pendingMonitorRefreshSnapshotBySource.removeValue(forKey: source) != nil
            let mode = self.refreshMode(for: source, trigger: launchedTrigger)
            let executionProfile = self.refreshExecutionProfile(for: source, trigger: launchedTrigger)
            switch launchedTrigger {
            case .launch, .manual:
                self.coreIndexingDisplayMode = .indexing
            case .monitor, .providerEnabled, .cleanup:
                if self.coreIndexingDisplayMode != .indexing {
                    self.coreIndexingDisplayMode = .syncing
                }
            }
            LaunchProfiler.log("Unified.refresh[\(source.rawValue)]: trigger (\(reason), mode=\(mode), trigger=\(launchedTrigger.rawValue))")
            self.triggerRefresh(for: source, mode: mode, trigger: launchedTrigger, executionProfile: executionProfile)
            return (launchedTrigger, observedChange)
        }
        guard let launch else { return }
        let launchedTrigger = launch.trigger

        let fingerprintBeforeWait: SessionListFingerprint? = await MainActor.run { [weak self] in
            self?.currentSearchIngestFingerprint(for: source)
        }

        while !Task.isCancelled {
            let state = await MainActor.run { [weak self] in
                (self?.providerRefreshCoordinator.owns(source: source, lease: lease) ?? false,
                 self?.isSourceIndexing(source) ?? false)
            }
            guard state.0 else { return }
            if !state.1 { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !Task.isCancelled else { return }

        // Source refresh has completed (core index + session_meta are current for this
        // source). Kick the search-corpus backfill/incremental ingest for it now — strictly
        // after, never blocking the refresh above. Single-flight + coalesced per source.
        //
        // A directory change can leave the session-list fingerprint unchanged (for
        // example, a same-size rewrite of an older rollout). Always ingest after an
        // observed directory change, a manual refresh, launch, or cleanup. Background
        // refreshes without directory evidence can use the published list fingerprint
        // to skip a redundant pass.
        let stillOwnsBeforeIngest = await MainActor.run {
            providerRefreshCoordinator.owns(source: source, lease: lease)
        }
        guard stillOwnsBeforeIngest else { return }
        let alwaysKick = launch.observedChange || launchedTrigger == .manual || launchedTrigger == .launch || launchedTrigger == .cleanup
        var shouldKickSearchIngest = true
        var retryOnly = false
        if !alwaysKick {
            let fingerprintAfterWait: SessionListFingerprint? = await MainActor.run { [weak self] in
                self?.currentSearchIngestFingerprint(for: source)
            }
            if let before = fingerprintBeforeWait, let after = fingerprintAfterWait, before == after {
                let retryIsDue = await searchIngestService?.retryIsDue(for: source) ?? false
                shouldKickSearchIngest = retryIsDue
                retryOnly = retryIsDue
            }
        }
        if !shouldKickSearchIngest {
            // Exemption: a source whose search corpus has never been populated at all
            // (fresh install, or a source just newly enabled) must still get its first
            // backfill kick even though this particular refresh found "no change" —
            // e.g. the very first refresh after launch, or a source whose corpus was
            // wiped by `rebuildCoreIndex`. Checked only in this (would-otherwise-skip)
            // branch via a single cheap `EXISTS` query — far cheaper than the full
            // ingest map reads this gate exists to avoid paying on every kick.
            let coverageDB = try? IndexDB()
            let coverageExists = try? await coverageDB?.hasSearchData(sources: [source.rawValue])
            if (coverageExists ?? nil) != true {
                shouldKickSearchIngest = true
            }
        }
        if shouldKickSearchIngest {
            kickSearchIngest(source: source, retryOnly: retryOnly)
        }

        await MainActor.run { [weak self] in
            guard let self else { return }
            if !self.isIndexing && self.pendingProviderRefreshSources.isEmpty {
                self.coreIndexingDisplayMode = .idle
            } else if self.coreIndexingDisplayMode != .indexing {
                self.coreIndexingDisplayMode = .syncing
            }
        }

        let shouldForceFocusedReload = await MainActor.run { [weak self] () -> Bool in
            guard let self else { return false }
            let hasManualIntent = (trigger == .manual) || self.pendingManualFocusedReloadSources.contains(source)
            if hasManualIntent {
                self.pendingManualFocusedReloadSources.remove(source)
            }
            return hasManualIntent
        }

        if shouldForceFocusedReload {
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard let context = self.focusedSessionContext,
                      context.source == source else {
                    return
                }
                self.refreshFocusedSession(context: context, trigger: .manual)
            }
        }

        if Self.analyticsSupportedSources.contains(source.rawValue) {
            await MainActor.run { [weak self] in
                guard let self, self.analyticsLastBuiltAt != nil else { return }
                if self.analyticsPhase != .building && self.analyticsPhase != .queued {
                    self.analyticsIsStale = true
                }
            }
        }
    }

    // MARK: - Search ingest wiring

    /// Fires after a source's refresh completes (launch backfill or delta). Single-flight
    /// per source via `searchIngestCoordinator`: if that source's ingest is already
    /// running, provider updates coalesce into one follow-up. Idle retries
    /// leave the reserved or running pass in charge of determining retry state.
    private func kickSearchIngest(source: SessionSource, retryOnly: Bool = false) {
        guard let service = searchIngestService else { return }
        let coordinator = searchIngestCoordinator
        let providerHandle = handle(source)
        // Resolve every dependency before creating the caller-side request task. Neither
        // that task nor the tracked ingest captures `self`, so an active ingest cannot keep
        // UnifiedSessionIndexer alive and prevent its deinit-time cancellation. The actor
        // atomically decides whether to start and installs only the winning task; if deinit's
        // `cancelAll()` reaches it first, the request is rejected after teardown.
        Task {
            await coordinator.requestTracked(source: source, onlyIfIdle: retryOnly) {
                await Self.runSearchIngestLoop(source: source,
                                               service: service,
                                               coordinator: coordinator,
                                               providerHandle: providerHandle,
                                               retryOnly: retryOnly)
            }
        }
    }

    /// Runs one ingest pass for `source`, then — if a request coalesced while it was
    /// running — runs exactly one more pass before reporting the coordinator idle again.
    /// `.utility` QoS is load-bearing here: `SearchIngestService.ingest` does not
    /// downgrade its own priority (see its doc comment), so this wrapper is what keeps
    /// full-parse work off higher QoS.
    private static func runSearchIngestLoop(source: SessionSource,
                                            service: SearchIngestService,
                                            coordinator: SearchIngestCoordinatorBox,
                                            providerHandle: ProviderHandle,
                                            retryOnly: Bool) async {
        // A retry can become obsolete between the monitor's due check and
        // admission. Recheck before building file references. Any coalesced
        // follow-up is a real provider update and bypasses this retry gate.
        var shouldIngest = true
        if retryOnly { shouldIngest = await service.retryIsDue(for: source) }
        repeat {
            if Task.isCancelled { break }
            if shouldIngest {
                await performSearchIngestOnce(source: source,
                                              service: service,
                                              providerHandle: providerHandle)
            }
            shouldIngest = true
        } while await coordinator.finish(source: source)
    }

    private static func performSearchIngestOnce(source: SessionSource,
                                                service: SearchIngestService,
                                                providerHandle: ProviderHandle) async {
        // Capture the provider's published state together, then resolve file references on
        // the utility task. Reference construction can open and stat every session path.
        let (sessions, identitySnapshot, livePathAuthority) = await MainActor.run {
            () -> ([Session], SearchIngestService.IdentitySnapshot?, SearchIngestService.LivePathAuthority) in
            let liveAuthority: SearchIngestService.LivePathAuthority
            if providerHandle.searchLivePathSnapshots.isApplicable {
                if let snapshot = providerHandle.searchLivePathSnapshots.current() {
                    liveAuthority = .authoritative(snapshot)
                } else {
                    liveAuthority = .unknown
                }
            } else {
                liveAuthority = .notApplicable
            }
            return (providerHandle.currentSessions(), providerHandle.searchIdentitySnapshots.current(), liveAuthority)
        }
        guard !Task.isCancelled else { return }
        let files = searchFileRefs(for: sessions)
        // Identity-backed and path-backed sources must run even with no current
        // sessions so the ingest service can remove the final archived/deleted
        // database identity or the last live path. Ordinary file sources with no
        // applicable authority still skip the empty pass.
        if files.isEmpty, source.descriptor.searchUsesIdentityAtURL == nil,
           !providerHandle.searchLivePathSnapshots.isApplicable { return }

        let toolIOEnabled = recentToolIOIndexEnabled()
        Perf.event("searchIngest", "source=\(source.rawValue) files=\(files.count) skipped=? start")
        do {
            let progress = try await service.ingest(source: source,
                                                    files: files,
                                                    toolIOEnabled: toolIOEnabled,
                                                    identitySnapshot: identitySnapshot,
                                                    livePathAuthority: livePathAuthority)
            Perf.event("searchIngest", "source=\(source.rawValue) files=\(progress.total) skipped=\(progress.skipped) processed=\(progress.processed) unchangedIncomplete=\(progress.unchangedIncomplete) end")
        } catch is CancellationError {
            Perf.event("searchIngest", "source=\(source.rawValue) files=\(files.count) skipped=? cancelled")
        } catch {
            Perf.event("searchIngest", "source=\(source.rawValue) files=\(files.count) skipped=? error=\(error)")
        }
    }

    /// The current per-source session list, keyed the same way `isSourceIndexing` is —
    /// each provider indexer's own `allSessions`, not the unified/filtered `self.allSessions`,
    /// so search-ingest sees every discovered file for that source regardless of the
    /// session-list filters (housekeeping, archived, etc.) applied to the UI-facing list.
    @MainActor
    private func currentSessions(for source: SessionSource) -> [Session] {
        handle(source).currentSessions()
    }

    /// Cheap "did this source's discovered session list change at all" signal, built
    /// purely from fields the provider refresh already computed and published on
    /// `allSessions` — no extra disk or DB I/O. Used to skip `kickSearchIngest` when a
    /// refresh completed but genuinely found nothing new/changed for this source.
    struct SessionListFingerprint: Equatable {
        let count: Int
        let totalSizeBytes: Int
        let newestEndTime: Date?
        let identityRevisions: [String]
        let identitySnapshot: SearchIngestService.IdentitySnapshot?
        /// Sorted standardized paths for ordinary/path-backed sessions. Identity-backed
        /// sessions share one storage URL, so their path carries no per-session signal
        /// and is covered by `identityRevisions` instead. A v2->v3 selected-generation
        /// move keeps id/count/size/end identical while changing this.
        let pathIdentities: [String]
        /// Authoritative live-path set for path-backed sources. nil covers both
        /// not-applicable and applicable-but-unknown; an authoritative value (empty
        /// allowed) compares unequal to nil so unknown->empty recovery kicks ingest.
        let livePathSnapshot: Set<String>?

        init(sessions: [Session],
             identitySnapshot: SearchIngestService.IdentitySnapshot? = nil,
             livePathSnapshot: Set<String>? = nil) {
            count = sessions.count
            totalSizeBytes = sessions.reduce(0) { $0 + ($1.fileSizeBytes ?? 0) }
            newestEndTime = sessions.compactMap(\.endTime).max()
            identityRevisions = sessions.compactMap { session in
                let url = URL(fileURLWithPath: session.filePath)
                let descriptor = session.source.descriptor
                guard descriptor.parseFullByIdentity != nil,
                      descriptor.searchUsesIdentityAtURL?(url) == true else { return nil }
                let revision = SearchIngestService.contentRevision(for: session)
                return "\(session.id):\(revision.updatedMillis):\(revision.extent)"
            }.sorted()
            self.identitySnapshot = identitySnapshot
            pathIdentities = sessions.compactMap { session in
                let url = URL(fileURLWithPath: session.filePath)
                let descriptor = session.source.descriptor
                guard !(descriptor.parseFullByIdentity != nil
                        && descriptor.searchUsesIdentityAtURL?(url) == true) else { return nil }
                return url.standardizedFileURL.path
            }.sorted()
            self.livePathSnapshot = livePathSnapshot.map { snapshot in
                Set(snapshot.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            }
        }
    }

    @MainActor
    private func currentSearchIngestFingerprint(for source: SessionSource) -> SessionListFingerprint {
        SessionListFingerprint(
            sessions: currentSessions(for: source),
            identitySnapshot: handle(source).searchIdentitySnapshots.current(),
            livePathSnapshot: handle(source).searchLivePathSnapshots.current()
        )
    }

    private static func recentToolIOIndexEnabled() -> Bool {
        // Default OFF unless the user explicitly opts in (matches SearchCoordinator.toolIOIndexEnabled).
        if UserDefaults.standard.object(forKey: PreferencesKey.Advanced.enableRecentToolIOIndex) == nil {
            return false
        }
        return UserDefaults.standard.bool(forKey: PreferencesKey.Advanced.enableRecentToolIOIndex)
    }

    @MainActor
    private func shouldRefreshSource(_ source: SessionSource) -> Bool {
        isAgentEnabled(source) && !handle(source).currentIsIndexing()
    }

    @MainActor
    private func refreshMode(for source: SessionSource, trigger: IndexRefreshTrigger) -> IndexRefreshMode {
        if trigger == .cleanup {
            return .fullReconcile
        }
        return .incremental
    }

    @MainActor
    private func refreshExecutionProfile(for _: SessionSource,
                                         trigger: IndexRefreshTrigger) -> IndexRefreshExecutionProfile {
        if trigger == .cleanup {
            return .interactive
        }
        if trigger == .launch || trigger == .manual {
            return .interactive
        }
        if !appIsActive {
            return .lightBackground
        }
        return .foregroundCapped
    }

    private static func onACPower() -> Bool {
        #if os(macOS)
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        if let typeCF = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() {
            let type = typeCF as String
            return type == (kIOPSACPowerValue as String)
        }
        #endif
        if #available(macOS 12.0, *) {
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        }
        return true
    }

    @MainActor
    private func focusedSessionRefreshIntervalSeconds(for source: SessionSource) -> TimeInterval {
        Self.focusedSessionRefreshIntervalSeconds(for: source,
                                                  appIsActive: appIsActive,
                                                  onAC: Self.onACPower())
    }

    static func focusedSessionRefreshIntervalSeconds(for source: SessionSource,
                                                     appIsActive: Bool,
                                                     onAC: Bool) -> TimeInterval {
        let intervals = focusedSessionRefreshIntervalsBySource[source] ?? defaultFocusedSessionRefreshIntervals
        if appIsActive && onAC { return intervals.activeOnAC }
        if appIsActive && !onAC { return intervals.activeOnBattery }
        if !appIsActive && onAC { return intervals.inactiveOnAC }
        return intervals.inactiveOnBattery
    }

    @MainActor
    private func focusedSessionMonitorSleepSeconds(for source: SessionSource) -> TimeInterval {
        let base = focusedSessionRefreshIntervalSeconds(for: source)
        let missingCount = consecutiveMissingFocusedSignatureCountBySource[source] ?? 0
        guard missingCount > 0 else { return base }
        let multiplier = pow(2.0, Double(min(max(0, missingCount - 1), 3)))
        return min(120, max(10, base * multiplier))
    }

    /// The handle's `reloadFocusedSession` carries no enablement guard (SPEC §3.4) — this
    /// is the call site that owns it, exactly as the twelve deleted capability closures each
    /// opened with `guard indexer.<x>AgentEnabled else { return }`.
    @MainActor
    private func refreshFocusedSession(context: FocusedSessionContext, trigger: FocusedReloadTrigger) {
        guard focusedSessionContext == context else { return }
        guard Self.supportsFocusedSessionMonitoring(source: context.source) else { return }
        guard isAgentEnabled(context.source) else { return }
        let force = (trigger != .selection)
        handle(context.source).reloadFocusedSession(context.sessionID, force, trigger)
    }

    @MainActor
    private func focusedFileSignature(for context: FocusedSessionContext) -> FileSignature? {
        guard Self.supportsFocusedSessionMonitoring(source: context.source),
              let path = sourceAwareFocusedSignaturePath(for: context) else {
            return nil
        }
        return Self.logicalFocusedSignature(source: context.source, path: path)
    }

    /// Provider-neutral focused-monitor signature. A source declaring
    /// `descriptor.artifactRevision` (a directory artifact whose selected generation can
    /// move) resolves the currently selected path/stat/revision, so a successor or a
    /// sibling-only write changes the signature and trips a reload; an unresolvable
    /// artifact yields nil rather than a stat of a superseded file. Most sources stat
    /// the primary file; a source declaring `descriptor.logicalFileStat` (Cline's
    /// manifest+messages pair) contributes its logical unit stat instead, so
    /// companion-only writes change the signature and trip a reload. Internal so
    /// messages-only freshness is testable.
    static func logicalFocusedSignature(source: SessionSource, path: String) -> FileSignature? {
        let url = URL(fileURLWithPath: path)
        let descriptor = SessionSourceRegistry.descriptor(for: source)
        if let resolveArtifact = descriptor.artifactRevision {
            guard let revision = resolveArtifact(url) else { return nil }
            return FileSignature(path: revision.selectedURL.path,
                                 modifiedAt: Date(timeIntervalSince1970: TimeInterval(revision.physicalStat.mtime)),
                                 size: revision.physicalStat.size,
                                 manifestRevision: revision.manifestRevision)
        }
        if let logical = descriptor.logicalFileStat?(url) {
            return FileSignature(path: path,
                                 modifiedAt: Date(timeIntervalSince1970: TimeInterval(logical.mtime)),
                                 size: logical.size)
        }
        return fileSignature(atPath: path)
    }

    /// Provider-neutral search FileRefs for a session list — the same construction the
    /// ingest kick uses. A source declaring `descriptor.artifactRevision` anchors the
    /// FileRef to the currently selected revision (path/mtime/size) and carries the
    /// manifest revision; it never keeps an obsolete `Session.filePath` anchor, and an
    /// unresolvable artifact emits nothing. A source declaring
    /// `descriptor.logicalFileStat` contributes its logical unit stat, so
    /// companion-only writes re-ingest and stay FTS-current.
    /// Internal so the messages-only re-ingest path is testable without a live kick.
    static func searchFileRefs(for sessions: [Session]) -> [SearchIngestService.FileRef] {
        sessions.compactMap { session -> SearchIngestService.FileRef? in
            // Cursor DB-only sessions (filePath points at store.db, not a .jsonl
            // transcript) have no content for CursorSessionParser.parseFileFull to
            // read: JSONLReader silently yields zero events on a non-JSONL file, so
            // the parser returns an empty-but-non-nil Session that would otherwise get
            // upserted as search-ready and never revisited. Skip them here, same
            // detection idiom as CursorSessionIndexer.isDBOnlySession.
            if CursorSessionIndexer.isDBOnlySession(session) { return nil }
            let url = URL(fileURLWithPath: session.filePath)
            let descriptor = session.source.descriptor
            if let resolveArtifact = descriptor.artifactRevision {
                if let revision = resolveArtifact(url) {
                    return SearchIngestService.FileRef(path: revision.selectedURL.path,
                                                       mtime: revision.physicalStat.mtime,
                                                       size: revision.physicalStat.size,
                                                       manifestRevision: revision.manifestRevision, metadata: session)
                }
                // A pinned DSH fallback points at the copied primary inside Agent
                // Sessions' archive, outside the live canonical root. It is a stable
                // standalone file and must still enter search after the live bundle
                // disappears; physical stat is the correct archive revision.
                guard session.source == .deepseekHarness,
                      SessionArchiveManager.shared.isArchivedPrimary(session: session),
                      let stat = SessionFileStat.from(url) else { return nil }
                return SearchIngestService.FileRef(path: url.path,
                                                   mtime: stat.mtime,
                                                   size: stat.size, metadata: session)
            }
            guard let stat = descriptor.logicalFileStat?(url) ?? SessionFileStat.from(url) else {
                return nil
            }
            let usesIdentity = descriptor.parseFullByIdentity != nil
                && descriptor.searchUsesIdentityAtURL?(url) == true
            return SearchIngestService.FileRef(path: session.filePath,
                                               mtime: stat.mtime,
                                               size: stat.size,
                                               sessionID: usesIdentity ? session.id : nil,
                                               contentRevision: usesIdentity
                                                ? SearchIngestService.contentRevision(for: session)
                                                : nil, metadata: session)
        }
    }

    @MainActor
    private func sourceAwareFocusedSignaturePath(for context: FocusedSessionContext) -> String? {
        let livePath = handle(context.source)
            .currentSessions()
            .first(where: { $0.id == context.sessionID })?
            .filePath
        if let livePath, !livePath.isEmpty { return livePath }
        return context.filePath
    }

    @MainActor
    private func updateFocusedSignatureBaseline(for source: SessionSource, signature: FileSignature?) {
        lastFocusedSignatureBySource.removeAll()
        consecutiveMissingFocusedSignatureCountBySource.removeAll()
        if let signature {
            lastFocusedSignatureBySource[source] = signature
            consecutiveMissingFocusedSignatureCountBySource[source] = 0
        } else {
            consecutiveMissingFocusedSignatureCountBySource[source] = 1
        }
    }

    @MainActor
    private func registerFocusedSignatureObservation(context: FocusedSessionContext,
                                                     signature: FileSignature?) -> Bool {
        guard focusedSessionContext == context else { return false }
        let source = context.source
        let previous = lastFocusedSignatureBySource[source]
        if previous != signature {
            if let signature {
                lastFocusedSignatureBySource[source] = signature
                consecutiveMissingFocusedSignatureCountBySource[source] = 0
                return true
            }
            lastFocusedSignatureBySource.removeValue(forKey: source)
            let next = (consecutiveMissingFocusedSignatureCountBySource[source] ?? 0) + 1
            consecutiveMissingFocusedSignatureCountBySource[source] = next
            return false
        }
        if signature == nil {
            let next = (consecutiveMissingFocusedSignatureCountBySource[source] ?? 0) + 1
            consecutiveMissingFocusedSignatureCountBySource[source] = next
        } else {
            consecutiveMissingFocusedSignatureCountBySource[source] = 0
        }
        return false
    }

    private func performFocusedSessionCheck(context: FocusedSessionContext,
                                            trigger: FocusedReloadTrigger) async {
        while !Task.isCancelled {
            if trigger == .monitor {
                await TranscriptScrollSignal.shared.waitUntilQuiet()
                guard !Task.isCancelled else { return }
            }

            let completed: Bool? = await MainActor.run { [weak self] in
                guard let self else { return false }
                guard self.focusedSessionContext == context else { return false }
                guard self.appIsActive || trigger != .monitor else { return false }
                if trigger == .monitor, TranscriptScrollSignal.shared.isScrolling {
                    return nil
                }
                // Wheel/key/scroller delivery is also main-actor work, so this
                // preflight and the synchronous signature read cannot be split
                // by a newly delivered user scroll event.
                let signature = self.focusedFileSignature(for: context)
                guard self.registerFocusedSignatureObservation(context: context, signature: signature) else {
                    return false
                }
                self.refreshFocusedSession(context: context, trigger: trigger)
                return true
            }
            if completed != nil { return }
        }
    }

    /// Every registered source supports focused-session monitoring: its handle carries a
    /// `reloadFocusedSession`, which is what the twelve deleted capability rows each said
    /// with a literal `supportsFocusedMonitoring: { true }`.
    static func focusedSessionMonitoringSupported(for source: SessionSource) -> Bool {
        SessionSourceRegistry.bySource[source] != nil
    }

    private static func supportsFocusedSessionMonitoring(source: SessionSource) -> Bool {
        focusedSessionMonitoringSupported(for: source)
    }

    /// Provider-specific refresh signatures live behind the handles. OpenCode
    /// ignores mode/profile but retains trigger intent so monitor work can honor
    /// the transcript-scroll execution gate inside its detached worker.
    @MainActor
    private func triggerRefresh(for source: SessionSource,
                                mode: IndexRefreshMode,
                                trigger: IndexRefreshTrigger,
                                executionProfile: IndexRefreshExecutionProfile) {
        handle(source).refresh(mode, trigger, executionProfile)
    }

    @MainActor
    private func isSourceIndexing(_ source: SessionSource) -> Bool {
        handle(source).currentIsIndexing()
    }

    /// Returns the subset of currently enabled agents that support analytics.
    ///
    /// Derived from `enablementBySource` rather than its own per-provider list. The two
    /// used to be maintained in parallel — a new analytics provider had to be added to
    /// `AnalyticsSourceSupport` *and* remembered here — and nothing failed if you forgot
    /// the second one: the provider simply never entered an analytics build. Sharing the
    /// map means the omission now breaks enablement sync too, which is loud.
    func enabledAnalyticsSources() -> Set<String> {
        let enabled = enablementBySource.lazy.filter(\.value).map(\.key.rawValue)
        return Set(enabled).intersection(Self.analyticsSupportedSources)
    }

    /// Returns the set of analytics-supported sources that haven't completed a full backfill.
    func missingAnalyticsBackfillSources(db: IndexDB) async throws -> Set<String> {
        let needed = enabledAnalyticsSources()
        let completed = try await db.analyticsBackfillCompleteSources(version: Self.analyticsBackfillVersion)
        return needed.subtracting(completed)
    }

    @MainActor
    private func updateAnalyticsProgress(_ bySource: [String: (processed: Int, total: Int)], enabledSources: Set<String>, dateSpan: (String?, String?)) {
        let totals = bySource.values.reduce(into: (processed: 0, total: 0)) { partial, row in
            partial.processed += row.processed
            partial.total += row.total
        }
        let currentSource = enabledSources.first(where: { src in
            let row = bySource[src] ?? (0, 0)
            return row.total > 0 && row.processed < row.total
        })
        let completedSources = enabledSources.reduce(into: 0) { count, src in
            let row = bySource[src] ?? (0, 0)
            if row.total == 0 || row.processed >= row.total {
                count += 1
            }
        }
        analyticsBuildProgress = AnalyticsBuildProgress(
            processedSessions: totals.processed,
            totalSessions: totals.total,
            currentSource: currentSource,
            completedSources: completedSources,
            totalSources: enabledSources.count,
            dateStart: dateSpan.0,
            dateEnd: dateSpan.1
        )
    }

    @MainActor
    func requestAnalyticsBuildIfNeeded() {
        startAnalyticsBuild()
    }

    @MainActor
    func startAnalyticsBuild() {
        runAnalyticsBuild(preferIncremental: false)
    }

    @MainActor
    func updateAnalyticsNow() {
        runAnalyticsBuild(preferIncremental: true)
    }

    @MainActor
    func cancelAnalyticsBuild() {
        analyticsBuildTask?.cancel()
        analyticsBuildTask = nil
        analyticsProgressBySource = [:]
        analyticsPhase = .canceled
    }

    @MainActor
    private func runAnalyticsBuild(preferIncremental: Bool) {
        if analyticsPhase == .building || analyticsPhase == .queued { return }

        analyticsPhase = .queued
        analyticsBuildProgress = .empty

        let enabledSources = enabledAnalyticsSources()
        guard !enabledSources.isEmpty else {
            analyticsPhase = .idle
            return
        }

        analyticsBuildTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                let db = try IndexDB()
                let missing = try await self.missingAnalyticsBackfillSources(db: db)
                let hasPriorBuild = await MainActor.run { self.analyticsLastBuiltAt != nil }
                let incremental = preferIncremental && hasPriorBuild && missing.isEmpty
                let version = Self.analyticsBackfillVersion
                let indexer = AnalyticsIndexer(db: db, enabledSources: enabledSources)

                await MainActor.run {
                    self.analyticsPhase = .building
                    self.analyticsBuildProgress = .empty
                    self.analyticsProgressBySource = Dictionary(uniqueKeysWithValues: enabledSources.map { ($0, (0, 0)) })
                }

                var failedSources = Set<String>()
                if incremental {
                    LaunchProfiler.log("Unified: Analytics incremental refresh start (meta-derived)")
                    failedSources = await indexer.refresh(onSourceProgress: { source, processed, total in
                        if Task.isCancelled { return }
                        await MainActor.run {
                            self.analyticsProgressBySource[source] = (processed, total)
                        }
                    })
                    LaunchProfiler.log("Unified: Analytics incremental refresh complete")
                } else {
                    LaunchProfiler.log("Unified: Analytics full build start (meta-derived)")
                    failedSources = await indexer.fullBuild(onSourceComplete: { source in
                        if Task.isCancelled { return }
                        try? await db.setAnalyticsBackfillComplete(source: source, version: version)
                    }, onSourceProgress: { source, processed, total in
                        if Task.isCancelled { return }
                        await MainActor.run {
                            self.analyticsProgressBySource[source] = (processed, total)
                        }
                    })
                    LaunchProfiler.log("Unified: Analytics full build complete")
                }

                if Task.isCancelled {
                    await MainActor.run {
                        self.analyticsProgressBySource = [:]
                        self.analyticsPhase = .canceled
                        self.analyticsBuildTask = nil
                    }
                    return
                }

                if !failedSources.isEmpty {
                    #if DEBUG
                    print("[Indexing] Analytics build had \(failedSources.count) source failures: \(failedSources)")
                    #endif
                    await MainActor.run {
                        self.analyticsProgressBySource = [:]
                        self.analyticsPhase = .failed
                        self.analyticsBuildTask = nil
                    }
                    return
                }

                // Update progress with final date span
                let span = (try? await db.analyticsSessionDaySpan(sources: Array(enabledSources))) ?? (nil, nil)
                await MainActor.run {
                    self.analyticsProgressBySource = [:]
                    self.updateAnalyticsProgress([:], enabledSources: enabledSources, dateSpan: span)
                    self.analyticsLastBuiltAt = Date()
                    UserDefaults.standard.set(self.analyticsLastBuiltAt, forKey: Self.analyticsLastBuiltAtDefaultsKey)
                    self.analyticsIsStale = false
                    self.analyticsPhase = .ready
                    self.analyticsBuildTask = nil
                }
            } catch {
                #if DEBUG
                print("[Indexing] Analytics build failed: \(error)")
                #endif
                await MainActor.run { [weak self] in
                    self?.analyticsProgressBySource = [:]
                    self?.analyticsPhase = .failed
                    self?.analyticsBuildTask = nil
                }
            }
        }
    }

    // Remove a session from the unified list (e.g., missing file cleanup)
    func removeSession(id: String) {
        publishUnifiedAllSessions(allSessions.filter { $0.id != id })
        recomputeNow()
    }

    func applySearch() { query = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    func recomputeNow() {
        // Debounce rapid recompute calls (e.g., from projectSelection changes) to prevent UI freezes
        recomputeDebouncer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // recomputeNow() is only ever triggered by discrete user actions (filter
            // toggles, favorites, sort, project-filter clear) -- run at .userInitiated so
            // it doesn't queue behind background ingest (also .utility) on large corpora.
            let queue = FeatureFlags.interactiveFilterRecomputeQueue
            queue.async {
                let results = self.applyFiltersAndSort(to: self.allSessions)
                DispatchQueue.main.async {
                    self.sessions = results
                    self.sessionsFilterGeneration &+= 1
                }
            }
        }
        recomputeDebouncer = work
        // Discrete toggles (not typing) drive recomputeNow(), so a short debounce still
        // coalesces rapid multi-clicks without adding perceptible latency to a single one.
        let delay: TimeInterval = FeatureFlags.fastFilterRecomputeDebounce ? 0.08 : (FeatureFlags.increaseFilterDebounce ? 0.28 : 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// One row per source, from the same enabled-AND-included policy the list filter uses
    /// (`isSourceActive`): a source that is switched off or filtered out is reported `.ready`
    /// so it never blocks launch readiness.
    @MainActor
    private func updateLaunchState() {
        var phases: [SessionSource: LaunchPhase] = [:]
        for source in orderedSources {
            phases[source] = isSourceActive(source) ? handle(source).currentLaunchPhase() : .ready
        }

        let overall: LaunchPhase
        if phases.values.contains(.error) {
            overall = .error
        } else {
            overall = phases.values.max() ?? .idle
        }

        let blocking = phases.compactMap { source, phase -> SessionSource? in
            phase < .ready ? source : nil
        }

        let newState = LaunchState(
            sourcePhases: phases,
            overallPhase: overall,
            blockingSources: blocking,
            hasDisplayedSessions: hasPublishedInitialSessions
        )
        publishAfterCurrentUpdate { [weak self] in
            self?.launchState = newState
        }
    }

    private func publishAfterCurrentUpdate(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            Task { @MainActor in
                // Avoid "Publishing changes from within view updates" warnings by yielding
                // past the current render pass before mutating @Published state.
                await Task.yield()
                await Task.yield()
                work()
            }
        }
    }

    static func mergedAggregationResult(from work: SessionAggregationWork) -> SessionAggregationResult {
        var merged: [Session] = []
        // Registry order, which is the order the twelve `if enablement.x { append }` lines
        // this replaces ran in. The final sort is by modifiedAt, so this only fixes ties.
        for source in SessionSource.allCases where work.enablement.isEnabled(source) {
            merged.append(contentsOf: work.lists[source] ?? [])
        }
        for index in merged.indices {
            merged[index].isFavorite = work.favoritesSnapshot.contains(id: merged[index].id, source: merged[index].source)
        }
        let sessions = merged.sorted { lhs, rhs in
            if lhs.modifiedAt == rhs.modifiedAt { return lhs.id > rhs.id }
            return lhs.modifiedAt > rhs.modifiedAt
        }
        return SessionAggregationResult(sessions: sessions, favoritesVersion: work.favoritesVersion)
    }

    static func mergedSessions(from work: SessionAggregationWork) -> [Session] {
        mergedAggregationResult(from: work).sessions
    }

    static func shouldPublishAggregationResult(_ result: SessionAggregationResult,
                                               currentFavoritesVersion: UInt64) -> Bool {
        result.favoritesVersion == currentFavoritesVersion
    }

    /// Backs the "has commands" quick filter.
    ///
    /// Every JSONL provider is judged on real tool-call evidence. Claude,
    /// Antigravity and fx are stricter: an unparsed session counts as
    /// command-free because their lightweight pass does not populate
    /// `lightweightCommands` (fx only sets it on a full parse).
    static func passesHasCommandsFilter(_ session: Session) -> Bool {
        switch session.source {
        case .codex, .opencode, .hermes, .copilot, .droid, .openclaw, .cursor, .pi, .kimi, .grok, .qwen, .devin, .cline, .deepseekHarness:
            // hasToolCallEvent is precomputed once at Session construction from
            // `events` (Session.swift), so this no longer rescans the full
            // events array per session per recompute.
            if !session.events.isEmpty {
                return session.hasToolCallEvent
            }
            return (session.lightweightCommands ?? 0) > 0
        case .claude, .antigravity, .fx:
            if session.events.isEmpty { return false }
            return session.hasToolCallEvent
        }
    }

    static func passesLowMessageVisibilityFilter(_ session: Session) -> Bool {
        if session.source == .opencode { return true }
        if session.source == .antigravity { return true }
        if session.isSideChat { return true }
        if CursorSessionIndexer.isDBOnlySession(session) { return true }
        return session.messageCount == 0 || session.messageCount > 2
    }

    private func bumpFavoritesSnapshotVersion() {
        favoritesSnapshotVersion &+= 1
        favoritesAggregationVersion.send(favoritesSnapshotVersion)
    }

    /// Apply current UI filters and sort preferences to a list of sessions.
    /// Used for both unified.sessions and search results to ensure consistent filtering/sorting.
    func applyFiltersAndSort(to sessions: [Session]) -> [Session] {
        // Filter by source toggle AND global agent enablement — the one policy, read from
        // `activeSources` rather than written out a third time.
        let active = allowedSearchSources()
        let base = sessions.filter { active.contains($0.source) }

        // Apply FilterEngine (query, date, model, kinds, project, path)
        let filters = Filters(query: query,
                              dateFrom: dateFrom,
                              dateTo: dateTo,
                              model: selectedModel,
                              kinds: selectedKinds,
                              repoName: nil,
                              pathContains: nil,
                              archivedCodexDesktopOnly: showArchivedCodexDesktopOnly,
                              archivedClaudeDesktopOnly: showArchivedClaudeDesktopOnly,
                              archivedClaudeSessionIDs: archivedClaudeSessionIDs,
                              sideChatsOnly: false,
                              selectedProjectIdentity: projectSelection?.identity,
                              hiddenProjectRoots: hiddenProjectRoots)
        var results = FilterEngine.filterSessions(base, filters: filters)

        // Optional quick filter: sessions with commands (tool calls)
        if hasCommandsOnly {
            results = results.filter { Self.passesHasCommandsFilter($0) }
        }


        // Favorites-only filter (AND with text search)
        if showFavoritesOnly { results = results.filter { $0.isFavorite } }

        // Hide housekeeping-only sessions unless explicitly enabled in Settings.
        if !showHousekeepingSessionsPref { results = results.filter { !$0.isHousekeeping } }

        // Filter by message count preferences
        if hideZeroMessageSessionsPref {
            results = results.filter { s in
                // Do not drop OpenCode sessions purely on message-count heuristics yet.
                if s.source == .opencode { return true }
                if s.isSideChat { return true }
                // Cursor DB-only sessions have no transcript; keep them visible.
                if CursorSessionIndexer.isDBOnlySession(s) { return true }
                return s.messageCount > 0
            }
        }
        if hideLowMessageSessionsPref {
            results = results.filter { s in
                Self.passesLowMessageVisibilityFilter(s)
            }
        }

        // Apply sort
        results = applySort(results, descriptor: sortDescriptor)

        return results
    }

    /// SearchCoordinator has already applied the authoritative eligibility filters to
    /// hydrated sessions. Its lightweight result rows intentionally omit transcript
    /// events, so applying those filters again can reject valid command or side-chat
    /// matches. The view may only apply the user's display ordering here.
    func sortSearchResultsForDisplay(_ sessions: [Session]) -> [Session] {
        applySort(sessions, descriptor: sortDescriptor)
    }

    private func applySort(_ list: [Session], descriptor: SessionSortDescriptor) -> [Session] {
        switch descriptor.key {
        case .modified:
            return list.sorted { lhs, rhs in
                descriptor.ascending ? lhs.modifiedAt < rhs.modifiedAt : lhs.modifiedAt > rhs.modifiedAt
            }
        case .msgs:
            return list.sorted { lhs, rhs in
                descriptor.ascending ? lhs.messageCount < rhs.messageCount : lhs.messageCount > rhs.messageCount
            }
        case .repo:
            return Self.sortedByStringKey(list, ascending: descriptor.ascending) { $0.rowRepoDisplay.lowercased() }
        case .title:
            // Sort by the same value the column shows (`listTitle`, the column's `value:` keypath).
            return Self.sortedByStringKey(list, ascending: descriptor.ascending) { $0.listTitle.lowercased() }
        case .agent:
            return list.sorted { lhs, rhs in
                let l = lhs.source.rawValue
                let r = rhs.source.rawValue
                return descriptor.ascending ? (l, lhs.id) < (r, rhs.id) : (l, lhs.id) > (r, rhs.id)
            }
        case .size:
            return list.sorted { lhs, rhs in
                let l = lhs.fileSizeBytes ?? 0
                let r = rhs.fileSizeBytes ?? 0
                return descriptor.ascending ? (l, lhs.id) < (r, rhs.id) : (l, lhs.id) > (r, rhs.id)
            }
        }
    }

    /// Sort by a derived `String` key, computing the key exactly once per element
    /// (Schwartzian transform).
    ///
    /// The repo/title key getters (`rowRepoDisplay`, `listTitle`) are expensive
    /// derived values — they run project classifiers / path normalization / event
    /// scans. Calling them inside the comparator recomputes them O(n·log n) times,
    /// which froze the list for ~8s on large datasets (~3k+ sessions) and let the
    /// slow sort race past and overwrite faster sorts. Precomputing the key once
    /// reduces that to O(n) getter calls and keeps the sort sub-second.
    private static func sortedByStringKey(
        _ list: [Session],
        ascending: Bool,
        key: (Session) -> String
    ) -> [Session] {
        let decorated: [(key: String, id: String, session: Session)] =
            list.map { (key($0), $0.id, $0) }
        let sorted = decorated.sorted { lhs, rhs in
            ascending ? (lhs.key, lhs.id) < (rhs.key, rhs.id)
                      : (lhs.key, lhs.id) > (rhs.key, rhs.id)
        }
        return sorted.map(\.session)
    }

    // MARK: - Favorites
    func toggleFavorite(_ session: Session) {
        let nowStarred = favorites.toggle(id: session.id, source: session.source)
        if let idx = allSessions.firstIndex(where: { $0.id == session.id && $0.source == session.source }) {
            allSessions[idx].isFavorite = nowStarred
        }
        bumpFavoritesSnapshotVersion()

        let pins = UserDefaults.standard.object(forKey: PreferencesKey.Archives.starPinsSessions) as? Bool ?? true
        if nowStarred, pins {
            SessionArchiveManager.shared.pin(session: session)
        } else if !nowStarred {
            let removeArchive = UserDefaults.standard.bool(forKey: PreferencesKey.Archives.unstarRemovesArchive)
            SessionArchiveManager.shared.unstarred(source: session.source, id: session.id, removeArchive: removeArchive)
        }
        recomputeNow()
    }

    func toggleFavorite(_ id: String, source: SessionSource) {
        // Backward-compatible call site; prefer passing Session when available so pinning never depends on an array lookup.
        if let s = allSessions.first(where: { $0.id == id && $0.source == source }) {
            toggleFavorite(s)
        } else {
            bumpFavoritesSnapshotVersion()
            let nowStarred = favorites.toggle(id: id, source: source)
            if !nowStarred {
                let removeArchive = UserDefaults.standard.bool(forKey: PreferencesKey.Archives.unstarRemovesArchive)
                SessionArchiveManager.shared.unstarred(source: source, id: id, removeArchive: removeArchive)
            }
            recomputeNow()
        }
    }

    deinit {
        analyticsBuildTask?.cancel()
        newSessionMonitorTask?.cancel()
        focusedSessionMonitorTask?.cancel()
        let coordinator = searchIngestCoordinator
        Task { await coordinator.cancelAll() }
    }
}
    struct LaunchState {
        let sourcePhases: [SessionSource: LaunchPhase]
        let overallPhase: LaunchPhase
        let blockingSources: [SessionSource]
        let hasDisplayedSessions: Bool

        /// SPEC §8.2: seeded from `SessionSource.allCases`. The hand-written literal this
        /// replaces named eight of the twelve sources, so `sourcePhases` started life
        /// missing four providers.
        static let idle = LaunchState(
            sourcePhases: Dictionary(uniqueKeysWithValues: SessionSource.allCases.map { ($0, LaunchPhase.idle) }),
            overallPhase: .idle,
            blockingSources: SessionSource.allCases,
            hasDisplayedSessions: false
        )

        var isInteractive: Bool {
            overallPhase == .ready && hasDisplayedSessions
        }

        /// Safe point for audience-targeted launch UI. `overallPhase` is the
        /// maximum phase, so it cannot prove that every active source finished;
        /// the explicit blocking list can.
        var isAudienceReady: Bool {
            blockingSources.isEmpty && hasDisplayedSessions
        }

        var statusDescription: String {
            if isInteractive { return "Ready" }
            var text = String(localized: overallPhase.statusDescription)
            if !blockingSources.isEmpty {
                let joined = blockingSources.map { $0.displayName }.joined(separator: ", ")
                text += " (\(joined))"
            }
            return text
        }
    }
