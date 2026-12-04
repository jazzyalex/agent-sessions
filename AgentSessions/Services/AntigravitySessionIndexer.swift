import Foundation
import Combine
import SwiftUI

/// Session indexer for Antigravity CLI artifacts.
final class AntigravitySessionIndexer: ObservableObject, @unchecked Sendable {
    @Published private(set) var allSessions: [Session] = []
    @Published private(set) var sessions: [Session] = []
    @Published var isIndexing: Bool = false
    @Published var isProcessingTranscripts: Bool = false
    @Published var progressText: String = ""
    @Published var filesProcessed: Int = 0
    @Published var totalFiles: Int = 0
    @Published var indexingError: String? = nil
    @Published var hasEmptyDirectory: Bool = false
    @Published var launchPhase: LaunchPhase = .idle

    // Filters
    @Published var query: String = ""
    @Published var queryDraft: String = ""
    @Published var dateFrom: Date? = nil
    @Published var dateTo: Date? = nil
    @Published var selectedModel: String? = nil
    @Published var selectedKinds: Set<SessionEventKind> = Set(SessionEventKind.allCases)
    @Published var projectFilter: String? = nil
    @Published var isLoadingSession: Bool = false
    @Published var loadingSessionID: String? = nil
    @Published var unreadableSessionIDs: Set<String> = []
    // Transcript cache for accurate search
    private let transcriptCache = TranscriptCache()
    internal var searchTranscriptCache: TranscriptCache { transcriptCache }
    // Focus coordination for transcript vs list searches
    @Published var activeSearchUI: SessionIndexer.ActiveSearchUI = .none

    // Minimal transcript cache is not needed for MVP indexing; search integration comes later
    /// `var`, not `let`: the sessions-root override is re-read on every refresh
    /// so a Preferences change re-points discovery without an app restart.
    private var discovery: AntigravitySessionDiscovery
    private var lastSessionsRootOverride: String = ""
    internal var hydrateOverride: (() async throws -> [Session]?)? = nil
    internal var parseLightweightOverride: ((URL) -> Session?)? = nil
    internal var discoverSnapshotOverride: (() -> AntigravitySessionDiscovery.DiscoverySnapshot)? = nil
    internal var deletePersistedPathsOverride: (([String]) async throws -> Void)? = nil
    internal var persistSessionMetaOverride: ((SessionMetaRow) async throws -> Void)? = nil
    internal var parserRepairDefaultsOverride: UserDefaults? = nil
    /// Set once a forced repair pass finishes its reconciliation in this launch, even
    /// if it was incomplete, and before its rows are written. Later refreshes then
    /// do not force again, so an unrepairable
    /// row costs one full reparse per launch, not one per refresh. An incomplete pass
    /// still records no generation, so the next launch retries.
    private var parserRepairAttemptedThisLaunch = false
    internal var archiveMergeOverride: (([Session]) -> [Session])? = nil
    internal var reconciliationShouldContinueOverride: (() -> Bool)? = nil
    private let progressThrottler = ProgressThrottler()
    private var cancellables = Set<AnyCancellable>()
    private var previewMTimeByID: [String: Date] = [:]
    private var refreshToken = UUID()
    private var reloadingSessionIDs: Set<String> = []
    private let reloadLock = NSLock()
    private var lastFullReloadFileStatsBySessionID: [String: SessionFileStat] = [:]
    /// HideZero/HideLow are read inline in the $allSessions filter pipeline and
    /// in recomputeNow() below (raw UserDefaults reads, not @AppStorage); this
    /// key-filtered observer tracks exactly those two keys so toggling either
    /// preference refreshes the visible list instead of waiting for an
    /// unrelated input to change first. See
    /// AgentSessions/Support/FilteredDefaultsObserver.swift.
    private var recomputeDefaultsObserver: FilteredDefaultsObserver?

    init() {
        let initialOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.antigravitySessionsRootOverride) ?? ""
        self.discovery = AntigravitySessionDiscovery(customRoot: initialOverride.isEmpty ? nil : initialOverride)
        self.lastSessionsRootOverride = initialOverride

        // Debounced filtering similar to Claude indexer
        let inputs = Publishers.CombineLatest4(
            $query.removeDuplicates(),
            $dateFrom.removeDuplicates(by: OptionalDateEquality.eq),
            $dateTo.removeDuplicates(by: OptionalDateEquality.eq),
            $selectedModel.removeDuplicates()
        )
        Publishers.CombineLatest3(inputs, $selectedKinds.removeDuplicates(), $allSessions)
            .receive(on: FeatureFlags.backgroundIngestQueue)
            .map { [weak self] input, kinds, all -> [Session] in
                let (q, from, to, model) = input
                let filters = Filters(query: q, dateFrom: from, dateTo: to, model: model, kinds: kinds, repoName: self?.projectFilter, pathContains: nil)
                var results = FilterEngine.filterSessions(all, filters: filters)
                // Mirror default prefs behavior for message count filters
                let hideZero = UserDefaults.standard.object(forKey: "HideZeroMessageSessions") as? Bool ?? true
                let hideLow = UserDefaults.standard.object(forKey: "HideLowMessageSessions") as? Bool ?? true
                if hideZero { results = results.filter { $0.messageCount > 0 } }
                if hideLow { results = results.filter { $0.source == .antigravity || $0.messageCount == 0 || $0.messageCount > 2 } }
                return results
            }
            .receive(on: DispatchQueue.main)
            .assign(to: &$sessions)

