import Foundation
import CryptoKit

/// Dedicated search-corpus ingest. Serial, .utility, yields between files.
///
/// Mirrors the transaction shape of the deleted `AnalyticsIndexer.indexFileIfNeeded`
/// (removed in 31f6a619 when analytics moved to a session_meta-derived pipeline) but
/// is scoped to only the search-corpus writes: `upsertFile` + `upsertSessionMeta` +
/// `upsertSessionSearch` (+ `upsertSessionToolIO` when enabled and recent). Analytics
/// (`session_days`/rollups) are out of scope here; they are derived separately from
/// `session_meta` by `AnalyticsIndexer`.
///
/// Skip-gated by `fetchSearchReadyPaths` (mtime+size+format_version), so steady-state
/// incremental runs touch only new/changed files.
actor SearchIngestService {
    /// Authoritative identity view produced by the provider's just-completed refresh.
    /// nil at the call site means enumeration failed, which must never be interpreted
    /// as an empty database.
    struct IdentitySnapshot: Equatable, Sendable {
        let storagePaths: Set<String>
        let sessionIDs: Set<String>

        static let empty = IdentitySnapshot(storagePaths: [], sessionIDs: [])

        /// Authoritative absence of identities at a provider-owned live database path.
        /// Keeping the path is what lets cleanup remove rows from a database that was
        /// deleted or replaced by a legacy backend without claiming archive copies.
        static func authoritativeEmpty(storagePath: String) -> IdentitySnapshot {
            IdentitySnapshot(storagePaths: [storagePath], sessionIDs: [])
        }

        /// Safe constructor for the "database is gone" case. Cleanup reads an empty
        /// snapshot as *delete every identity row for this path*, so a bare
        /// `fileExists == false` is not enough evidence: the same false is returned when
        /// the enclosing directory is missing or momentarily unreachable (unmounted
        /// volume, revoked sandbox access, a root override pointing somewhere not yet
        /// created). Absence is only authoritative when the directory that would contain
        /// the database is itself present. Otherwise this returns nil — unknown — and the
        /// caller makes no claim, exactly like a failed enumeration.
        static func authoritativeAbsence(ofDatabaseAt url: URL,
                                         fileProbe: any FileProbing = DefaultFileProbe()) -> IdentitySnapshot? {
            guard !fileProbe.fileExists(atPath: url.path) else { return nil }
            let container = url.deletingLastPathComponent()
            guard fileProbe.directoryExists(atPath: container.path) else { return nil }
            return .authoritativeEmpty(storagePath: url.path)
        }
    }

    /// Authoritative live-path view for path-backed sources, parallel to
    /// `IdentitySnapshot`. `.notApplicable` is an ordinary file source with no live
    /// authority (existing behavior, never deletes); `.unknown` is an applicable
    /// source whose discovery/parse pass failed (may run, must never delete);
    /// `.authoritative` is an explicitly owned live set from a clean stable pass
    /// (empty allowed — deletes every previously-owned live path).
    enum LivePathAuthority: Equatable, Sendable {
        case notApplicable
        case unknown
        case authoritative(Set<String>)
    }

    /// Opaque per-session content revision for sources whose sessions share one storage URL.
    /// `updatedMillis` comes from the lightweight session row; `extent` catches
    /// same-timestamp message-count changes.
    struct ContentRevision: Equatable, Hashable, Sendable {
        let updatedMillis: Int64
        let extent: Int64
    }

    struct FileRef {
        let path: String
        let mtime: Int64
        let size: Int64
        /// Stable identity for sources where multiple sessions share one storage path.
        /// nil preserves the path-identified behavior used by ordinary transcript files.
        let sessionID: String?
        let contentRevision: ContentRevision?
        /// Directory-artifact manifest revision for sources whose logical session is a
        /// directory (see `SessionSourceDescriptor.artifactRevision`). nil preserves the
        /// path-identified behavior used by ordinary transcript files.
        let manifestRevision: String?
        /// Discovery owns metadata; ingestion never hydrates it on the UI executor.
        let metadata: Session?

        init(path: String,
             mtime: Int64,
             size: Int64,
             sessionID: String? = nil,
             contentRevision: ContentRevision? = nil,
             manifestRevision: String? = nil,
             metadata: Session? = nil) {
            self.path = path
            self.mtime = mtime
            self.size = size
            self.sessionID = sessionID
            self.contentRevision = contentRevision
            self.manifestRevision = manifestRevision
            self.metadata = metadata.map { SearchCoordinator.searchRow($0, path: path) }
        }

        var searchMtime: Int64 { contentRevision?.updatedMillis ?? mtime }
        var searchSize: Int64 { contentRevision?.extent ?? size }
        var activityTimestamp: TimeInterval {
            contentRevision.map { TimeInterval($0.updatedMillis) / 1_000.0 } ?? TimeInterval(mtime)
        }
    }

    struct Progress {
        let processed: Int
        let total: Int
        let skipped: Int
        let unchangedIncomplete: Int
        /// Anchors whose directory-artifact revision no longer matches the FileRef
        /// (successor selected, or resolution failed). Deterministic in input order.
        /// Stale anchors are counted in `skipped`, never in `processed`.
        let staleAnchorPaths: [String]

        init(processed: Int,
             total: Int,
             skipped: Int,
             unchangedIncomplete: Int = 0,
             staleAnchorPaths: [String] = []) {
            self.processed = processed
            self.total = total
            self.skipped = skipped
            self.unchangedIncomplete = unchangedIncomplete
            self.staleAnchorPaths = staleAnchorPaths
        }
    }

    /// Cheap per-source aggregate of an incoming `[FileRef]` list, used to detect
    /// "nothing changed since the last completed pass" without touching SQLite.
    /// Not a substitute for the real per-file mtime/size skip-gate below — just a
    /// fast early-out for the common steady-state kick where the caller's freshly
    /// re-stat'd file list is byte-for-byte identical to what it was last time.
    private struct IngestAggregate: Equatable {
        struct FileIdentity: Equatable {
            let path: String
            let mtime: Int64
            let size: Int64
            let sessionID: String?
            let contentRevision: ContentRevision?
            /// Participates so a sibling/successor manifest change cannot early-out as
            /// "identical aggregate" while the selected generation moved underneath it.
            let manifestRevision: String?
        }

        /// Preserve the caller's complete ordered input. In particular, a shared-DB
        /// identity can move from a live database to a pinned archive with the exact
        /// same revision and caller-supplied stat; its path is still lifecycle state.
        let files: [FileIdentity]
        /// nil is a failed provider read, while an empty/non-empty value is authoritative.
        /// That distinction must participate in the early-out just like the file refs.
        let identitySnapshot: IdentitySnapshot?
        /// Path-backed live authority. `.notApplicable` (ordinary sources without the
        /// capability) ignores the seam entirely; `.unknown` vs `.authoritative`
        /// (empty allowed) must bust the early-out exactly like the identity seam.
        let livePathAuthority: LivePathAuthority
        // Included so toggling the tool-IO preference between calls (same files,
        // same mtimes/sizes) busts the early-out and falls through to the real
        // per-file gate, which is what actually backfills the missing toolIO rows.
        let toolIOEnabled: Bool

        init(files: [FileRef],
             identitySnapshot: IdentitySnapshot?,
             livePathAuthority: LivePathAuthority,
             toolIOEnabled: Bool) {
            self.files = files.map { file in
                FileIdentity(path: file.path,
                             mtime: file.mtime,
                             size: file.size,
                             sessionID: file.sessionID,
                             contentRevision: file.contentRevision,
                             manifestRevision: file.manifestRevision)
            }
            self.identitySnapshot = identitySnapshot
            self.livePathAuthority = livePathAuthority
            self.toolIOEnabled = toolIOEnabled
        }
    }

    private struct CleanIngestState {
        let aggregate: IngestAggregate
        let dbGeneration: Int64
    }

    /// `session_meta` timestamps (`mtime`, `start_ts`, `end_ts`) are seconds-scaled.
    /// Identity-backed providers report their logical revision in milliseconds, so
    /// normalize only the value written to `session_meta.mtime`. The search and tool-I/O
    /// tables deliberately retain the millisecond revision used by the ingest skip gate.
    nonisolated static func normalizedMtime(_ value: Int64) -> Int64 {
        value >= 1_000_000_000_000 ? value / 1_000 : value
    }

    nonisolated static func contentRevision(for session: Session) -> ContentRevision {
        let updated = session.endTime ?? session.startTime ?? Date(timeIntervalSince1970: 0)
        return ContentRevision(updatedMillis: Int64((updated.timeIntervalSince1970 * 1_000.0).rounded()),
                               extent: Int64(session.storedMessageCount ?? session.eventCount))
    }

    /// Compare the provider's logical extent when it is available. A hydrated
    /// session without a stored count can only supply its expanded event count.
    nonisolated static func contentRevision(_ stored: ContentRevision, matches session: Session) -> Bool {
        let current = contentRevision(for: session)
        guard stored.updatedMillis == current.updatedMillis else { return false }
        if session.storedMessageCount != nil || session.events.isEmpty {
            return stored.extent == current.extent
        }
        return true
    }

    private let db: IndexDB
    private let claudeImageIndexCache: ImageBrowserIndexCache
    private let economicsIndexer: (@Sendable (Session) async -> Void)?

    /// The migration scan is complete only after its marker commits. Image Browser
    /// invalidations are a separate retry obligation, including after that marker.
    private var claudeRequestLogReindexDone = false
    private var claudeRequestLogPendingInvalidations = false

    /// Remembered aggregate from the last ingest pass that ran to completion (no
    /// throw, no cancellation) for each source. Only ever read/written from within
    /// `ingest`, which is safe since this is an actor. Cleared implicitly by simply
    /// never being set for a source that has never completed a clean pass, which is
    /// exactly the "never ingested / last pass was interrupted" case that must always
    /// fall through to the full check rather than early-out.
    private var lastCleanAggregateBySource: [String: CleanIngestState] = [:]

    private struct IncompleteJSONLState {
        let dbGeneration: Int64
        let revisionsByPath: [String: SearchSourceRevision.File]
    }
    private var incompleteJSONLBySource: [SessionSource: IncompleteJSONLState] = [:]
    /// The provider fingerprint can remain unchanged while a quiet or cooldown
    /// gate expires. Remember when retries are due, without asking the monitor
    /// to retry a pass that is still running.
    private enum RetryState {
        case running
        case pending(notBefore: Date?)
    }
    private var retryStateBySource: [SessionSource: RetryState] = [:]

    /// Test-only observability: incremented each time the aggregate early-out fires
    /// (i.e. `ingest` returned after the cheap generation check but before touching
    /// `fetchIndexedFiles`/`fetchSearchReadyPaths`/`sessionSearchUpdatedAt`/toolIO
    /// maps). Harmless in production — just a
    /// counter nobody else reads — but gives tests a way to prove the early-out path
    /// was actually taken rather than inferring it indirectly from `Progress` alone.
    private(set) var earlyOutHitCountForTesting = 0

    init(db: IndexDB,
         claudeImageIndexCache: ImageBrowserIndexCache = ImageBrowserIndexCache(),
         economicsIndexer: (@Sendable (Session) async -> Void)? = nil) {
        self.db = db
        self.claudeImageIndexCache = claudeImageIndexCache
        self.economicsIndexer = economicsIndexer
    }

    func requiresRetry(for source: SessionSource) -> Bool {
        if case .pending = retryStateBySource[source] { return true }
        return false
    }

    func retryIsDue(for source: SessionSource, now: Date = Date()) -> Bool {
        guard case .pending(let notBefore) = retryStateBySource[source] else { return false }
        return notBefore.map { now >= $0 } ?? true
    }

#if DEBUG
    func setRetryObligationForTesting(for source: SessionSource, notBefore: Date?) {
        retryStateBySource[source] = .pending(notBefore: notBefore)
    }
#endif

    /// Re-ingest cooldown tiers: a changed-but-quiet file is re-ingested at most
    /// this often. Big files cost a full parse to refresh a 48k-char sampled
    /// text — throttle hard; the deep-scan tier covers staleness in between.
    static func reingestCooldown(forFileSize size: Int64) -> TimeInterval {
        switch size {
        case ..<2_000_000:    return 0           // small: quiet gate alone suffices
        case ..<20_000_000:   return 15 * 60     // medium: 15 min
        default:              return 45 * 60     // large: 45 min
        }
    }

    /// Ingest one source's files. `files` comes from the caller's discovery
    /// (path+mtime+size). Returns final Progress. Cancellable between files.
    ///
    /// Caller contract (QoS): this actor does NOT downgrade its own priority — it
    /// inherits whatever priority the caller's `Task` runs at. Full parses here are
    /// exactly as expensive as the ones on the interactive refresh path (parseFileFull
    /// per file), so calling this from anything above `.utility` will contend with
    /// interactive work. Every caller MUST wrap this call in `Task(priority: .utility)`
    /// (or lower) — see `UnifiedSessionIndexer.kickSearchIngest(source:)` for the
    /// reference wiring. Do not call `ingest` directly from a `.userInitiated` or
    /// default-priority context.
    /// - Parameter quietSeconds: Re-ingest quiet-period gate (see `ingest` body comment
    ///   at the skip-check for the tradeoff this encodes). Callers should keep the
    ///   default unless a test needs a different window.
    /// - Parameter reingestCooldownOverride: Test-only override for the size-tiered
    ///   re-ingest cooldown (`reingestCooldown(forFileSize:)`). Production callers must
    ///   pass `nil` (the default) so real callers get the size-derived tiers; tests use
    ///   this to exercise the cooldown gate against tiny fixtures that would otherwise
    ///   always land in the zero-cooldown small-file tier.
    func ingest(source: SessionSource,
                files: [FileRef],
                toolIOEnabled: Bool,
                identitySnapshot: IdentitySnapshot? = nil,
                yieldNanoseconds: UInt64 = 40_000_000,
                toolIOOldBytesCap: Int64 = FeatureFlags.toolIOIndexOldBytesCap,
                quietSeconds: TimeInterval = 120,
                reingestCooldownOverride: TimeInterval? = nil,
                livePathAuthority: LivePathAuthority = .notApplicable) async throws -> Progress {
        let sourceRaw = source.rawValue
        let descriptor = source.descriptor
        // The coordinator admits one pass per source. Only an exit before the pass
        // determines its outcome (for example cancellation) needs an immediate retry.
        retryStateBySource[source] = .running
        defer {
            if case .running = retryStateBySource[source] {
                retryStateBySource[source] = .pending(notBefore: nil)
            }
        }
        var preflightRetryRequired = false

        // The scan marker and external image-cache invalidations have separate
        // lifetimes. Retry pending removals before the aggregate early-out even
        // when the migration marker has already committed in this actor.
        if source == .claude, !claudeRequestLogReindexDone || claudeRequestLogPendingInvalidations {
            do {
                try await ClaudeRequestLogReindexMigration.runIfNeeded(
                    db: db, imageIndexCache: claudeImageIndexCache)
                claudeRequestLogReindexDone = try await db.isMigrationApplied(
                    ClaudeRequestLogReindexMigration.migrationKey)
                let pending = try await db.pendingImageCacheInvalidations()
                claudeRequestLogPendingInvalidations = !pending.isEmpty
            } catch {
                // Non-fatal: the next Claude pass retries the failed cleanup.
                preflightRetryRequired = true
            }
            preflightRetryRequired = preflightRetryRequired
                || !claudeRequestLogReindexDone
                || claudeRequestLogPendingInvalidations
        }

        // Directory-artifact early-out guard: the remembered aggregate is keyed by the
        // caller's anchor (selected path + manifest revision). If the directory has
        // since selected a successor — or resolution now fails — the incoming anchor is
        // stale and must reach the per-file gate below (which reports it with zero
        // writes) rather than early-out as "unchanged". Ordinary files (nil
        // manifestRevision) skip this entirely.
        var artifactAnchorsCurrent = true
        for file in files {
            guard file.manifestRevision != nil else { continue }
            guard let resolveArtifact = descriptor.artifactRevision,
                  let current = resolveArtifact(URL(fileURLWithPath: file.path)),
                  Self.artifactAnchorMatches(file: file, revision: current) else {
                artifactAnchorsCurrent = false
                break
            }
        }

        // Cheap early-out, before any of the per-source SQLite map reads below: if the
        // caller's freshly re-stat'd file list is aggregate-identical to what it was on
        // the last pass that ran to completion for this source, there is nothing new to
        // ingest — every file would fall through the per-file skip-gate anyway, just
        // after paying for fetchIndexedFiles/fetchSearchReadyPaths/sessionSearchUpdatedAt
        // (+ toolIO variants). This is an optimization, not a correctness gate: a source
        // with no recorded clean pass (never ingested, or its last pass threw/was
        // cancelled) always falls through to the full check below.
        //
        // Safety valve: the quiet-period and re-ingest-cooldown gates below are
        // time-dependent (they compare `nowTS` against a stored timestamp), so a file
        // can flip from "gated" to "eligible" purely because wall-clock time passed,
        // with its FileRef (mtime/size) never changing. An aggregate match alone can't
        // see that. So the early-out additionally requires every incoming file to be
        // older than the widest possible gate window (quietSeconds and the largest
        // re-ingest cooldown tier) — i.e. no file could plausibly still be waiting out
        // a gate — before trusting "identical aggregate" to mean "nothing to do".
        let nowTS = Date().timeIntervalSince1970
        let widestGateWindow = max(quietSeconds, reingestCooldownOverride ?? Self.reingestCooldown(forFileSize: .max))
        let noFileInDangerZone = files.allSatisfy { nowTS - $0.activityTimestamp >= widestGateWindow }
        let incomingAggregate = IngestAggregate(files: files,
                                                identitySnapshot: identitySnapshot,
                                                livePathAuthority: livePathAuthority,
                                                toolIOEnabled: toolIOEnabled)
        // Rebuild Core Index advances this DB-backed token in the purge transaction.
        // A read failure disables the optimization for this pass; it is never treated
        // as a matching generation.
        let dbGenerationAtStart = try? await db.searchIngestGeneration(source: sourceRaw)
        let toolIOCutoffTS = Int64(Date().addingTimeInterval(-Double(FeatureFlags.toolIOIndexRecentDays) * 24 * 60 * 60).timeIntervalSince1970)
        // A failed readiness read must never certify this source clean.
        let requiredMigration = try await db.requiredSearchMigrations(
            source: sourceRaw, includeToolIO: toolIOEnabled, toolIOCutoff: toolIOCutoffTS)
        SearchResponsivenessMetrics.shared.record(.migrationCounts, counters: [.pendingMigrations: Int64(requiredMigration.sessionIDs.count)])
        if !preflightRetryRequired,
           requiredMigration.sessionIDs.isEmpty, noFileInDangerZone,
           artifactAnchorsCurrent,
           let lastClean = lastCleanAggregateBySource[sourceRaw],
           let dbGenerationAtStart,
           lastClean.dbGeneration == dbGenerationAtStart,
           lastClean.aggregate == incomingAggregate {
            earlyOutHitCountForTesting += 1
            retryStateBySource[source] = nil
            return Progress(processed: 0, total: files.count, skipped: files.count)
        }

        // `fetchSearchReadyPaths`/`fetchToolIOReadyPaths` only tell us the path's row is
        // format-current relative to whatever mtime/size the DB already has on file — they
        // don't compare against the caller's freshly-stat'd FileRef. Pair them with
        // `fetchIndexedFiles` (the actual stored mtime/size) so a changed file (same path,
        // new mtime) is correctly treated as not-ready rather than blindly skipped.
        var indexedByPath: [String: IndexedFileRow] = [:]
        do {
            let rows = (try? await db.fetchIndexedFiles(for: sourceRaw)) ?? []
            indexedByPath.reserveCapacity(rows.count)
            for row in rows { indexedByPath[row.path] = row }
        }
        let searchReadyPaths = (try? await db.fetchSearchReadyPaths(for: sourceRaw)) ?? []
        let usesSessionIdentity = descriptor.parseFullByIdentity != nil
            && descriptor.searchUsesIdentityAtURL != nil
        let searchIdentityStatesBySessionID = usesSessionIdentity
            ? ((try? await db.sessionSearchIdentityStatesByID(for: sourceRaw)) ?? [:])
            : [:]
        let toolIOReadyPaths = toolIOEnabled
            ? ((try? await db.fetchToolIOReadyPaths(for: sourceRaw)) ?? [])
            : []
        let toolIOIdentityStatesBySessionID = toolIOEnabled && usesSessionIdentity
            ? ((try? await db.sessionToolIOIdentityStatesByID(for: sourceRaw)) ?? [:])
            : [:]
        // Persistent re-ingest cooldown source of truth: `session_search.updated_at`,
        // keyed by path. Replaces the old in-memory `lastReingestAt` map (which forgot
        // on every relaunch, so the first kick after a restart re-parsed every changed
        // big file regardless of how recently it had actually been re-ingested). A path
        // absent from this map has no `session_search` row yet — same never-ingested
        // exemption as before, just backed by the DB instead of process memory.
        let updatedAtByPath = (try? await db.sessionSearchUpdatedAt(for: sourceRaw)) ?? [:]
        let updatedAtBySessionID = usesSessionIdentity
            ? ((try? await db.sessionSearchUpdatedAtByID(for: sourceRaw)) ?? [:])
            : [:]

        // refTS (COALESCE(end_ts, mtime)) per path, fetched once per ingest call — mirrors
        // the deleted `AnalyticsIndexer.indexFileIfNeeded`'s per-file `sessionRefTSForPath`
        // read (git show 31f6a619^), but batched. Used at the skip-gate below to tell
        // whether a file is inside or outside the toolIO recency window WITHOUT re-parsing
        // it: `ingestFile` never writes a `session_tool_io` row for a file outside the
        // window (see its `refTS >= toolIOCutoffTS` guard), so the gate must not demand one
        // for such a file either — otherwise it can never be skipped again.
        let refTSByPath = toolIOEnabled ? ((try? await db.sessionRefTSByPath(for: sourceRaw)) ?? [:]) : [:]
        let refTSBySessionID = toolIOEnabled && usesSessionIdentity
            ? ((try? await db.sessionRefTSByID(for: sourceRaw)) ?? [:])
            : [:]

        var processed = 0
        var skipped = 0
        var unchangedIncomplete = 0
        var hadIngestFailure = false
        var hadRetryableFailure = preflightRetryRequired
        var retryImmediately = preflightRetryRequired
        var earliestRetryDate: Date?
        func markRetryRequired(notBefore: Date? = nil) {
            hadRetryableFailure = true
            guard let notBefore, !retryImmediately else {
                retryImmediately = true
                earliestRetryDate = nil
                return
            }
            earliestRetryDate = min(earliestRetryDate ?? notBefore, notBefore)
        }
        let rememberedIncomplete = incompleteJSONLBySource[source]
        var incompleteRevisions: [String: SearchSourceRevision.File] = [:]
        /// Deterministic (input-order) stale directory-artifact anchors seen this pass.
        var staleAnchorPaths: [String] = []
        /// Standardized selected paths committed by revision-aware ingests this pass.
        var ingestedArtifactAnchors: Set<String> = []
        let total = files.count

        for (idx, file) in files.enumerated() {
            try Task.checkCancellation()

            // Directory-artifact freshness gate, before the skip/quiet/cooldown gates
            // below: those gates compare the anchor's own mtime/size and would report a
            // superseded anchor as current. Resolve the live revision and require the
            // anchor (selected path + manifest revision) to still match. A stale anchor
            // is a distinct nonfatal outcome: zero writes, and it poisons the clean
            // aggregate (via `hadIngestFailure`) so the refreshed anchor retries.
            if file.manifestRevision != nil {
                guard let resolveArtifact = descriptor.artifactRevision,
                      let current = resolveArtifact(URL(fileURLWithPath: file.path)),
                      Self.artifactAnchorMatches(file: file, revision: current) else {
                    staleAnchorPaths.append(file.path)
                    skipped += 1
                    hadIngestFailure = true
                    markRetryRequired()
                    if idx < files.count - 1 {
                        try? await Task.sleep(nanoseconds: yieldNanoseconds)
                    }
                    continue
                }
            }

            let pathIsCurrent = indexedByPath[file.path].map { $0.mtime == file.mtime && $0.size == file.size } ?? false
            let identityIsCurrent = file.sessionID.flatMap { id in
                file.contentRevision.map {
                    searchIdentityStatesBySessionID[id]?.storagePath == file.path
                        && searchIdentityStatesBySessionID[id]?.revision == $0
                }
            }
            let isCurrent = identityIsCurrent ?? pathIsCurrent
            let searchIsReady = identityIsCurrent ?? searchReadyPaths.contains(file.path)
            // Database-backed sessions share one path. A migration for one
            // identity must not force that identity's current siblings to rescan.
            let needsMigration = file.sessionID.map { requiredMigration.sessionIDs.contains($0) }
                ?? requiredMigration.paths.contains(file.path)
            if !needsMigration, isCurrent, searchIsReady {
                // toolIO readiness is only a requirement for files that would actually
                // receive a toolIO row. A file whose refTS is older than the toolIO
                // recency window (`toolIOCutoffTS`) never gets one — `ingestFile` skips
                // writing `session_tool_io` for it by design (see its own `refTS >=
                // toolIOCutoffTS` guard) — so demanding `toolIOReadyPaths.contains` for
                // such a file makes it permanently un-skippable. Fall back to `file.mtime`
                // when the path has no `session_meta` row yet (refTSByPath lookup miss);
                // `isCurrent`/`searchReadyPaths` already guarantee a row exists in that
                // case in practice, but the fallback keeps this branch safe regardless.
                let refTS = file.sessionID.flatMap { refTSBySessionID[$0] }
                    ?? refTSByPath[file.path]
                    ?? file.mtime
                let outsideToolIOWindow = refTS < toolIOCutoffTS
                let toolIOIsReady = file.sessionID.flatMap { id in
                    file.contentRevision.map {
                        toolIOIdentityStatesBySessionID[id]?.storagePath == file.path
                            && toolIOIdentityStatesBySessionID[id]?.revision == $0
                    }
                } ?? toolIOReadyPaths.contains(file.path)
                if !toolIOEnabled || toolIOIsReady || outsideToolIOWindow {
                    skipped += 1
                    continue
                }
            }

            // Quiet-period gate: actively-appending session files (an agent still
            // running) get restat'd as "changed" on essentially every refresh cycle,
            // which — pre-gate — meant a hot 100MB+ transcript got fully re-parsed
            // (parseFileFull) and its search text rebuilt on every single kick, for as
            // long as the session stayed open. That's the CPU burn this gate exists to
            // stop. We only apply it to RE-ingest: a file that already has a
            // current-or-stale row in `searchReadyPaths`/`indexedByPath` (i.e. it has
            // been ingested at least once before). A file with NO existing row — first
            // time we've ever seen this path, e.g. a fresh backfill — is exempt and
            // ingests immediately regardless of how recently it was written, so initial
            // indexing is never delayed.
            //
            // Tradeoff: content appended to an in-progress session reaches the FTS
            // index within ~quietSeconds of the session going quiet (plus the size-tiered
            // re-ingest cooldown below), not instantly. Freshness during that gap is NOT
            // provided by the opt-in `.toolOutputsOnly` deep-scan tier (an earlier comment
            // claimed it was — that was wrong; deep scan is off by default and only reads
            // tool output). Instead, the SEARCH path covers the gap: `indexedSessionIDsCurrent`
            // compares each `session_search` row's stored mtime/size against the file's current
            // values, so a changed-but-not-yet-reingested session is treated as unindexed and
            // the legacy full-scan (SearchCoordinator.shouldIncludeUnindexedCandidate, which
            // bypasses the size gate for such stale rows) reads it directly and returns fresh
            // results until this service catches up.
            let hasExistingRow = file.sessionID.map {
                searchIdentityStatesBySessionID[$0]?.storagePath == file.path
                    && updatedAtBySessionID[$0] != nil
            }
                ?? (indexedByPath[file.path] != nil || searchReadyPaths.contains(file.path))
            if hasExistingRow, !needsMigration {
                // Clamp to zero: a future mtime (clock skew, or a test/fixture that
                // deliberately sets mtime slightly ahead of "now") is "as hot as it
                // gets", not exempt from the gate via a spuriously-negative age.
                let age = max(0, nowTS - file.activityTimestamp)
                if age < quietSeconds {
                    hadIngestFailure = true
                    markRetryRequired(notBefore: Date(
                        timeIntervalSince1970: file.activityTimestamp + quietSeconds
                    ))
                    skipped += 1
                    if idx < files.count - 1 {
                        try? await Task.sleep(nanoseconds: yieldNanoseconds)
                    }
                    continue
                }

                // Size-aware re-ingest cooldown: a file that has already cleared the
                // quiet gate (i.e. it looks stable right now) can still be a
                // multi-hundred-MB session that changes all day, crossing quiet->changed
                // repeatedly. Each crossing costs a full parseFileFull + a 48k-char
                // sampled-text rebuild — throttle those refreshes independently of
                // quietSeconds, scaled by file size. Persisted in `session_search.updated_at`
                // (via `updatedAtByPath`, read once above) rather than in-memory, so the
                // cooldown survives app relaunch: same never-ingested exemption as the quiet
                // gate — a path with no row (nil lookup) always proceeds.
                let cooldown = reingestCooldownOverride ?? Self.reingestCooldown(forFileSize: file.size)
                let lastTS = file.sessionID.flatMap { updatedAtBySessionID[$0] }
                    ?? updatedAtByPath[file.path]
                if cooldown > 0, let lastTS, nowTS - Double(lastTS) < cooldown {
                    hadIngestFailure = true
                    markRetryRequired(notBefore: Date(
                        timeIntervalSince1970: Double(lastTS) + cooldown
                    ))
                    skipped += 1
                    if idx < files.count - 1 {
                        try? await Task.sleep(nanoseconds: yieldNanoseconds)
                    }
                    continue
                }
            }

            if let rememberedIncomplete,
               rememberedIncomplete.dbGeneration == dbGenerationAtStart,
               let previous = rememberedIncomplete.revisionsByPath[file.path] {
                let logicalURL = URL(fileURLWithPath: file.path).standardizedFileURL
                let storageURL = source == .codex
                    ? (CodexRolloutStorage.storageURL(for: logicalURL) ?? logicalURL)
                    : logicalURL
                if storageURL.resolvingSymlinksInPath().path == previous.path,
                   SessionFileStat.precise(from: storageURL) == previous.stat {
                    incompleteRevisions[file.path] = previous
                    unchangedIncomplete += 1
                    skipped += 1
                    hadIngestFailure = true
                    continue
                }
            }

            let didIngest = await ingestFile(file, source: source, sourceRaw: sourceRaw,
                                              toolIOEnabled: toolIOEnabled, toolIOCutoffTS: toolIOCutoffTS)
            switch didIngest {
            case .ingested(let selectedPath):
                processed += 1
                if file.manifestRevision != nil {
                    ingestedArtifactAnchors.insert(Self.standardizedPath(selectedPath))
                }
            case .parseFailed:
                skipped += 1
                hadIngestFailure = true
                markRetryRequired()
            case .incompleteJSONL(let revision):
                incompleteRevisions[file.path] = revision
                skipped += 1
                hadIngestFailure = true
            case .staleAnchor:
                staleAnchorPaths.append(file.path)
                skipped += 1
                hadIngestFailure = true
                markRetryRequired()
            }

            if idx < files.count - 1 {
                try Task.checkCancellation()
                try? await Task.sleep(nanoseconds: yieldNanoseconds)
            }
        }

        // Directory-artifact supersession cleanup: committing a new selected generation
        // leaves the superseded anchor's `files` row orphaned (same logical session, new
        // physical path; `session_meta`/`session_search` were already re-keyed by the
        // upserts above). Delete exactly those stored rows that resolve to a
        // just-committed anchor without being that anchor. Runs only when this pass
        // committed at least one revision-aware ingest, so a purely stale pass still
        // performs zero writes. Fail-closed: unresolvable stored paths are kept —
        // ordinary missing-file cleanup owns them. `deleteSessionsForPaths` is safe here
        // because each deleted path's `session_meta` row already points at the new
        // anchor, so its meta-joined arms match nothing and only the orphaned `files`
        // row goes away.
        if !ingestedArtifactAnchors.isEmpty, let resolveArtifact = descriptor.artifactRevision {
            do {
                var superseded: [String] = []
                for storedPath in indexedByPath.keys {
                    guard !ingestedArtifactAnchors.contains(Self.standardizedPath(storedPath)) else { continue }
                    guard let current = resolveArtifact(URL(fileURLWithPath: storedPath)),
                          ingestedArtifactAnchors.contains(Self.standardizedPath(current.selectedURL.path)) else { continue }
                    superseded.append(storedPath)
                }
                if !superseded.isEmpty {
                    _ = try await db.deleteSessionsForPaths(source: sourceRaw, paths: superseded)
                }
            } catch {
                hadIngestFailure = true
                markRetryRequired()
            }
        }

        // Retention housekeeping: mirrors the deleted `AnalyticsIndexer.refreshDelta`/
        // `indexAll` prune calls (git show 31f6a619) — run once per completed ingest
        // pass, not per file, and only when tool-IO indexing is on. `pruneOldToolIO`
        // itself is a cheap no-op when the corpus is already under cap, so calling it
        // unconditionally here (rather than only on `processed > 0`) is fine and also
        // catches drift caused by the passage of time alone (the recent-days window
        // sliding past previously-recent rows even with no new files).
        if toolIOEnabled {
            let _span = Perf.begin("searchIngestPrune", thresholdMs: 200, "source=\(sourceRaw)")
            defer { Perf.end(_span) }
            try? await db.pruneOldToolIO(cutoffTS: toolIOCutoffTS, oldBytesCap: toolIOOldBytesCap)
        }

        // A shared database can lose every session while its storage path remains. Reconcile
        // identities per explicitly owned path: current identity FileRefs cover both live and
        // pinned archive databases, while the provider snapshot keeps its configured live path
        // authoritative even when empty. Previously owned paths are loaded from index_state so
        // a root override or unpinned archive is retired on the next authoritative pass. Never use
        // arbitrary paths from session_meta/files as ownership evidence.
        if usesSessionIdentity {
            if let identitySnapshot {
                do {
                    var currentIDsByPath: [String: Set<String>] = [:]
                    for file in files {
                        if let sessionID = file.sessionID {
                            currentIDsByPath[file.path, default: []].insert(sessionID)
                        }
                    }
                    for path in identitySnapshot.storagePaths {
                        currentIDsByPath[path, default: []].formUnion(identitySnapshot.sessionIDs)
                    }
                    try await db.reconcileSearchIdentityStorage(
                        source: sourceRaw,
                        currentIDsByPath: currentIDsByPath
                    )
                } catch {
                    hadIngestFailure = true
                    markRetryRequired()
                }
            } else {
                // A failed provider-live read cannot authorize deletion or retirement.
                // Current identity FileRefs (notably pinned archives) are still trustworthy
                // path ownership, so persist those additions for a later authoritative pass.
                let currentPaths = Set(files.compactMap { file in
                    file.sessionID == nil ? nil : file.path
                })
                do {
                    try await db.preserveSearchIdentityStoragePaths(
                        source: sourceRaw,
                        additionalPaths: currentPaths
                    )
                } catch {
                    hadIngestFailure = true
                    markRetryRequired()
                }
                // Keep retrying after a provider read failure. Remembering this aggregate
                // as clean would strand the persisted corpus indefinitely.
                hadIngestFailure = true
                markRetryRequired()
            }
        }

        // Path-backed live authority: persists only the explicitly authoritative live
        // path set for this source in index_state, analogous to identity storage
        // ownership. On an authoritative pass, stale previously-owned live paths are
        // deleted via the existing transactional `deleteSessionsForPaths` path. Never
        // infer ownership from arbitrary files/session_meta rows: archive FileRefs
        // are ingested as ordinary files above but are never members of the
        // authoritative live set, so an archive row whose current meta path is an
        // archive path survives removal of its old live path (the meta-joined
        // deletes match nothing; only the orphaned live `files` row goes away).
        // On unknown authority, preserve state and delete nothing. A failed/stale
        // pass (any parse failure or stale anchor) also preserves and deletes
        // nothing, keeping the directory-artifact zero-write contract: cleanup waits
        // for a fully clean pass. Identity-backed behavior is unchanged.
        switch livePathAuthority {
        case .notApplicable:
            break
        case .unknown:
            // An unknown provider-live read cannot authorize deletion or retirement.
            // Keep retrying: remembering this aggregate as clean would strand the
            // persisted corpus indefinitely.
            hadIngestFailure = true
            markRetryRequired()
        case .authoritative(let livePaths):
            if hadIngestFailure {
                break
            }
            do {
                try await db.reconcileSearchLivePaths(
                    source: sourceRaw,
                    currentPaths: livePaths
                )
            } catch {
                hadIngestFailure = true
                markRetryRequired()
            }
        }

        // Reaching here means the pass ran to completion (no throw/cancellation
        // propagated out of the loop above) — safe to remember this source's
        // aggregate as the early-out baseline for the next kick.
        let dbGenerationAtEnd = try? await db.searchIngestGeneration(source: sourceRaw)
        let currentGeneration = dbGenerationAtEnd == dbGenerationAtStart ? dbGenerationAtEnd : nil
        if let currentGeneration, !incompleteRevisions.isEmpty {
            incompleteJSONLBySource[source] = .init(dbGeneration: currentGeneration,
                                                  revisionsByPath: incompleteRevisions)
        } else {
            incompleteJSONLBySource[source] = nil
        }
        if !hadIngestFailure, let currentGeneration {
            lastCleanAggregateBySource[sourceRaw] = CleanIngestState(
                aggregate: incomingAggregate,
                dbGeneration: currentGeneration
            )
        } else {
            lastCleanAggregateBySource[sourceRaw] = nil
        }
        if hadRetryableFailure {
            retryStateBySource[source] = .pending(
                notBefore: retryImmediately ? nil : earliestRetryDate
            )
        } else {
            retryStateBySource[source] = nil
        }

        return Progress(processed: processed, total: total, skipped: skipped,
                          unchangedIncomplete: unchangedIncomplete,
                          staleAnchorPaths: staleAnchorPaths)
    }

    // MARK: - Per-file ingest

    /// Outcome of one file's ingest attempt. A stale directory-artifact anchor stays
    /// distinct from a parse failure: both skip, but only staleness reports an anchor
    /// — and neither is ever remembered as a clean aggregate.
    private enum IngestFileOutcome {
        case ingested(selectedPath: String)
        case parseFailed
        case incompleteJSONL(SearchSourceRevision.File)
        case staleAnchor
    }

    /// Directory-artifact anchor comparison: the FileRef's selected path and manifest
    /// revision must both match the live resolution. Any resolver failure is a
    /// mismatch — never authorization to write.
    private static func artifactAnchorMatches(file: FileRef, revision: SessionArtifactRevision) -> Bool {
        guard file.manifestRevision == revision.manifestRevision else { return false }
        return standardizedPath(file.path) == standardizedPath(revision.selectedURL.path)
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Projects one source through the bounded ingestion lane and commits metadata
    /// plus sampled text atomically. Production metadata comes from discovery; no full
    /// event array crosses the worker boundary. `.ingested` carries the written session path; `.parseFailed`
    /// and `.staleAnchor` both count as skipped rather than processed.
    private func ingestFile(_ file: FileRef,
                             source: SessionSource,
                             sourceRaw: String,
                             toolIOEnabled: Bool,
                             toolIOCutoffTS: Int64) async -> IngestFileOutcome {
        let url = URL(fileURLWithPath: file.path)
        let _span = Perf.begin("searchIngestFile", thresholdMs: 200, "path=\(url.lastPathComponent)")
        defer { Perf.end(_span) }

        guard await SearchScanAdmission.shared.acquire(.ingestion) else { return .parseFailed }
        let worker = Task.detached(priority: .utility) { () -> (Session, String, String, SearchScanSummary)? in
            var metadata = file.metadata
            if metadata == nil, let id = file.sessionID {
                metadata = Session(id: id, source: source, startTime: nil, endTime: nil, model: nil,
                                   filePath: file.path, eventCount: 0, events: [])
            }
            // Compatibility for path-only callers: a frozen, preflighted small source may
            // supply metadata. Production always passes discovery's lightweight row.
            if metadata == nil {
                let seed = Session(id: "", source: source, startTime: nil, endTime: nil, model: nil,
                                   filePath: file.path, eventCount: 0, events: [])
                var proof = SearchScanSummary()
                do {
                    try SearchSourceScanner.scanBoundedFiles(session: seed, summary: &proof,
                        metadata: {
                            let stableID = (source == .codex || source == .claude)
                                ? SHA256.hash(data: Data(file.path.utf8)).map { String(format: "%02x", $0) }.joined() : $0.id
                            metadata = SearchCoordinator.searchRow($0, path: file.path, parsedMetadata: true, id: stableID)
                        }, consume: { _ in })
                } catch { return nil }
            }
            guard let session = metadata else { return nil }
            var sample = SessionSearchTextBuilder.StreamSample()
            let summary = SearchSourceScanner.scanSegments(session: session, stopAtIncomplete: true) { segment in
                sample.consume(segment)
            }
            guard !Task.isCancelled else { return nil }
            return (session, sample.ordinary, sample.toolIO, summary)
        }
        let projection = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        await SearchScanAdmission.shared.release(.ingestion)
        guard let (session, searchText, sampledToolIO, scanSummary) = projection, !Task.isCancelled else { return .parseFailed }
        guard scanSummary.complete else {
            // A bounded single-file scan can prove its input was unchanged even
            // though it could not index it. Changed or unreadable inputs retry.
            if source == .codex || source == .claude,
               scanSummary.reasons.isSubset(of: [.malformedRecord, .omittedRecord, .resourceLimit]),
               let revision = scanSummary.revision?.files.first {
                return .incompleteJSONL(revision)
            }
            return .parseFailed
        }

        // Post-parse anchor revalidation: the parse above is arbitrarily expensive, and
        // a successor generation may have been selected while it ran. Resolve again and
        // require the same exact anchor BEFORE any db.begin/upsert/write below.
        if file.manifestRevision != nil {
            guard let resolveArtifact = source.descriptor.artifactRevision,
                  let current = resolveArtifact(url),
                  Self.artifactAnchorMatches(file: file, revision: current) else {
                return .staleAnchor
            }
        }

        let start = scanSummary.firstTimestamp ?? session.startTime ?? Date(timeIntervalSince1970: TimeInterval(file.mtime))
        let end = scanSummary.lastTimestamp ?? session.endTime ?? Date(timeIntervalSince1970: TimeInterval(file.mtime))
        let refTS = Int64(end.timeIntervalSince1970)
        let messages = scanSummary.messages
        let commands = scanSummary.commands

        let meta = SessionMetaRow(
            sessionID: session.id,
            source: sourceRaw,
            path: session.filePath,
            // For shared SQLite storage, analytics freshness must follow the logical
            // session revision rather than the database file stat (which can remain
            // unchanged while writes live in the WAL). Ordinary files still resolve
            // these accessors to their physical mtime/size. Normalize only the
            // session_meta write; session_search/session_tool_io keep the original
            // identity revision so their skip-gate comparisons remain stable.
            mtime: Self.normalizedMtime(file.searchMtime),
            size: file.searchSize,
            startTS: Int64(start.timeIntervalSince1970),
            endTS: Int64(end.timeIntervalSince1970),
            model: session.model,
            cwd: session.cwd,
            repo: session.repoName,
            title: session.title,
            codexInternalSessionID: session.codexInternalSessionIDHint ?? session.codexInternalSessionID,
            isHousekeeping: session.isHousekeeping,
            messages: messages,
            commands: commands,
            parentSessionID: session.parentSessionID,
            subagentType: session.subagentType,
            customTitle: session.customTitle,
            // Provenance was omitted here, so every field below defaulted to nil
            // -- and `upsertSessionMeta` assigns the codex_* columns
            // unconditionally, so each search ingest WIPED the surface and
            // originator the indexer had written. That is why a Codex row shows
            // its real pill only after a full parse: the list hydrates from a
            // session_meta whose provenance was erased. Nothing extra is read to
            // fix it -- `parseFileFull` above already produced all of it.
            codexOriginator: session.codexOriginator,
            codexSource: session.codexSource,
            codexSurface: session.codexSurface?.rawValue,
            originator: session.originator,
            originSource: session.originSource,
            surface: session.surface?.rawValue,
            // The OpenClaw full load computes this proof from the same read
            // snapshot; omitting it would clear the column on every ingest.
            openClawPreviewDigest: session.sourcePreviewDigest
        )

        let toolIOText: String? = {
            guard toolIOEnabled else { return nil }
            guard refTS >= toolIOCutoffTS else { return nil }
            return sampledToolIO
        }()

        do {
            try await db.commitSearchIngest(SearchIngestDBWrite(
                path: session.filePath,
                fileMtime: file.mtime,
                fileSize: file.size,
                source: sourceRaw,
                meta: meta,
                searchMtime: file.searchMtime,
                searchSize: file.searchSize,
                searchText: searchText,
                toolIO: toolIOText.map {
                    SearchIngestDBWrite.ToolIO(referenceTimestamp: refTS, text: $0)
                }
            ))
            // Search ingest already established the authoritative session revision.
            // Populate compact Economics evidence now so opening Analytics does not
            // have to discover and reread every historical transcript. This is
            // intentionally outside the search transaction: telemetry failure must
            // not roll back a valid search row, and Economics can repair the miss.
            if let economicsIndexer {
                await economicsIndexer(session)
            }
            return .ingested(selectedPath: session.filePath)
        } catch {
            return .parseFailed
        }
    }


}

/// Pure per-source single-flight + coalesce state machine for search-ingest triggers.
///
/// Mirrors the in-flight/pending idiom of `UnifiedSessionIndexer.ProviderRefreshCoordinator`
/// (same file, `request`/`finish` shape) but drops the coalesce-window delay: an ingest
/// request for a source that is not currently running starts immediately; a request that
/// arrives while that source's ingest is in flight is coalesced into a single pending
/// re-run (not queued per-request — a burst of N requests during one ingest still yields
/// exactly one follow-up run once the in-flight run finishes).
///
/// Deliberately free of `IndexDB`/`SearchIngestService`/actor isolation so the state
/// transitions can be unit-tested in isolation from the database and file I/O.
struct SearchIngestCoordinator {
    enum RequestDecision: Equatable {
        /// No ingest is running for this source: caller should start one now.
        case startNow
        /// An ingest is already running for this source: caller should do nothing:
        /// the in-flight run's `finish()` will report a follow-up is needed.
        case coalesced
        /// A retry found a reserved or active pass. Its result owns the next retry.
        case alreadyInFlight
    }

    private struct State {
        var inFlight: Bool = false
        var pending: Bool = false
    }

    private var states: [SessionSource: State] = [:]

    init() {}

    /// Call when a source's refresh completes and search-ingest should run for it.
    mutating func request(source: SessionSource, onlyIfIdle: Bool = false) -> RequestDecision {
        var state = states[source] ?? State()
        if state.inFlight {
            if onlyIfIdle { return .alreadyInFlight }
            state.pending = true
            states[source] = state
            return .coalesced
        }
        state.inFlight = true
        state.pending = false
        states[source] = state
        return .startNow
    }

    /// Call when an in-flight ingest pass for `source` finishes. Returns `true` if a
    /// request coalesced while it was running, meaning the same tracked task should
    /// immediately perform exactly one follow-up pass. `inFlight` stays true across
    /// that hand-off so another kick cannot start an overlapping task in the gap.
    mutating func finish(source: SessionSource) -> Bool {
        var state = states[source] ?? State()
        let shouldRunAgain = state.pending
        state.inFlight = shouldRunAgain
        state.pending = false
        states[source] = state
        return shouldRunAgain
    }

    mutating func cancelAll() {
        states.removeAll()
    }

    /// True if `source` currently has an ingest running (test/debug convenience).
    func isInFlight(source: SessionSource) -> Bool {
        states[source]?.inFlight ?? false
    }
}

/// Actor wrapper giving `SearchIngestCoordinator`'s pure state machine safe concurrent
/// access from any caller context (mirrors how `UnifiedSessionIndexer.ProviderRefreshCoordinator`
/// is itself an actor). The state-transition logic lives in the wrapped struct so it can be
/// unit-tested without actor isolation getting in the way.
actor SearchIngestCoordinatorBox {
    private var coordinator = SearchIngestCoordinator()
    private var tasksBySource: [SessionSource: Task<Void, Never>] = [:]
    private var acceptsRequests = true

    func finish(source: SessionSource) -> Bool {
        let shouldRunAgain = coordinator.finish(source: source)
        if !shouldRunAgain {
            tasksBySource[source] = nil
        }
        return shouldRunAgain
    }

    /// Makes the single-flight decision and, only for `.startNow`, creates and records the
    /// ingest task in one actor-isolated step. A coalesced kick therefore cannot replace
    /// the handle of the task that is actually ingesting. Creation and storage have no
    /// suspension point between them, so a later `cancelAll()` always sees that task.
    ///
    /// `nil` means teardown won the race with a caller-side request task. Once teardown
    /// starts this box never accepts another ingest, preventing a request that was queued
    /// just before owner deinitialization from installing work after `cancelAll()`.
    @discardableResult
    func requestTracked(source: SessionSource,
                        onlyIfIdle: Bool = false,
                        _ operation: @escaping @Sendable () async -> Void) -> SearchIngestCoordinator.RequestDecision? {
        guard acceptsRequests else { return nil }
        let decision = coordinator.request(source: source, onlyIfIdle: onlyIfIdle)
        guard decision == .startNow else { return decision }
        let task = Task.detached(priority: .utility) {
            await operation()
        }
        tasksBySource[source] = task
        return decision
    }

    /// Cancels every in-flight (and any not-yet-started coalesced) ingest task. Call from
    /// the owning indexer's `deinit` / app-quit path for DB/process-teardown safety.
    func cancelAll() {
        acceptsRequests = false
        for task in tasksBySource.values { task.cancel() }
        tasksBySource.removeAll()
        coordinator.cancelAll()
    }
}