        // recomputeNow() -> the filter pipeline above both consult HideZero/
        // HideLow via raw UserDefaults reads; track exactly those two keys so
        // toggling either preference refreshes the visible list.
        let recomputeObserver = FilteredDefaultsObserver(keys: [
            "HideZeroMessageSessions",
            "HideLowMessageSessions"
        ])
        self.recomputeDefaultsObserver = recomputeObserver
        recomputeObserver.publisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.recomputeNow() }
            .store(in: &cancellables)
    }

    var canAccessRootDirectory: Bool {
        let root = discovery.sessionsRoot()
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
    }

    func refresh(mode: IndexRefreshMode = .incremental,
                 trigger: IndexRefreshTrigger = .manual,
                 executionProfile: IndexRefreshExecutionProfile = .interactive) {
        if !AgentEnablement.isEnabled(.antigravity) { return }

        // Update discovery if override changed
        let currentOverride = UserDefaults.standard.string(forKey: PreferencesKey.Paths.antigravitySessionsRootOverride) ?? ""
        if currentOverride != lastSessionsRootOverride {
            discovery = AntigravitySessionDiscovery(customRoot: currentOverride.isEmpty ? nil : currentOverride)
            lastSessionsRootOverride = currentOverride
        }

        // Snapshot for the detached scan below. A later refresh() can reassign
        // `discovery` on the caller's thread while that scan is still enumerating,
        // and the scan must keep reading the root it started with.
        let scanDiscovery = discovery
        let root = scanDiscovery.sessionsRoot()
        #if DEBUG
        print("\nANTIGRAVITY INDEXING START: root=\(root.path) mode=\(mode) trigger=\(trigger.rawValue)")
        #endif
        LaunchProfiler.log("Antigravity.refresh: start (mode=\(mode), trigger=\(trigger.rawValue))")

        let token = UUID()
        refreshToken = token
        launchPhase = .hydrating
        isIndexing = true
        isProcessingTranscripts = false
        progressText = "Scanning…"
        filesProcessed = 0
        totalFiles = 0
        indexingError = nil
        hasEmptyDirectory = false

	        let requestedPriority: TaskPriority = executionProfile.deferNonCriticalWork ? .utility : .userInitiated
	        let prio: TaskPriority = FeatureFlags.lowerQoSForBackgroundIngest ? .utility : requestedPriority
		        Task.detached(priority: prio) { [weak self, token, executionProfile] in
		            guard let self else { return }

                let snapshot = self.discoverSnapshotOverride?() ?? scanDiscovery.discoverSnapshot()
                let metadata = await scanDiscovery.sessionMetadata(for: snapshot)
                guard self.refreshToken == token, !Task.isCancelled else { return }

                let config = SessionIndexingEngine.ScanConfig(
                    source: .antigravity,
                    discoverFiles: {
                        let files = snapshot.files
	                    LaunchProfiler.log("Antigravity.refresh: file enumeration done (files=\(files.count))")
	                    return files
	                },
	                parseLightweight: { [weak self] url in
                    if let override = self?.parseLightweightOverride {
                        return override(url)
                    }
                    return AntigravitySessionParser.parseFile(at: url)
                },
		                shouldThrottleProgress: FeatureFlags.throttleIndexingUIUpdates,
		                throttler: self.progressThrottler,
                        workerCount: executionProfile.workerCount,
                        sliceSize: executionProfile.sliceSize,
                        interSliceYieldNanoseconds: executionProfile.interSliceYieldNanoseconds,
		                onProgress: { processed, total in
		                    guard self.refreshToken == token else { return }
		                    self.totalFiles = total
		                    self.hasEmptyDirectory = (total == 0)
		                    self.filesProcessed = processed
		                    if processed > 0 {
		                        self.progressText = "Indexed \(processed)/\(total)"
		                    }
		                    if self.launchPhase == .hydrating {
		                        self.launchPhase = .scanning
		                    }
		                }
		            )

            let result = await SessionIndexingEngine.hydrateOrScan(
                hydrate: {
                    if let override = self.hydrateOverride {
                        return try await override()
                    }
                    return try await self.hydrateFromIndexDBIfAvailable()
                },
                config: config
            )

            guard self.refreshToken == token else { return }
            if Task.isCancelled { return }

            var hydratedReconciled: [Session]? = nil
            var hydratedDeletionError: Error? = nil
            if case .hydrated = result.kind {
                let shouldContinue: () -> Bool = {
                    if self.refreshToken != token { return false }
                    if Task.isCancelled { return false }
                    if let override = self.reconciliationShouldContinueOverride, !override() { return false }
                    return true
                }
                let repairDefaults = self.parserRepairDefaultsOverride ?? UserDefaults.standard
                let needsRepair = !self.parserRepairAttemptedThisLaunch
                    && repairDefaults.integer(forKey: Self.parserGenerationDefaultsKey) < Self.parserGeneration
                let reconciliation = Self.reconcileHydratedSessions(
                    hydrated: result.sessions,
                    snapshot: snapshot,
                    parseNew: config.parseLightweight,
                    currentStat: { Self.fileStat(for: $0) },
                    forceReparse: needsRepair,
                    shouldContinue: shouldContinue
                )
                // A pass superseded or cancelled during reconciliation does not
                // consume this launch's attempt. The attempt is consumed here, before
                // the archive merge and the repair writes, so a pass superseded,
                // cancelled or failed after this point retries on the next launch.
                if needsRepair, shouldContinue() {
                    self.parserRepairAttemptedThisLaunch = true
                }
                guard self.refreshToken == token else { return }
                if Task.isCancelled { return }
                let enriched = Self.enrichDiscoveredSessions(reconciliation.sessions, metadata: metadata,
                                                             previous: result.sessions, parseFallback: config.parseLightweight)
                let withArchives: [Session] = {
                    if let override = self.archiveMergeOverride {
                        return override(enriched.sessions)
                    }
                    return SessionArchiveManager.shared.mergePinnedArchiveFallbacks(into: enriched.sessions, source: .antigravity)
                }()
                guard self.refreshToken == token, !Task.isCancelled else { return }
                // Persist the selected path before removing an old winner so the
                // same conversation's index and user annotations retain its ID.
                do {
                    try await self.persistMetadata(enriched.changed, while: shouldContinue)
                    if shouldContinue(), !reconciliation.confirmedMissingPaths.isEmpty {
                        if let deleteOverride = self.deletePersistedPathsOverride {
                            try await deleteOverride(reconciliation.confirmedMissingPaths)
                        } else {
                            let db = try IndexDB()
                            _ = try await db.deleteSessionsForPaths(source: SessionSource.antigravity.rawValue, paths: reconciliation.confirmedMissingPaths)
                        }
                    }
                } catch {
                    hydratedDeletionError = error
                }
                if needsRepair {
                    // A failed or cancelled repair leaves the generation unchanged.
                    // This launch's attempt is already consumed, so the next launch
                    // retries, not the next refresh. The in-memory list is already
                    // correct for this launch either way.
                    var repairDB: IndexDB? = nil
                    _ = await Self.persistParserRepair(
                        reparsed: reconciliation.reparsed.map { parsed in
                            enriched.byID[parsed.id] ?? parsed
                        },
                        completed: reconciliation.completed,
                        defaults: repairDefaults,
                        shouldContinue: shouldContinue,
                        write: { row in
                            if let override = self.persistSessionMetaOverride {
                                try await override(row)
                            } else {
                                let db = try repairDB ?? IndexDB()
                                repairDB = db
                                try await db.upsertSessionMetaCore(row)
                            }
                        })
                }
                guard self.refreshToken == token else { return }
                if Task.isCancelled { return }
                hydratedReconciled = withArchives
            }

            let sessionsForPreview: [Session]
            if let hydratedReconciled {
                sessionsForPreview = hydratedReconciled
            } else {
                let enriched = Self.enrichDiscoveredSessions(result.sessions, metadata: metadata,
                                                             previous: [], parseFallback: config.parseLightweight)
                do {
                    try await self.persistMetadata(enriched.changed) { self.refreshToken == token && !Task.isCancelled }
                } catch {
                    hydratedDeletionError = error
                }
                sessionsForPreview = enriched.sessions
            }
            var previewTimes: [String: Date] = [:]
            previewTimes.reserveCapacity(sessionsForPreview.count)
            for s in sessionsForPreview {
		                let url = URL(fileURLWithPath: s.filePath)
		                if let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
		                   let m = rv.contentModificationDate {
		                    previewTimes[s.id] = m
		                }
		            }
		            let previewTimesByID = previewTimes
		            let hydratedReconciledSnapshot = hydratedReconciled
		            let hydratedDeletionErrorSnapshot = hydratedDeletionError

		            await MainActor.run {
		                guard self.refreshToken == token else { return }
		                switch result.kind {
	                case .hydrated:
                    guard let reconciled = hydratedReconciledSnapshot else { return }
                    LaunchProfiler.log("Antigravity.refresh: DB hydrate hit (sessions=\(reconciled.count))")
                    self.publishRefreshedSessions(reconciled)
                    self.isIndexing = false
	                    self.filesProcessed = reconciled.count
		                    self.totalFiles = reconciled.count
		                    if hydratedDeletionErrorSnapshot != nil {
		                        self.indexingError = "Index cleanup did not persist; showing reconciled rows."
		                    }
		                    self.progressText = "Loaded \(reconciled.count) from index"
		                    self.launchPhase = .ready
		                    self.previewMTimeByID = previewTimesByID
		                    #if DEBUG
		                    print("[Launch] Hydrated Antigravity sessions from DB: count=\(reconciled.count)")
		                    #endif
		                    return
	                case .scanned:
	                    break
	                }

		                LaunchProfiler.log("Antigravity.refresh: sessions merged (total=\(result.sessions.count))")
		                self.previewMTimeByID = previewTimesByID
		                self.publishRefreshedSessions(sessionsForPreview)
                            if hydratedDeletionErrorSnapshot != nil {
                                self.indexingError = "Session metadata did not persist; showing scanned rows."
                            }
		                self.isIndexing = false
	                if FeatureFlags.throttleIndexingUIUpdates {
                    self.filesProcessed = self.totalFiles
                    if self.totalFiles > 0 {
                        self.progressText = "Indexed \(self.totalFiles)/\(self.totalFiles)"
                    }
                }
                #if DEBUG
                print("ANTIGRAVITY INDEXING DONE: total=\(self.totalFiles)")
                #endif

                // Background transcript cache generation for accurate search (bounded batch).
                let mergedWithArchives = sessionsForPreview
                let delta: [Session] = {
                    var out: [Session] = []
                    out.reserveCapacity(mergedWithArchives.count)
                    for s in mergedWithArchives {
                        if s.events.isEmpty { continue }
                        if s.messageCount <= 2 { continue }
                        out.append(s)
                        if out.count >= 256 { break }
                    }
                    return out
                }()
                if !delta.isEmpty && !executionProfile.deferNonCriticalWork {
                    self.isProcessingTranscripts = true
	                    self.progressText = "Processing transcripts..."
	                    self.launchPhase = .transcripts
	                    let cache = self.transcriptCache
	                    let finishPrewarm: @Sendable @MainActor () -> Void = { [weak self, token] in
	                        guard let self, self.refreshToken == token else { return }
	                        LaunchProfiler.log("Antigravity.refresh: transcript prewarm complete")
	                        self.isProcessingTranscripts = false
	                        self.progressText = "Ready"
	                        self.launchPhase = .ready
	                    }
	                    Task.detached(priority: FeatureFlags.backgroundIngestTaskPriority) { [delta, cache, finishPrewarm] in
	                        LaunchProfiler.log("Antigravity.refresh: transcript prewarm start (delta=\(delta.count))")
	                        await cache.generateAndCache(sessions: delta)
	                        await finishPrewarm()
	                    }
	                } else {
	                    self.progressText = "Ready"
	                    self.launchPhase = .ready
	                }
	            }
	        }
    }

    private func hydrateFromIndexDBIfAvailable() async throws -> [Session]? {
        // Hydrate from session_meta without rollups gating.
        let db = try IndexDB()
        let repo = SessionMetaRepository(db: db)
        let list = try await repo.fetchSessions(for: .antigravity)
        guard !list.isEmpty else { return nil }
        return list.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    internal static func normalizedSessionPath(_ path: String) -> String {
        AntigravitySessionDiscovery.normalizedPath(path)
    }

    internal static func normalizedSessionPath(for url: URL) -> String {
        normalizedSessionPath(url.path)
    }

    /// Bump when `AntigravityTranscriptParser` changes what it stores in a session
    /// row. Hydrated rows are otherwise skipped while mtime and size are unchanged,
    /// so a parser fix would never reach them.
    static let parserGeneration = 4
    static let parserGenerationDefaultsKey = "AntigravityIndexParserGeneration"

    internal struct HydratedReconciliation {
        var sessions: [Session]
        var confirmedMissingPaths: [String]
        /// Sessions re-parsed in this pass (changed files, plus every hydrated CLI
        /// transcript when `forceReparse` is set).
        var reparsed: [Session] = []
        /// False when `shouldContinue` stopped the pass early, or when a forced
        /// reparse could not reparse a hydrated CLI transcript row.
        var completed: Bool = true
    }

    /// Writes every reparsed session row, then — only if the pass finished and every
    /// write succeeded — records the parser generation. Returns true when the
    /// generation was advanced. `upsertSessionMetaCore` updates the parser-owned
    /// columns and leaves analytics-owned fields alone.
    internal static func persistParserRepair(
        reparsed: [Session],
        completed: Bool,
        defaults: UserDefaults,
        shouldContinue: () -> Bool = { true },
        write: (SessionMetaRow) async throws -> Void
    ) async -> Bool {
        guard completed else { return false }
        for session in reparsed {
            guard shouldContinue() else { return false }
            do {
                try await write(SessionIndexer.sessionMetaRow(from: session))
            } catch {
                return false
            }
        }
        guard shouldContinue() else { return false }
        defaults.set(parserGeneration, forKey: parserGenerationDefaultsKey)
        return true
    }

    /// Rows the parser repair targets: CLI transcripts, dispatched by the same
    /// extension check as `AntigravitySessionParser.parseFile`. Markdown artifact
    /// rows always store a nil model, so a forced reparse cannot change them.
    internal static func isParserRepairTarget(path: String) -> Bool {
        URL(fileURLWithPath: path).pathExtension.lowercased() == "jsonl"
    }

    internal static func reconcileHydratedSessions(
        hydrated: [Session],
        snapshot: AntigravitySessionDiscovery.DiscoverySnapshot,
        parseNew: (URL) -> Session?,
        currentStat: (URL) -> SessionFileStat? = { fileStat(for: $0) },
        forceReparse: Bool = false,
        shouldContinue: () -> Bool = { true }
    ) -> HydratedReconciliation {
        var hydratedByPath: [String: Session] = [:]
        hydratedByPath.reserveCapacity(hydrated.count)
        for s in hydrated {
            let key = normalizedSessionPath(s.filePath)
            if hydratedByPath[key] == nil { hydratedByPath[key] = s }
        }
        var discoveredByPath: [String: URL] = [:]
        discoveredByPath.reserveCapacity(snapshot.files.count)
        for url in snapshot.files {
            let key = normalizedSessionPath(for: url)
            if discoveredByPath[key] == nil { discoveredByPath[key] = url }
        }
        var placeholders: [Session] = []
        placeholders.reserveCapacity(hydrated.count)
        var placeholderIndexByPath: [String: Int] = [:]
        var confirmedMissing: [String] = []
        var reparsed: [Session] = []
        var completed = true
        for s in hydrated {
            let key = normalizedSessionPath(s.filePath)
            if !snapshot.isAuthoritative(path: s.filePath) {
                // A forced reparse cannot repair a targeted row whose root was not
                // fully scanned (the file loop below may never reach it), so the pass
                // is incomplete and must be retried rather than recorded as done.
                // This also covers every non-authoritative row the loop does reach.
                if forceReparse, isParserRepairTarget(path: s.filePath) { completed = false }
                placeholderIndexByPath[key] = placeholders.count
                placeholders.append(s)
                continue
            }
            if discoveredByPath[key] == nil {
                if snapshot.shadowedPaths.contains(key), isParserRepairTarget(path: key) {
                    // If the selected copy fails decoding, keep the readable
                    // previous copy instead of losing the conversation.
                    placeholders.append(s)
                } else {
                    // The index removes rows by their persisted spelling.
                    confirmedMissing.append(s.filePath)
                }
                continue
            }
            placeholderIndexByPath[key] = placeholders.count
            placeholders.append(s)
        }
        for url in snapshot.files {
            if !shouldContinue() { completed = false; break }
            let key = normalizedSessionPath(for: url)
            if let cached = hydratedByPath[key] {
                // Under a forced repair every targeted hydrated row the loop reaches
                // must end up reparsed; otherwise its stale row would survive a pass
                // recorded as done. Non-targeted rows behave as without a repair.
                let forced = forceReparse && isParserRepairTarget(path: cached.filePath)
                // A non-authoritative targeted row was already marked incomplete above.
                guard snapshot.isAuthoritative(path: cached.filePath) else { continue }
                guard let stat = currentStat(url) else {
                    if forced { completed = false }
                    continue
                }
                let cachedSecond = Int64(cached.modifiedAt.timeIntervalSince1970)
                let cachedSize = cached.fileSizeBytes.map { Int64($0) }
                if !forced, cachedSecond == stat.mtime && cachedSize == stat.size { continue }
                guard shouldContinue() else { completed = false; break }
                if let fresh = parseNew(url) {
                    reparsed.append(fresh)
                    if let idx = placeholderIndexByPath[key] {
                        placeholders[idx] = fresh
                    } else {
                        placeholderIndexByPath[key] = placeholders.count
                        placeholders.append(fresh)
                    }
                } else if forced {
                    completed = false
                }
                continue
            }
            guard shouldContinue() else { completed = false; break }
            if let session = parseNew(url) {
                let parsedKey = normalizedSessionPath(session.filePath)
                if placeholderIndexByPath[parsedKey] == nil {
                    placeholderIndexByPath[parsedKey] = placeholders.count
                    placeholders.append(session)
                }
            }
        }
        let ordered = placeholders.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.id < $1.id
        }
        return HydratedReconciliation(sessions: ordered,
                                      confirmedMissingPaths: confirmedMissing.sorted(),
                                      reparsed: reparsed,
                                      completed: completed)
    }

    struct EnrichedSessions {
        let sessions: [Session]
        let changed: [Session]
        let byID: [String: Session]
    }

    static func enrichDiscoveredSessions(
        _ sessions: [Session],
        metadata: [String: AntigravitySessionDiscovery.SessionMetadata],
        previous: [Session],
        parseFallback: (URL) -> Session?
    ) -> EnrichedSessions {
        let oldByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var selected: [String: Session] = [:]
        var changed: [Session] = []
        for session in sessions {
            let path = normalizedSessionPath(session.filePath)
            guard let entry = metadata[path] else { continue }
            let old = oldByID[session.id]
            let samePath = old.map { normalizedSessionPath($0.filePath) == path } ?? false
            let hasStoredTitle = session.hasAntigravitySummaryTitle
            let hasStoredWorkspace = AntigravityConversationSummary.providesWorkspace(session)
            var parsed = session
            if let summary = entry.summary,
               (hasStoredTitle && summary.title == nil || hasStoredWorkspace && summary.workingDirectory == nil) {
                guard let fallback = parseFallback(URL(fileURLWithPath: session.filePath)) else {
                    selected[session.id] = session
                    continue
                }
                parsed = fallback
            }
            let summary = entry.summary
            let preservedSummary = summary == nil && samePath ? old : nil
            let parent = summary == nil ? (preservedSummary ?? parsed).parentSessionID : summary?.parentID
            let agent = parent == nil ? nil :
                (summary == nil ? (preservedSummary ?? parsed).subagentType : summary?.agentName)
            let provenance = summary.map { AntigravityConversationSummary.provenance(for: $0) }
                ?? preservedSummary?.originSource ?? parsed.originSource
            let record = copy(
                parsed,
                carrying: old,
                cwd: summary?.workingDirectory ?? preservedSummary?.lightweightCwd ?? parsed.lightweightCwd,
                title: summary?.title ?? preservedSummary?.lightweightTitle ?? parsed.lightweightTitle,
                parent: parent,
                agent: agent,
                originSource: provenance,
                surface: entry.surface
            )
            selected[session.id] = record
            if !samePath || old?.surface != record.surface || old?.lightweightTitle != record.lightweightTitle
                || old?.lightweightCwd != record.lightweightCwd || old?.parentSessionID != record.parentSessionID
                || old?.subagentType != record.subagentType || old?.originSource != record.originSource
                || old?.model != record.model {
                changed.append(record)
            }
        }

        let enriched = sessions.compactMap { session -> Session? in
            guard let winner = selected[session.id] else { return session }
            return normalizedSessionPath(session.filePath) == normalizedSessionPath(winner.filePath) ? winner : nil
        }
        return EnrichedSessions(sessions: enriched, changed: changed, byID: selected)
    }

    private func persistMetadata(_ sessions: [Session], while shouldContinue: () -> Bool) async throws {
        guard !sessions.isEmpty else { return }
        var writer: IndexDB?
        for session in sessions {
            guard shouldContinue() else { throw CancellationError() }
            let row = SessionIndexer.sessionMetaRow(from: session)
            if let override = persistSessionMetaOverride {
                try await override(row)
            } else {
                let db = try writer ?? IndexDB()
                writer = db
                try await db.upsertSessionMetaCore(row)
            }
        }
    }

    static func mergingParsedTranscript(_ parsed: Session, into current: Session) -> Session? {
        guard normalizedSessionPath(parsed.filePath) == normalizedSessionPath(current.filePath) else { return nil }
        return copy(
            parsed,
            carrying: current,
            cwd: current.lightweightCwd ?? parsed.lightweightCwd,
            title: current.hasAntigravitySummaryTitle
                ? current.lightweightTitle : parsed.lightweightTitle ?? current.lightweightTitle,
            parent: current.parentSessionID,
            agent: current.subagentType,
            originSource: current.originSource,
            surface: current.surface
        )
    }

    private static func copy(
        _ parsed: Session, carrying previous: Session?, cwd: String?, title: String?,
        parent: String?, agent: String?, originSource: String?, surface: SessionSurface?
    ) -> Session {
        let samePath = previous.flatMap {
            normalizedSessionPath($0.filePath) == normalizedSessionPath(parsed.filePath) ? $0 : nil
        }
        let repoName = (cwd == samePath?.lightweightCwd ? samePath?.lightweightRepoName : nil)
            ?? (cwd == parsed.lightweightCwd ? parsed.lightweightRepoName : nil)
        // A fresh JSONL parse can clear the model when the latest response does not identify it.
        let model = parsed.filePath.lowercased().hasSuffix(".jsonl") ? parsed.model : parsed.model ?? samePath?.model
        var session = Session(
            id: parsed.id,
            source: parsed.source,
            startTime: parsed.startTime ?? samePath?.startTime,
            endTime: parsed.endTime ?? samePath?.endTime,
            model: model,
            filePath: parsed.filePath,
            fileSizeBytes: parsed.fileSizeBytes ?? samePath?.fileSizeBytes,
            eventCount: parsed.eventCount,
            events: parsed.events,
            cwd: cwd,
            repoName: repoName,
            lightweightTitle: title,
            lightweightCommands: parsed.lightweightCommands ?? samePath?.lightweightCommands,
            isHousekeeping: parsed.isHousekeeping,
            parentSessionID: parent,
            subagentType: agent,
            customTitle: previous?.customTitle ?? parsed.customTitle,
            originator: parsed.originator,
            originSource: originSource,
            surface: surface,
            reasoningEffort: parsed.reasoningEffort,
            deletedAt: parsed.deletedAt
        )
        session.isFavorite = previous?.isFavorite ?? parsed.isFavorite
        session.sourceFileStat = parsed.sourceFileStat
        session.sourceSearchHasOmissions = parsed.sourceSearchHasOmissions
        return session
    }

    @MainActor
    private func publishRefreshedSessions(_ refreshed: [Session]) {
        let previous = Dictionary(allSessions.map { ($0.id, $0) }, uniquingKeysWith: { old, _ in old })
        allSessions = refreshed.map { current in
            guard let prior = previous[current.id] else { return current }
            var merged = current
            merged.isFavorite = prior.isFavorite
            guard Self.normalizedSessionPath(prior.filePath) == Self.normalizedSessionPath(current.filePath) else {
                transcriptCache.remove(current.id)
                unreadableSessionIDs.remove(current.id)
                reloadLock.lock()
                lastFullReloadFileStatsBySessionID.removeValue(forKey: current.id)
                reloadLock.unlock()
                return merged
            }
            return merged
        }
    }

    func applySearch() {
        query = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        recomputeNow()
    }

    func recomputeNow() {
        let filters = Filters(query: query, dateFrom: dateFrom, dateTo: dateTo, model: selectedModel, kinds: selectedKinds, repoName: projectFilter, pathContains: nil)
        var results = FilterEngine.filterSessions(allSessions, filters: filters)
        let hideZero = UserDefaults.standard.object(forKey: "HideZeroMessageSessions") as? Bool ?? true
	        let hideLow = UserDefaults.standard.object(forKey: "HideLowMessageSessions") as? Bool ?? true
	        if hideZero { results = results.filter { $0.messageCount > 0 } }
	        if hideLow { results = results.filter { $0.source == .antigravity || $0.messageCount == 0 || $0.messageCount > 2 } }
	        Task { @MainActor [weak self] in
	            self?.sessions = results
	        }
	    }

    enum ReloadReason: String {
        case selection
        case focusedSessionMonitor
        case manualRefresh
    }

    // Reload a specific lightweight session with a parse pass.
    func reloadSession(id: String,
                       force: Bool = false,
                       reason: ReloadReason = .selection) {
        reloadLock.lock()
        if reloadingSessionIDs.contains(id) {
            reloadLock.unlock()
            return
        }
        reloadingSessionIDs.insert(id)
        reloadLock.unlock()

        let existingSnapshot: Session? = {
            if Thread.isMainThread {
                return self.allSessions.first(where: { $0.id == id })
            }
            var session: Session?
            DispatchQueue.main.sync {
                session = self.allSessions.first(where: { $0.id == id })
            }
            return session
        }()

        let bgQueue = FeatureFlags.backgroundIngestQueue
        bgQueue.async {
            defer {
                self.reloadLock.lock()
                self.reloadingSessionIDs.remove(id)
                self.reloadLock.unlock()
            }

            guard let existing = existingSnapshot,
                  FileManager.default.fileExists(atPath: existing.filePath) else {
                return
            }

            let hasLoadedEvents = !existing.events.isEmpty
            if hasLoadedEvents && !force { return }

            let url = URL(fileURLWithPath: existing.filePath)
            let preParseStat = Self.fileStat(for: url)
            self.reloadLock.lock()
            let lastReloadStat = self.lastFullReloadFileStatsBySessionID[id]
            self.reloadLock.unlock()

            if force,
               reason != .manualRefresh,
               hasLoadedEvents,
               let preParseStat,
               let lastReloadStat,
               preParseStat == lastReloadStat {
                return
            }

            let shouldSurfaceLoadingState = reason == .manualRefresh || !hasLoadedEvents
            if shouldSurfaceLoadingState {
                Task { @MainActor [weak self] in
                    self?.isLoadingSession = true
                    self?.loadingSessionID = id
                }
            }

            let full = AntigravitySessionParser.parseFileFull(at: url, forcedID: id)

            let postParseStat = Self.fileStat(for: url)
            self.reloadLock.lock()
            if let preParseStat {
                self.lastFullReloadFileStatsBySessionID[id] = preParseStat
            } else {
                self.lastFullReloadFileStatsBySessionID.removeValue(forKey: id)
            }
            self.reloadLock.unlock()
            if preParseStat != postParseStat {
                #if DEBUG
            print("Antigravity file changed during reload; next monitor tick will retry")
                #endif
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if shouldSurfaceLoadingState, self.loadingSessionID == id {
                        self.isLoadingSession = false
                        self.loadingSessionID = nil
                    }
                }

                if let full, let idx = self.allSessions.firstIndex(where: { $0.id == id }) {
                    guard let merged = Self.mergingParsedTranscript(full, into: self.allSessions[idx]) else { return }
                    self.allSessions[idx] = merged
                    self.unreadableSessionIDs.remove(id)
                    if let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                       let m = rv.contentModificationDate {
                        self.previewMTimeByID[id] = m
                    }
                } else if full == nil,
                          self.allSessions.contains(where: {
                              $0.id == id && Self.normalizedSessionPath($0.filePath) == Self.normalizedSessionPath(for: url)
                          }) {
                    self.unreadableSessionIDs.insert(id)
                }
            }
        }
    }

    private static func fileStat(for url: URL) -> SessionFileStat? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate else {
            return nil
        }
        let size = Int64(values.fileSize ?? 0)
        return SessionFileStat(mtime: Int64(modified.timeIntervalSince1970), size: size)
    }

    func isPreviewStale(id: String) -> Bool {
        guard let existing = allSessions.first(where: { $0.id == id }) else { return false }
        let url = URL(fileURLWithPath: existing.filePath)
        guard let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
              let current = rv.contentModificationDate else { return false }
        guard let preview = previewMTimeByID[id] else { return false }
        return current > preview
    }

    func refreshPreview(id: String) {
        guard let existing = allSessions.first(where: { $0.id == id }) else { return }
        let url = URL(fileURLWithPath: existing.filePath)
        let previewOnly = existing.events.isEmpty
        FeatureFlags.backgroundIngestQueue.async {
            // Use the timestamp observed before parsing. An append during the
            // read must still leave the preview eligible for another refresh.
            let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let parsed = previewOnly ? AntigravitySessionParser.parseFile(at: url, forcedID: id)
                : AntigravitySessionParser.parseFileFull(at: url, forcedID: id)
            guard let parsed else { return }
            Task { @MainActor [weak self] in
                self?.publishPreview(parsed, observedModification: modifiedAt)
            }
        }
    }

    @MainActor
    private func publishPreview(_ parsed: Session, observedModification: Date?) {
        guard let index = allSessions.firstIndex(where: { $0.id == parsed.id }),
              let merged = Self.mergingParsedTranscript(parsed, into: allSessions[index]) else { return }
        // A lightweight preview already in flight must not replace a transcript
        // loaded after the preview began.
        if merged.events.isEmpty, !allSessions[index].events.isEmpty { return }
        allSessions[index] = merged
        if let observedModification { previewMTimeByID[parsed.id] = observedModification }
    }

    // Parse all lightweight sessions (for Analytics or full-index use cases)
    func parseAllSessionsFull(progress: @escaping (Int, Int) -> Void) async {
        let lightweightSessions = allSessions.filter { $0.events.isEmpty }
        guard !lightweightSessions.isEmpty else {
            #if DEBUG
            print("No lightweight Antigravity sessions to parse")
            #endif
            return
        }

        #if DEBUG
        print("Starting full parse of \(lightweightSessions.count) lightweight Antigravity sessions")
        #endif

        for (index, session) in lightweightSessions.enumerated() {
            let url = URL(fileURLWithPath: session.filePath)

            // Report progress on main thread
            await MainActor.run {
                progress(index + 1, lightweightSessions.count)
            }

            // Parse on background thread
            let fullSession = await Task.detached(priority: .userInitiated) {
                return AntigravitySessionParser.parseFileFull(at: url, forcedID: session.id)
            }.value

            // Update allSessions on main thread
            if let fullSession = fullSession {
                await MainActor.run {
                    if let idx = self.allSessions.firstIndex(where: { $0.id == session.id }),
                       let merged = Self.mergingParsedTranscript(fullSession, into: self.allSessions[idx]) {
                        self.allSessions[idx] = merged
                        self.unreadableSessionIDs.remove(session.id)

                        // Update transcript cache
                        let filters: TranscriptFilters = .current(showTimestamps: false, showMeta: false)
                        let transcript = SessionTranscriptBuilder.buildPlainTerminalTranscript(
                            session: merged,
                            filters: filters,
                            mode: .normal
                        )
                        self.transcriptCache.set(merged.id, transcript: transcript)
                    }
                }
            }
        }

        #if DEBUG
        print("Completed parsing \(lightweightSessions.count) lightweight Antigravity sessions")
        #endif
    }

    // Update an existing session after full parse (used by SearchCoordinator)
    func updateSession(_ updated: Session) {
        guard let idx = allSessions.firstIndex(where: { $0.id == updated.id }),
              let merged = Self.mergingParsedTranscript(updated, into: allSessions[idx]) else { return }
        allSessions[idx] = merged
        let filters: TranscriptFilters = .current(showTimestamps: false, showMeta: false)
        let transcript = SessionTranscriptBuilder.buildPlainTerminalTranscript(session: merged, filters: filters, mode: .normal)
        transcriptCache.set(merged.id, transcript: transcript)
    }

}

// MARK: - SessionIndexerProtocol Conformance
extension AntigravitySessionIndexer: SessionIndexerProtocol {}
