import XCTest
@testable import AgentSessions

private final class SearchIngestLifecycleTestOwner {
    let coordinator: SearchIngestCoordinatorBox
    private let onDeinit: () -> Void

    init(coordinator: SearchIngestCoordinatorBox, onDeinit: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onDeinit = onDeinit
    }

    func kick(source: SessionSource,
              operation: @escaping @Sendable () async -> Void) -> Task<SearchIngestCoordinator.RequestDecision?, Never> {
        let coordinator = coordinator
        return Task {
            await coordinator.requestTracked(source: source, operation)
        }
    }

    deinit {
        onDeinit()
        let coordinator = coordinator
        Task { await coordinator.cancelAll() }
    }
}

private actor SearchIngestEconomicsRecorder {
    private(set) var sessionIDs: [String] = []

    func record(_ sessionID: String) {
        sessionIDs.append(sessionID)
    }
}

/// Hosts all W2 (search-ingest) tests.
final class SearchIngestTests: XCTestCase {

    private func makeMetaRow(sessionID: String, source: String, path: String, mtime: Int64) -> SessionMetaRow {
        SessionMetaRow(
            sessionID: sessionID,
            source: source,
            path: path,
            mtime: mtime,
            size: 10,
            startTS: 1,
            endTS: 2,
            model: nil,
            cwd: nil,
            repo: nil,
            title: nil,
            codexInternalSessionID: nil,
            isHousekeeping: false,
            messages: 1,
            commands: 0,
            parentSessionID: nil,
            subagentType: nil,
            customTitle: nil
        )
    }

    private func makeAtomicWrite(index: Int) -> SearchIngestDBWrite {
        let id = "atomic-\(index)"
        let path = "/tmp/\(id).jsonl"
        return SearchIngestDBWrite(
            path: path,
            fileMtime: Int64(index + 1),
            fileSize: 10,
            source: "codex",
            meta: makeMetaRow(
                sessionID: id,
                source: "codex",
                path: path,
                mtime: Int64(index + 1)
            ),
            searchMtime: Int64(index + 1),
            searchSize: 10,
            searchText: "atomicneedle\(index)",
            toolIO: index.isMultiple(of: 2)
                ? .init(referenceTimestamp: Int64(index + 1), text: "toolneedle\(index)")
                : nil
        )
    }

    func testConcurrentSearchTransactionsCommitAsOwnedActorOperations() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                let write = makeAtomicWrite(index: index)
                group.addTask {
                    try await db.commitSearchIngest(write)
                }
            }
            try await group.waitForAll()
        }

        let ids = try await db.indexedSessionIDs(sources: ["codex"])
        XCTAssertEqual(Set(ids), Set((0..<24).map { "atomic-\($0)" }))
        for index in 0..<24 {
            let matches = try await db.searchSessionIDsFTS(
                sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
                dateFrom: nil, dateTo: nil, query: "atomicneedle\(index)",
                includeSystemProbes: true, limit: 2
            )
            XCTAssertEqual(matches, ["atomic-\(index)"])
        }
    }

    func testFailedAtomicSearchWriteRollsBackOnlyItsOwnRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        try await db.exec(
            """
            CREATE TRIGGER fail_injected_search
            BEFORE INSERT ON session_search
            WHEN NEW.session_id = 'atomic-fail'
            BEGIN
              SELECT RAISE(ABORT, 'injected search failure');
            END;
            """
        )

        let successWrite = makeAtomicWrite(index: 100)
        let failedPath = "/tmp/atomic-fail.jsonl"
        let failedWrite = SearchIngestDBWrite(
            path: failedPath,
            fileMtime: 1,
            fileSize: 10,
            source: "codex",
            meta: makeMetaRow(
                sessionID: "atomic-fail",
                source: "codex",
                path: failedPath,
                mtime: 1
            ),
            searchMtime: 1,
            searchSize: 10,
            searchText: "must rollback",
            toolIO: nil
        )
        let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            group.addTask {
                do {
                    try await db.commitSearchIngest(successWrite)
                    return true
                } catch {
                    return false
                }
            }
            group.addTask {
                do {
                    try await db.commitSearchIngest(failedWrite)
                    return true
                } catch {
                    return false
                }
            }
            var values: [Bool] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(results.filter { $0 }.count, 1)

        let ids = Set(try await db.indexedSessionIDs(sources: ["codex"]))
        XCTAssertTrue(ids.contains("atomic-100"))
        XCTAssertFalse(ids.contains("atomic-fail"))
        let files = Set(try await db.fetchIndexedFiles(for: "codex").map(\.path))
        XCTAssertTrue(files.contains("/tmp/atomic-100.jsonl"))
        XCTAssertFalse(files.contains("/tmp/atomic-fail.jsonl"),
                       "the failed transaction must not leave its file row behind")
    }

    func testRecurringMonitorSelectsDueRetriesWithoutProviderSnapshotChange() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let service = SearchIngestService(db: db)
        let now = Date(timeIntervalSince1970: 4_000_000)
        await service.setRetryObligationForTesting(
            for: .codex,
            notBefore: now.addingTimeInterval(-1)
        )
        await service.setRetryObligationForTesting(
            for: .claude,
            notBefore: now.addingTimeInterval(60)
        )

        let recorder = await MainActor.run { SearchRetryRecorder() }
        let due = await UnifiedSessionIndexer.dispatchDueSearchIngestRetries(
            service: service,
            sources: [.claude, .codex, .opencode],
            now: now
        ) { source in
            recorder.record(source)
        }

        XCTAssertEqual(due, [.codex],
                       "the recurring monitor must wake due work even when no provider fingerprint changes")
        let dispatched = await MainActor.run { recorder.sources }
        XCTAssertEqual(dispatched, [.codex],
                       "the recurring monitor must dispatch every due retry selected by its production scheduler")
    }

    func testRunningIngestBecomesRetryableOnlyAfterCancellation() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let first = try makeCodexFixture(named: "first.jsonl", userText: "first", assistantText: "reply", in: ingestTempDir)
        let second = try makeCodexFixture(named: "second.jsonl", userText: "second", assistantText: "reply", in: ingestTempDir)
        let files = [try fileRef(for: first), try fileRef(for: second)]
        let firstRowCommitted = expectation(description: "ingest pauses after the first row")
        let (resume, continuation) = AsyncStream<Void>.makeStream()
        let service = SearchIngestService(db: db, economicsIndexer: { _ in
            firstRowCommitted.fulfill()
            for await _ in resume { break }
        })
        let ingest = Task {
            try await service.ingest(source: .codex, files: files, toolIOEnabled: false, yieldNanoseconds: 0)
        }

        await fulfillment(of: [firstRowCommitted], timeout: 5)
        let dueWhileRunning = await service.retryIsDue(for: .codex)
        XCTAssertFalse(dueWhileRunning)

        ingest.cancel()
        continuation.finish()
        do {
            _ = try await ingest.value
            XCTFail("The cancelled pass should stop before indexing the second row")
        } catch is CancellationError {}
        let dueAfterCancellation = await service.retryIsDue(for: .codex)
        XCTAssertTrue(dueAfterCancellation)
    }

    // MARK: - deleteSessionsForPaths

    func testDeleteSessionsForPathsAlsoRemovesSearchRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        try await db.upsertFile(path: "/tmp/a.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "s1", source: "codex", path: "/tmp/a.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "s1", source: "codex", mtime: 1, size: 10, text: "needle haystack")
        try await db.upsertSessionToolIO(sessionID: "s1", source: "codex", mtime: 1, size: 10, refTS: 1, text: "tool output needle")
        try await db.commit()

        let hasDataBefore = try await db.hasSearchData(sources: ["codex"])
        XCTAssertTrue(hasDataBefore, "sanity: search rows should exist before deletion")

        _ = try await db.deleteSessionsForPaths(source: "codex", paths: ["/tmp/a.jsonl"])

        let hasData = try await db.hasSearchData(sources: ["codex"])
        XCTAssertFalse(hasData, "search rows for deleted files must be removed")
    }

    @MainActor
    func testCodexRefreshRemovesLiveIndexRowsAfterArchiveMove() async throws {
        try await withRefreshIndex(for: .codex) { db, root in
            let archive = root.deletingLastPathComponent().appendingPathComponent("archived_sessions")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            let live = try makeCodexFixture(named: "rollout-2026-01-01T00-00-00-\(UUID().uuidString).jsonl",
                                            userText: "archive move", assistantText: "ack", in: root)
            let indexer = SessionIndexer()
            let session = try XCTUnwrap(indexer.parseFile(at: live))
            try await seedRefreshRow(db, meta: SessionIndexer.sessionMetaRow(from: session))
            let archived = archive.appendingPathComponent(live.lastPathComponent)
            try FileManager.default.moveItem(at: live, to: archived)

            indexer.refresh()
            try await waitForRefresh { indexer.isIndexing }

            let displayedPaths = indexer.allSessions.map(\.filePath)
            XCTAssertEqual(displayedPaths.count, 1)
            XCTAssertTrue(displayedPaths.first?.hasSuffix("/archived_sessions/\(archived.lastPathComponent)") == true)
            let paths = try await db.fetchSessionMetaPaths(for: "codex")
            XCTAssertEqual(paths, displayedPaths)
            try await assertRefreshRowRemoved(db, source: "codex")
            let analytics = AnalyticsIndexer(db: db, enabledSources: ["codex"])
            let failures = await analytics.refresh()
            XCTAssertTrue(failures.isEmpty)
            let totals = try await db.sumRollups(sources: ["codex"], dayStart: nil, dayEnd: nil)
            XCTAssertEqual(totals.0, session.eventCount, "the archived session contributes exactly once")
        }
    }

    @MainActor
    func testClaudeDeletionOnlyRefreshRemovesLegacyIndexRowsFromEmptyCorpus() async throws {
        try await withRefreshIndex(for: .claude) { db, root in
            // The file was removed before launch and its discovery baseline is already gone.
            let missing = root.appendingPathComponent("gone.jsonl").path
            try await seedRefreshRow(db, meta: makeMetaRow(sessionID: "deleted-claude", source: "claude",
                                                         path: missing, mtime: 1))

            let discovery = ClaudeSessionDiscovery(customRoot: root.path, includeDesktopRoots: false)
            let indexer = ClaudeSessionIndexer(discovery: discovery)
            indexer.refresh()
            try await waitForRefresh { indexer.isIndexing }

            XCTAssertTrue(indexer.allSessions.isEmpty)
            let paths = try await db.fetchSessionMetaPaths(for: "claude")
            XCTAssertFalse(paths.contains(missing))
            try await assertRefreshRowRemoved(db, source: "claude")
        }
    }

    func testCoreRefreshCleanupPreservesCompressedAndUnavailableRollouts() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let compressed = ingestTempDir.appendingPathComponent("rollout-compressed.jsonl")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/Fixtures/stage0/agents/codex/small.jsonl.zst")
        try FileManager.default.copyItem(at: fixture, to: CodexRolloutStorage.compressedSibling(of: compressed))
        let unavailable = ingestTempDir.appendingPathComponent("unavailable/rollout-x.jsonl")
        let deleted = ingestTempDir.appendingPathComponent("rollout-deleted.jsonl")
        for url in [compressed, unavailable, deleted] {
            try await seedRefreshRow(db, meta: makeMetaRow(sessionID: url.lastPathComponent, source: "codex",
                                                         path: url.path, mtime: 1))
        }

        try await db.persistCoreSessionRefresh(source: .codex, metadata: [],
                                               missingPathCandidates: [compressed.path, unavailable.path, deleted.path])

        let paths = try await db.fetchSessionMetaPaths(for: "codex")
        let search = try await db.indexedSessionIDs(sources: ["codex"])
        let totals = try await db.sumRollups(sources: ["codex"], dayStart: nil, dayEnd: nil)
        XCTAssertEqual(Set(paths), [compressed.path, unavailable.path])
        XCTAssertEqual(Set(search), [compressed.lastPathComponent, unavailable.lastPathComponent])
        XCTAssertEqual(totals.0, 2, "recompute the day with both preserved sessions")
    }

    func testCoreRefreshCleanupRollsBackWhenAnalyticsUpdateFails() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let missing = ingestTempDir.appendingPathComponent("deleted.jsonl").path
        try await seedRefreshRow(db, meta: makeMetaRow(sessionID: "deleted-claude", source: "claude",
                                                     path: missing, mtime: 1))
        try await db.exec("""
            CREATE TRIGGER fail_rollup_update BEFORE DELETE ON rollups_daily
            BEGIN SELECT RAISE(ABORT, 'rollup write failed'); END;
            """)

        do {
            try await db.persistCoreSessionRefresh(source: .claude, metadata: [], missingPathCandidates: [missing])
            XCTFail("expected the rollup update to fail")
        } catch IndexDB.DBError.execFailed(let operation) {
            XCTAssertEqual(operation, "delete rollups_daily")
        }

        let paths = try await db.fetchSessionMetaPaths(for: "claude")
        let files = try await db.fetchIndexedFiles(for: "claude")
        let search = try await db.indexedSessionIDs(sources: ["claude"])
        let toolIO = try await db.fetchToolIOReadyPaths(for: "claude")
        let sessions = try await db.distinctSessionsBySource(sources: ["claude"], dayStart: nil, dayEnd: nil)
        XCTAssertEqual(paths, [missing])
        XCTAssertEqual(files.map(\.path), [missing])
        XCTAssertEqual(search, ["deleted-claude"])
        XCTAssertEqual(toolIO, [missing])
        XCTAssertEqual(sessions["claude"], 1)

        try await db.exec("DROP TRIGGER fail_rollup_update;")
        try await db.persistCoreSessionRefresh(source: .claude, metadata: [], missingPathCandidates: [missing])
        try await assertRefreshRowRemoved(db, source: "claude")
    }

    @MainActor
    private func withRefreshIndex(for source: SessionSource,
                                  body: (IndexDB, URL) async throws -> Void) async throws {
        let (db, cleanup, directory) = try makeTestIndexDBWithDirectory()
        defer { cleanup() }
        let root = directory.resolvingSymlinksInPath().appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let previousProvider = IndexDBTestHooks.applicationSupportDirectoryProvider
        let defaults = UserDefaults.standard
        let rootKey = PreferencesKey.Paths.codexSessionsRootOverride
        let enabledKey = AgentEnablement.enablementKey(for: source)
        let previousRoot = defaults.object(forKey: rootKey)
        let previousEnabled = defaults.object(forKey: enabledKey)
        IndexDBTestHooks.applicationSupportDirectoryProvider = { directory }
        if source == .codex { defaults.set(root.path, forKey: rootKey) }
        defaults.set(true, forKey: enabledKey)
        defer {
            if source == .codex { defaults.set(previousRoot, forKey: rootKey) }
            defaults.set(previousEnabled, forKey: enabledKey)
            IndexDBTestHooks.applicationSupportDirectoryProvider = previousProvider
        }
        try await body(db, root)
    }

    @MainActor
    private func waitForRefresh(isIndexing: () -> Bool) async throws {
        XCTAssertTrue(isIndexing(), "the provider refresh must start synchronously")
        let deadline = ContinuousClock.now + .seconds(10)
        while isIndexing() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(isIndexing(), "provider refresh timed out")
    }

    private func seedRefreshRow(_ db: IndexDB, meta: SessionMetaRow) async throws {
        try await db.begin()
        try await db.upsertFile(path: meta.path, mtime: meta.mtime, size: meta.size, source: meta.source)
        try await db.upsertSessionMeta(meta)
        try await db.upsertSessionSearch(sessionID: meta.sessionID, source: meta.source,
                                         mtime: meta.mtime, size: meta.size, text: "stale needle")
        try await db.upsertSessionToolIO(sessionID: meta.sessionID, source: meta.source,
                                         mtime: meta.mtime, size: meta.size, refTS: meta.startTS, text: "stale tool")
        _ = try await db.populateSessionDaysFromMeta(for: meta.source)
        try await db.recomputeAllRollups(for: meta.source)
        try await db.commit()
        let totals = try await db.sumRollups(sources: [meta.source], dayStart: nil, dayEnd: nil)
        XCTAssertGreaterThan(totals.0, 0, "the old path must have a rollup to remove")
    }

    private func assertRefreshRowRemoved(_ db: IndexDB, source: String,
                                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let files = try await db.fetchIndexedFiles(for: source)
        let search = try await db.indexedSessionIDs(sources: [source])
        let toolIO = try await db.fetchToolIOReadyPaths(for: source)
        let totals = try await db.sumRollups(sources: [source], dayStart: nil, dayEnd: nil)
        let sessions = try await db.distinctSessionsBySource(sources: [source], dayStart: nil, dayEnd: nil)
        XCTAssertTrue(files.isEmpty, "old files row", file: file, line: line)
        XCTAssertTrue(search.isEmpty, "old search row", file: file, line: line)
        XCTAssertTrue(toolIO.isEmpty, "old Tool I/O row", file: file, line: line)
        XCTAssertEqual(totals.0, 0, "old messages in the daily rollup", file: file, line: line)
        XCTAssertEqual(sessions[source, default: 0], 0, "old session-day rows", file: file, line: line)
    }

    // MARK: - purgeOrphanedSessionMeta (the actual production reconciliation path)

    func testPurgeOrphanedSessionMetaAlsoRemovesSearchRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        // "kept" file/session stays on disk; "orphan" session's file has been removed
        // from the files table (simulating deletion) but session_meta/search rows linger.
        try await db.upsertFile(path: "/tmp/kept.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "kept", source: "codex", path: "/tmp/kept.jsonl", mtime: 1))
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "orphan", source: "codex", path: "/tmp/orphan.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "kept", source: "codex", mtime: 1, size: 10, text: "keep me")
        try await db.upsertSessionSearch(sessionID: "orphan", source: "codex", mtime: 1, size: 10, text: "orphan needle")
        try await db.upsertSessionToolIO(sessionID: "kept", source: "codex", mtime: 1, size: 10, refTS: 1, text: "keep tool output")
        try await db.upsertSessionToolIO(sessionID: "orphan", source: "codex", mtime: 1, size: 10, refTS: 1, text: "orphan tool output")
        try await db.commit()

        try await db.begin()
        _ = try await db.purgeOrphanedSessionMeta(for: "codex")
        try await db.commit()

        let remainingSessionIDs = try await db.indexedSessionIDs(sources: ["codex"])
        XCTAssertFalse(remainingSessionIDs.contains("orphan"), "session_search row for orphaned session must be removed")
        XCTAssertTrue(remainingSessionIDs.contains("kept"), "session_search row for still-present session must be preserved")
    }

    // MARK: - indexedSessionIDsCurrent (search-staleness fallback currency)

    /// A session whose file changed (files.mtime advanced) but whose session_search row still
    /// holds the OLD mtime/size (re-ingest throttled) must NOT appear as "current". This is what
    /// makes SearchCoordinator treat it as unindexed and fall back to a fresh scan.
    func testIndexedSessionIDsCurrentExcludesStaleRow() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        // File on disk is now mtime=5/size=99 (freshly appended); session_search still at 1/10.
        try await db.upsertFile(path: "/tmp/hot.jsonl", mtime: 5, size: 99, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "hot", source: "codex", path: "/tmp/hot.jsonl", mtime: 5))
        try await db.upsertSessionSearch(sessionID: "hot", source: "codex", mtime: 1, size: 10, text: "old text")
        try await db.commit()

        let present = try await db.indexedSessionIDs(sources: ["codex"])
        XCTAssertTrue(present.contains("hot"), "presence-only membership still lists the stale session")

        let current = try await db.indexedSessionIDsCurrent(sources: ["codex"])
        XCTAssertFalse(current.contains("hot"), "stale session_search row must not count as current")
    }

    // MARK: - I7: identity sources are structurally excluded from file-stat currency

    /// `session_search.mtime` holds a file mtime (seconds) for file sources but a logical
    /// content revision (millis) for identity-backed sources, so the file-stat predicate
    /// cannot judge identity rows. Pin that they are excluded *by source*, not by luck:
    /// the row below matches `files` on mtime/size exactly and must still be excluded.
    func testCurrencyPredicatesExcludeIdentitySourcesStructurally() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let identitySource = try XCTUnwrap(SessionSourceRegistry.identityBackedSourceRawValues.sorted().first,
                                           "the registry must declare at least one identity-backed source")

        try await db.begin()
        // A row whose stored stat matches the tracked file exactly — the file-stat
        // predicate would call it current if the source were file-backed.
        try await db.upsertFile(path: "/tmp/shared.db", mtime: 7, size: 42, source: identitySource)
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "identity-1", source: identitySource,
                                                   path: "/tmp/shared.db", mtime: 7))
        try await db.upsertSessionSearch(sessionID: "identity-1", source: identitySource,
                                         mtime: 7, size: 42, text: "identity text")
        try await db.upsertSessionToolIO(sessionID: "identity-1", source: identitySource,
                                         mtime: 7, size: 42, refTS: 7, text: "identity tool text")
        // Control: same shape, file-backed source.
        try await db.upsertFile(path: "/tmp/file.jsonl", mtime: 7, size: 42, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "file-1", source: "codex",
                                                   path: "/tmp/file.jsonl", mtime: 7))
        try await db.upsertSessionSearch(sessionID: "file-1", source: "codex",
                                         mtime: 7, size: 42, text: "file text")
        try await db.upsertSessionToolIO(sessionID: "file-1", source: "codex",
                                         mtime: 7, size: 42, refTS: 7, text: "file tool text")
        try await db.commit()

        let current = try await db.indexedSessionIDsCurrent(sources: [identitySource, "codex"])
        XCTAssertTrue(current.contains("file-1"), "file-backed row with a matching stat is current")
        XCTAssertFalse(current.contains("identity-1"),
                       "identity rows carry a logical revision, not a file stat, so the predicate must exclude them")

        let currentToolIO = try await db.indexedToolIOSessionIDsCurrent(sources: [identitySource, "codex"])
        XCTAssertTrue(currentToolIO.contains("file-1"))
        XCTAssertFalse(currentToolIO.contains("identity-1"))

        // The exclusion is source-driven: told there are no identity sources, the same
        // row comes back — proving the omission above is the NOT IN, not a stat mismatch.
        let withoutExclusion = try await db.indexedSessionIDsCurrent(sources: [identitySource, "codex"],
                                                                    identitySources: [])
        XCTAssertTrue(withoutExclusion.contains("identity-1"))
    }

    // MARK: - I3: identity deletion needs corroborated absence

    /// An empty `IdentitySnapshot` tells cleanup to delete every identity row for that
    /// storage path, so "the database file is missing" must be corroborated by the
    /// containing directory being present. An unreachable/missing parent is *unknown*.
    func testAuthoritativeAbsenceRequiresAReadableContainer() throws {
        let dbURL = URL(fileURLWithPath: "/tmp/as-fixture/opencode/opencode.db")
        let container = dbURL.deletingLastPathComponent().path

        // Container present, database genuinely gone → authoritative absence.
        let gone = SearchIngestService.IdentitySnapshot.authoritativeAbsence(
            ofDatabaseAt: dbURL,
            fileProbe: FakeFileProbe(directories: [container])
        )
        XCTAssertEqual(gone, .authoritativeEmpty(storagePath: dbURL.path))

        // Container itself missing (unmounted volume, bad root override) → no claim.
        XCTAssertNil(SearchIngestService.IdentitySnapshot.authoritativeAbsence(
            ofDatabaseAt: dbURL,
            fileProbe: FakeFileProbe()
        ), "an unverifiable absence must never be reported as an empty database")

        // Database present → no claim from this constructor.
        XCTAssertNil(SearchIngestService.IdentitySnapshot.authoritativeAbsence(
            ofDatabaseAt: dbURL,
            fileProbe: FakeFileProbe(files: [dbURL.path], directories: [container])
        ))
    }

    // MARK: - I4: the analytics re-derive migration is one-shot

    /// The `analytics_meta_revision_v3` migration wipes `session_days`/`rollups_daily` to
    /// force a full re-derive. Reopening the same database must not re-run it.
    func testAnalyticsRederiveMigrationRunsOnlyOnce() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentSessionsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let originalProvider = IndexDBTestHooks.applicationSupportDirectoryProvider
        IndexDBTestHooks.applicationSupportDirectoryProvider = { tmpDir }
        defer { IndexDBTestHooks.applicationSupportDirectoryProvider = originalProvider }

        let first = try IndexDB()
        try await first.begin()
        try await first.upsertSessionMeta(makeMetaRow(sessionID: "day-1", source: "codex",
                                                      path: "/tmp/day.jsonl", mtime: 1))
        try await first.insertSessionDayRows([
            SessionDayRow(day: "2026-08-17", source: "codex", sessionID: "day-1", model: nil,
                          messages: 3, commands: 1, durationSec: 12, metaMtime: 1, metaSize: 10)
        ])
        try await first.commit()
        let countAfterWrite = try await first.countDistinctSessions(sources: ["codex"], dayStart: nil, dayEnd: nil)
        XCTAssertEqual(countAfterWrite, 1)

        // Reopening runs the migration block again; the marker must short-circuit it.
        let second = try IndexDB()
        let countAfterReopen = try await second.countDistinctSessions(sources: ["codex"], dayStart: nil, dayEnd: nil)
        XCTAssertEqual(countAfterReopen, 1,
                       "a re-run of the analytics re-derive would have wiped session_days")
    }

    func testIndexedToolIOSessionIDsCurrentExcludesStaleRow() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        try await db.upsertFile(path: "/tmp/hot-tool.jsonl", mtime: 5, size: 99, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "hot-tool", source: "codex",
                                                   path: "/tmp/hot-tool.jsonl", mtime: 5))
        try await db.upsertSessionToolIO(sessionID: "hot-tool", source: "codex",
                                         mtime: 1, size: 10, refTS: 5, text: "stale tool text")
        try await db.commit()

        let present = try await db.toolIOSessionIDs(sources: ["codex"])
        let current = try await db.indexedToolIOSessionIDsCurrent(sources: ["codex"])
        XCTAssertTrue(present.contains("hot-tool"))
        XCTAssertFalse(current.contains("hot-tool"),
                       "stale tool-I/O FTS rows must not be eligible for publication")
    }

    /// A session whose session_search row matches the file's current mtime/size IS current and
    /// stays on the FTS path (excluded from the scan fallback).
    func testIndexedSessionIDsCurrentIncludesCurrentRow() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        try await db.upsertFile(path: "/tmp/stable.jsonl", mtime: 7, size: 42, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "stable", source: "codex", path: "/tmp/stable.jsonl", mtime: 7))
        try await db.upsertSessionSearch(sessionID: "stable", source: "codex", mtime: 7, size: 42, text: "fresh text")
        try await db.commit()

        let current = try await db.indexedSessionIDsCurrent(sources: ["codex"])
        XCTAssertTrue(current.contains("stable"), "matching mtime+size must count as current")
    }

    /// A stale row (present-but-not-current) is the exact input the coordinator turns into a
    /// forced unindexed candidate. Verify the derivation (present − current) isolates it, and
    /// that shouldIncludeUnindexedCandidate then includes it even when it is over the size gate,
    /// without duplicating a session already returned by FTS (in `seen`).
    func testStaleRowBecomesUnindexedCandidateWithoutDuplication() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        try await db.begin()
        // "hot" is a large stale session; "stable" is current.
        try await db.upsertFile(path: "/tmp/hot.jsonl", mtime: 5, size: 99, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "hot", source: "codex", path: "/tmp/hot.jsonl", mtime: 5))
        try await db.upsertSessionSearch(sessionID: "hot", source: "codex", mtime: 1, size: 10, text: "old text")
        try await db.upsertFile(path: "/tmp/stable.jsonl", mtime: 7, size: 42, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "stable", source: "codex", path: "/tmp/stable.jsonl", mtime: 7))
        try await db.upsertSessionSearch(sessionID: "stable", source: "codex", mtime: 7, size: 42, text: "fresh text")
        try await db.commit()

        let present = Set(try await db.indexedSessionIDs(sources: ["codex"]))
        let current = Set(try await db.indexedSessionIDsCurrent(sources: ["codex"]))
        let stale = present.subtracting(current)
        XCTAssertEqual(stale, ["hot"], "only the changed-but-not-reingested session is stale")

        let threshold = FeatureFlags.searchSmallSizeBytes
        let largeSize = threshold * 2

        // Large stale session: over the size gate, but must still be scanned because its FTS row is stale.
        let hot = Session(id: "hot", source: .codex, startTime: nil, endTime: nil, model: nil,
                          filePath: "/tmp/hot.jsonl", fileSizeBytes: largeSize, eventCount: 1, events: [],
                          cwd: nil, repoName: nil, lightweightTitle: "hot")
        let currentKeys = Set(current.map { SearchCoordinator.SessionKey(source: .codex, id: $0) })
        let staleKeys = Set(stale.map { SearchCoordinator.SessionKey(source: .codex, id: $0) })
        XCTAssertTrue(SearchCoordinator.shouldIncludeUnindexedCandidate(hot,
                                                                        indexedIDs: currentKeys,
                                                                        seenIDs: [],
                                                                        enableDeepScan: false,
                                                                        smallSearchThreshold: threshold,
                                                                        staleIDs: staleKeys),
                      "large stale session must be included for a fresh scan despite the size gate")

        // If the same stale session was already returned by FTS (in `seen`), it must NOT be
        // scanned again — no double-scan / duplicate in merged results.
        XCTAssertFalse(SearchCoordinator.shouldIncludeUnindexedCandidate(hot,
                                                                         indexedIDs: currentKeys,
                                                                         seenIDs: [SearchCoordinator.SessionKey(hot)],
                                                                         enableDeepScan: false,
                                                                         smallSearchThreshold: threshold,
                                                                         staleIDs: staleKeys),
                       "a session already in FTS results must not be re-added as an unindexed candidate")

        // The current session stays on the FTS path (never a scan candidate).
        let stable = Session(id: "stable", source: .codex, startTime: nil, endTime: nil, model: nil,
                             filePath: "/tmp/stable.jsonl", fileSizeBytes: 42, eventCount: 1, events: [],
                             cwd: nil, repoName: nil, lightweightTitle: "stable")
        XCTAssertFalse(SearchCoordinator.shouldIncludeUnindexedCandidate(stable,
                                                                         indexedIDs: currentKeys,
                                                                         seenIDs: [],
                                                                         enableDeepScan: false,
                                                                         smallSearchThreshold: threshold,
                                                                         staleIDs: staleKeys),
                       "a current (fresh FTS) session must not be scanned")
    }

    // MARK: - Test database lifetime

    /// CI crashed once (segv, run 39694494967) right after SQLite logged "BUG IN CLIENT
    /// OF libsqlite3.dylib: vnode unlinked while in use". The helper's cleanup deleted
    /// the database folder while the test's `IndexDB` still held it open, and the
    /// connection then closed on invalidated file handles. Cleanup must wait for close.
    func testTestDatabaseFolderOutlivesTheOpenConnection() async throws {
        var (db, cleanup, directory): (IndexDB?, () -> Void, URL) = try makeTestIndexDBWithDirectory()
        _ = try await db?.hasSearchData(sources: ["codex"])

        cleanup()
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path),
                      "cleanup must not delete files SQLite still has open")

        db = nil
        let deadline = Date().addingTimeInterval(IndexDBTestHooks.removalGrace + 3)
        while FileManager.default.fileExists(atPath: directory.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path),
                       "the folder goes once the connection has closed")
    }

    // MARK: - SearchIngestService

    private var ingestTempDir: URL!

    private func makeCodexFixture(named name: String, userText: String, assistantText: String, in dir: URL, isoTimestamp: String = "2026-01-01T00:00:00.000Z") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let lines = [
            #"{"timestamp":"\#(isoTimestamp)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\#(userText)"}]}}"#,
            #"{"timestamp":"\#(isoTimestamp)","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"\#(assistantText)"}]}}"#
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func fileRef(for url: URL) throws -> SearchIngestService.FileRef {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = Int64((attrs[.size] as? NSNumber)?.int64Value ?? 0)
        let mtime = Int64(((attrs[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970)
        return SearchIngestService.FileRef(path: url.path, mtime: mtime, size: size)
    }

    private func currentISOTimestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    override func setUp() async throws {
        try await super.setUp()
        ingestTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchIngestService-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ingestTempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let ingestTempDir { try? FileManager.default.removeItem(at: ingestTempDir) }
        ingestTempDir = nil
        try await super.tearDown()
    }

    func testClaudeIngestRetriesPendingImageInvalidationsInSameActor() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let file = ingestTempDir.appendingPathComponent("claude-request.jsonl")
        try (#"{"type":"api-request-blob","sessionId":"s","message":{"role":"user","content":"copy"}}"# + "\n")
            .write(to: file, atomically: true, encoding: .utf8)
        try await db.upsertSessionMeta(SessionMetaRow(
            sessionID: "claude-test", source: "claude", path: file.path,
            mtime: 100, size: 200, startTS: 100, endTS: 200,
            model: nil, cwd: nil, repo: nil, title: "old",
            codexInternalSessionID: nil, isHousekeeping: false,
            messages: 1, commands: 0,
            parentSessionID: nil, subagentType: nil, customTitle: nil))

        let cacheRoot = ingestTempDir.appendingPathComponent("ImageCache", isDirectory: true)
        let indexDir = cacheRoot.appendingPathComponent("Index", isDirectory: true)
        let cache = ImageBrowserIndexCache(cacheRootOverride: cacheRoot)
        let session = Session(id: "claude-test", source: .claude, startTime: nil, endTime: nil,
                              model: nil, filePath: file.path, eventCount: 0, events: [])
        _ = await cache.getOrBuildIndex(for: session, maxMatches: 10)
        let before = await cache.loadIndexIfValid(for: session)
        XCTAssertNotNil(before)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexDir.path) }

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: indexDir.path)
        let service = SearchIngestService(db: db, claudeImageIndexCache: cache)
        _ = try await service.ingest(source: .claude, files: [], toolIOEnabled: false, yieldNanoseconds: 0)
        let pendingAfterFailure = try await db.pendingImageCacheInvalidations()
        XCTAssertEqual(pendingAfterFailure, [file.path])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexDir.path)
        _ = try await service.ingest(source: .claude, files: [], toolIOEnabled: false, yieldNanoseconds: 0)
        let pendingAfterRetry = try await db.pendingImageCacheInvalidations()
        XCTAssertTrue(pendingAfterRetry.isEmpty, "the done flag must not suppress image-cache retry")
        let invalidated = await cache.loadIndexIfValid(for: session)
        XCTAssertNil(invalidated)
    }

    func testIngestPopulatesSearchCorpusFromJSONLFixture() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let urlA = try makeCodexFixture(named: "a.jsonl", userText: "please find the zebranought token", assistantText: "sure, looking into zebranought now", in: ingestTempDir)
        let urlB = try makeCodexFixture(named: "b.jsonl", userText: "unrelated question about koalaquartz", assistantText: "answering about koalaquartz", in: ingestTempDir)

        let service = SearchIngestService(db: db)
        let progress = try await service.ingest(
            source: .codex,
            files: [try fileRef(for: urlA), try fileRef(for: urlB)],
            toolIOEnabled: false
        )

        XCTAssertEqual(progress.total, 2)
        XCTAssertEqual(progress.processed, 2)
        XCTAssertEqual(progress.skipped, 0)

        let hasData = try await db.hasSearchData(sources: ["codex"])
        XCTAssertTrue(hasData, "ingest must populate session_search rows")

        let matches = try await db.searchSessionIDsFTS(
            sources: ["codex"],
            model: nil,
            repoSubstr: nil,
            pathSubstr: nil,
            dateFrom: nil,
            dateTo: nil,
            query: "zebranought",
            includeSystemProbes: true,
            limit: 10
        )
        XCTAssertEqual(matches.count, 1, "planted word must match exactly one session")

        let expectedID = SessionIndexer().parseFileFull(at: urlA)?.id
        XCTAssertNotNil(expectedID)
        XCTAssertEqual(matches.first, expectedID)
    }

    func testSuccessfulIngestPublishesSessionToEconomicsIndexer() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(
            named: "economics.jsonl",
            userText: "measure this session",
            assistantText: "measurement complete",
            in: ingestTempDir
        )
        let recorder = SearchIngestEconomicsRecorder()
        let service = SearchIngestService(db: db, economicsIndexer: { session in
            await recorder.record(session.id)
        })

        let progress = try await service.ingest(
            source: .codex,
            files: [try fileRef(for: url)],
            toolIOEnabled: false
        )

        XCTAssertEqual(progress.processed, 1)
        let expectedID = try XCTUnwrap(SessionIndexer().parseFileFull(at: url)?.id)
        let recorded = await recorder.sessionIDs
        XCTAssertEqual(recorded, [expectedID])
    }

    /// Regression (C2): the SQL `LIMIT` must reach SQLite even when the caller passes a
    /// concrete eligible set — the production path always does. Exact mode pushes the
    /// ineligible ids into SQL as `NOT IN`, so the LIMIT bounds the *filtered* ranking and
    /// the top-N is exact; the Swift-side fallback keeps a widened but bounded LIMIT.
    func testProductionFileRefIngestStoresScannerCountsInsteadOfDiscoveryEstimate() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = ingestTempDir.appendingPathComponent("estimated-counts.jsonl")
        let lines = [
            #"{"timestamp":"2026-01-01T00:00:00.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"q"}]}}"#,
            #"{"timestamp":"2026-01-01T00:00:01.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"a"}]}}"#,
            #"{"timestamp":"2026-01-01T00:00:02.000Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"true\"}","call_id":"call1"}}"#
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)

        let discoveryRow = try XCTUnwrap(SessionIndexer().parseFile(at: url))
        XCTAssertTrue(discoveryRow.events.isEmpty, "FileRef metadata must be the lightweight discovery row")
        XCTAssertNil(discoveryRow.lightweightCommands)
        let ref = try fileRef(for: url)
        let productionRef = SearchIngestService.FileRef(
            path: ref.path, mtime: ref.mtime, size: ref.size, metadata: discoveryRow)

        let scanned = SearchSourceScanner.scanSegments(session: discoveryRow) { _ in }
        XCTAssertTrue(scanned.complete)
        XCTAssertEqual(scanned.messages, 3, "one user, one assistant and one tool call are semantic messages")
        XCTAssertEqual(scanned.commands, 1)
        XCTAssertNotEqual(discoveryRow.eventCount, scanned.messages,
                          "the lightweight event count is an estimate, not an ingest count")

        let progress = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [productionRef], toolIOEnabled: false, quietSeconds: 0)
        XCTAssertEqual(progress.processed, 1)
        let rows = try await db.fetchSessionMeta(for: "codex")
        let stored = try XCTUnwrap(rows.first { $0.sessionID == discoveryRow.id })
        XCTAssertEqual(stored.messages, scanned.messages)
        XCTAssertEqual(stored.commands, scanned.commands)
        XCTAssertNotEqual(stored.messages, discoveryRow.eventCount)
    }

    func testSearchSessionIDsFTSAppliesSQLLimitWithEligibleIDs() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        var urls: [URL] = []
        for i in 0..<5 {
            urls.append(try makeCodexFixture(
                named: "limit-\(i).jsonl",
                userText: "please find the narwhalcobalt token",
                assistantText: "sure, looking into narwhalcobalt now",
                in: ingestTempDir
            ))
        }
        let service = SearchIngestService(db: db)
        let progress = try await service.ingest(
            source: .codex,
            files: try urls.map { try fileRef(for: $0) },
            toolIOEnabled: false
        )
        XCTAssertEqual(progress.processed, 5)

        func search(limit: Int,
                    eligible: Set<String>?,
                    ineligible: Set<String> = []) async throws -> [String] {
            try await db.searchSessionIDsFTS(
                sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
                dateFrom: nil, dateTo: nil, query: "narwhalcobalt",
                includeSystemProbes: true, limit: limit,
                eligibleSessionIDs: eligible, ineligibleSessionIDs: ineligible
            )
        }

        let all = try await search(limit: 10, eligible: nil)
        XCTAssertEqual(all.count, 5, "all five fixtures must match the planted word")
        let allSet = Set(all)

        let originalSlack = IndexDBTestHooks.filteredSearchScanSlack
        defer { IndexDBTestHooks.filteredSearchScanSlack = originalSlack }
        // Pinned to 0 so any result below is the SQL LIMIT's doing, never the slack's.
        IndexDBTestHooks.filteredSearchScanSlack = 0

        // Bound holds with a concrete eligible set, and preserves the unbounded ordering.
        let capped = try await search(limit: 2, eligible: allSet)
        XCTAssertEqual(capped, Array(all.prefix(2)))

        // Eligibility is now installed in SQLite even without an exclusion set, so
        // rows outside the selected scope cannot consume the result capacity.
        let tail = Set(all.suffix(3))
        let fallback = try await search(limit: 2, eligible: tail)
        XCTAssertEqual(fallback, Array(all.suffix(3).prefix(2)),
                       "SQL LIMIT must apply after eligible membership")

        // Exact mode: the same query, told which ids are ineligible, returns the true
        // top-2 *of the eligible rows* — the LIMIT now bounds the filtered ranking.
        let exact = try await search(limit: 2, eligible: tail, ineligible: allSet.subtracting(tail))
        XCTAssertEqual(exact, Array(all.suffix(3).prefix(2)))

        // Exactness is not "no LIMIT": the bound still caps the eligible result set.
        let exactCapped = try await search(limit: 1, eligible: tail, ineligible: allSet.subtracting(tail))
        XCTAssertEqual(exactCapped, [all[2]])

        // Oversized ineligible sets fall back rather than blowing the bind budget.
        let oversized = Set((0..<(IndexDB.maxPushedDownFilterIDs + 1)).map { "synthetic-\($0)" })
        let overBudget = try await search(limit: 2, eligible: allSet, ineligible: oversized)
        XCTAssertEqual(overBudget, Array(all.prefix(2)),
                       "over-budget ineligible sets must degrade to the bounded Swift path")
    }

    func testIngestSkipsAlreadyCurrentFiles() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let urlA = try makeCodexFixture(named: "a.jsonl", userText: "first pass content aardvarkiris", assistantText: "ack aardvarkiris", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let ref = try fileRef(for: urlA)

        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false)
        XCTAssertEqual(first.skipped, 0)
        XCTAssertEqual(first.processed, 1)

        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false)
        XCTAssertEqual(second.total, 1)
        XCTAssertEqual(second.skipped, 1, "unchanged file must be skipped on the second run")
        XCTAssertEqual(second.processed, 0)
    }

    func testIngestReindexesOnMtimeChange() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let urlA = try makeCodexFixture(named: "a.jsonl", userText: "original content porcupinehazel", assistantText: "ack porcupinehazel", in: ingestTempDir)
        let urlB = try makeCodexFixture(named: "b.jsonl", userText: "stable content marmotcinder", assistantText: "ack marmotcinder", in: ingestTempDir)
        let service = SearchIngestService(db: db)

        let refA1 = try fileRef(for: urlA)
        let refB = try fileRef(for: urlB)
        // quietSeconds: 0 — this test is exercising mtime/size change detection
        // (indexedByPath vs. the caller's freshly-stat'd FileRef), independent of the
        // quiet-period gate added for actively-appending files. See
        // testIngestSkipsHotFileWithinQuietPeriod/testIngestReindexesQuietFileAfterQuietPeriodElapses
        // for gate-specific coverage.
        _ = try await service.ingest(source: .codex, files: [refA1, refB], toolIOEnabled: false, quietSeconds: 0)

        // Bump mtime+content on file A only.
        try (
            #"{"timestamp":"2026-01-01T00:00:00.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"updated content walrustangerine"}]}}"#
            + "\n" +
            #"{"timestamp":"2026-01-01T00:00:01.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ack walrustangerine"}]}}"#
            + "\n"
        ).write(to: urlA, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: urlA.path)
        let refA2 = try fileRef(for: urlA)
        XCTAssertNotEqual(refA2.mtime, refA1.mtime, "sanity: mtime must have changed")

        let second = try await service.ingest(source: .codex, files: [refA2, refB], toolIOEnabled: false, quietSeconds: 0)
        XCTAssertEqual(second.total, 2)
        XCTAssertEqual(second.skipped, 1, "only the unchanged file (b) should be skipped")
        XCTAssertEqual(second.processed, 1)

        let newMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "walrustangerine", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(newMatches.count, 1, "reindexed file's new content must be findable")

        let staleMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "porcupinehazel", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(staleMatches.count, 0, "stale content must no longer match after reindex")

        let stableMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "marmotcinder", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(stableMatches.count, 1, "unchanged file b must remain findable across both runs")
    }

    // MARK: - SearchIngestService: aggregate early-out (E2)

    /// A second `ingest` call with an identical `[FileRef]` list (same paths, mtimes,
    /// sizes, and `toolIOEnabled`) must skip the per-source SQLite map reads entirely
    /// via the aggregate early-out, not merely land on the per-file skip-gate after
    /// paying for `fetchIndexedFiles`/`fetchSearchReadyPaths`/`sessionSearchUpdatedAt`.
    /// Proven via `earlyOutHitCountForTesting` rather than inferring it from
    /// `Progress` alone, since a full pass that skips every file produces the same
    /// processed/skipped counts as the early-out.
    func testSecondIngestWithIdenticalFileRefsEarlyOuts() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        // Back-date well past any gate window so the safety valve (which requires
        // every file to be older than the widest quiet/cooldown window) doesn't
        // itself suppress the early-out.
        let url = try makeCodexFixture(named: "stable.jsonl", userText: "steady content gibbonquartz", assistantText: "ack gibbonquartz", in: ingestTempDir)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 3600)], ofItemAtPath: url.path)
        let ref = try fileRef(for: url)

        let service = SearchIngestService(db: db)
        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 1)
        let hitsAfterFirst = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterFirst, 0, "the very first pass for a source must never early-out")

        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(second.processed, 0)
        XCTAssertEqual(second.skipped, 1)
        let hitsAfterSecond = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterSecond, 1, "identical FileRefs on a second pass must hit the aggregate early-out")

        // A third call, still identical, must early-out again (not a one-shot fluke).
        let third = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(third.processed, 0)
        let hitsAfterThird = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterThird, 2, "early-out must fire again on a subsequent identical pass")
    }

    /// A changed `FileRef` (different mtime/size on an existing path, or a newly added
    /// path) must bust the early-out: the aggregate no longer matches the remembered
    /// one, so the pass falls through to the full per-file check and actually re-ingests.
    func testChangedFileRefBustsEarlyOut() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "changing.jsonl", userText: "original content peacockumber", assistantText: "ack peacockumber", in: ingestTempDir)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 3600)], ofItemAtPath: url.path)
        let service = SearchIngestService(db: db)
        let ref1 = try fileRef(for: url)

        let first = try await service.ingest(source: .codex, files: [ref1], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 1)

        // Mutate content + mtime, still well outside any gate window.
        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"updated content peacockumber-v2\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 3600 + 60)], ofItemAtPath: url.path)
        let ref2 = try fileRef(for: url)
        XCTAssertNotEqual(ref2.mtime, ref1.mtime, "sanity: mtime must have changed")

        let second = try await service.ingest(source: .codex, files: [ref2], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(second.processed, 1, "changed FileRef must bust the early-out and actually re-ingest")
        let hitsAfterSecond = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterSecond, 0, "a changed aggregate must never hit the early-out")

        // Now repeat the identical (post-change) FileRef: the early-out should engage
        // again against the NEW remembered aggregate.
        let third = try await service.ingest(source: .codex, files: [ref2], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(third.processed, 0)
        let hitsAfterThird = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterThird, 1, "early-out must re-engage once the aggregate is stable again post-change")
    }

    /// A brand-new file appended to the list (same existing file unchanged, plus one
    /// new path) changes `fileCount`/`totalSize`, busting the early-out even though the
    /// pre-existing file's own FileRef is untouched.
    func testAddedFileBustsEarlyOut() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let urlA = try makeCodexFixture(named: "a.jsonl", userText: "first file content toucanamber", assistantText: "ack toucanamber", in: ingestTempDir)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 3600)], ofItemAtPath: urlA.path)
        let service = SearchIngestService(db: db)
        let refA = try fileRef(for: urlA)

        let first = try await service.ingest(source: .codex, files: [refA], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 1)

        let urlB = try makeCodexFixture(named: "b.jsonl", userText: "second file content heronviolet", assistantText: "ack heronviolet", in: ingestTempDir)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 3600)], ofItemAtPath: urlB.path)
        let refB = try fileRef(for: urlB)

        let second = try await service.ingest(source: .codex, files: [refA, refB], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(second.processed, 1, "the new file must be ingested")
        XCTAssertEqual(second.skipped, 1, "the pre-existing unchanged file must still be skipped by the per-file gate")
        let hitsAfterSecond = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterSecond, 0, "a newly added file must bust the early-out even though the old file's FileRef alone is unchanged")
    }

    /// A file within any active gate window (quiet or cooldown) must never be covered
    /// by the early-out, even with an otherwise-identical aggregate: the safety valve
    /// exists precisely so a file that could flip from gated to eligible purely from
    /// elapsed wall-clock time is always re-evaluated by the real per-file gate.
    func testHotFileNeverEarlyOuts() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "hot.jsonl", userText: "hot content quailsaffron", assistantText: "ack quailsaffron", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let ref = try fileRef(for: url)

        // First pass: brand-new file, always ingests regardless of quietness.
        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(first.processed, 1)

        // Second pass, identical FileRef (file itself untouched), but mtime is "now" —
        // inside the quiet window. The safety valve must block the early-out so the
        // real quiet-gate (not a cached aggregate) is what decides the skip.
        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(second.skipped, 1)
        let hitsAfterSecond = await service.earlyOutHitCountForTesting
        XCTAssertEqual(hitsAfterSecond, 0, "a file inside the quiet/cooldown danger zone must never be covered by the aggregate early-out")
    }

    // MARK: - SearchIngestService: quiet-period gate

    func testIngestSkipsHotFileWithinQuietPeriod() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "hot.jsonl", userText: "first pass content lemursaffron", assistantText: "ack lemursaffron", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        // Back-date the initial mtime by an hour so the follow-up "now" mtime (below)
        // is guaranteed to differ, independent of how fast this test executes.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: url.path)
        let firstRef = try fileRef(for: url)

        // Establish an existing row so the second call is a re-ingest, not first-time.
        let first = try await service.ingest(source: .codex, files: [firstRef], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(first.processed, 1)

        // Mutate the file and bump mtime to "now" so it looks actively-changing.
        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"updated hot content ibexsulphur\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let hotRef = try fileRef(for: url)
        XCTAssertNotEqual(hotRef.mtime, firstRef.mtime, "sanity: mtime must have changed")

        // Re-run with a long quiet period: the hot (recently-modified) file must be
        // skipped, and its stale (pre-mutation) search row must be retained rather
        // than rewritten with the new (as-yet-unstable) content.
        let second = try await service.ingest(source: .codex, files: [hotRef], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(second.skipped, 1, "hot file within the quiet period must be skipped")
        XCTAssertEqual(second.processed, 0)
        let retryRequired = await service.requiresRetry(for: .codex)
        XCTAssertTrue(retryRequired,
                      "a time-gated file must keep a monitor retry obligation even when its fingerprint stays unchanged")
        let retryDueNow = await service.retryIsDue(for: .codex)
        XCTAssertFalse(retryDueNow, "the monitor must not spin while the quiet gate is still active")
        let retryDueAfterQuiet = await service.retryIsDue(
            for: .codex,
            now: Date().addingTimeInterval(3601)
        )
        XCTAssertTrue(retryDueAfterQuiet)

        let staleStillThere = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "lemursaffron", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(staleStillThere.count, 1, "stale row must be retained (not blown away) while the file is hot")

        let settled = try await service.ingest(
            source: .codex,
            files: [hotRef],
            toolIOEnabled: false,
            quietSeconds: 0,
            reingestCooldownOverride: 0
        )
        XCTAssertEqual(settled.processed, 1)
        let retryCleared = await service.requiresRetry(for: .codex)
        XCTAssertFalse(retryCleared,
                       "a successful retry must clear the monitor obligation")
    }

    func testIngestReindexesQuietFileAfterQuietPeriodElapses() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "quiet.jsonl", userText: "first pass content tapirumber", assistantText: "ack tapirumber", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let firstRef = try fileRef(for: url)

        let first = try await service.ingest(source: .codex, files: [firstRef], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(first.processed, 1)

        // Mutate the file, but set its mtime 2 hours in the past — simulating a session
        // that has gone quiet well beyond the quiet window.
        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"settled content quokkabramble\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let quietRef = try fileRef(for: url)
        XCTAssertNotEqual(quietRef.mtime, firstRef.mtime, "sanity: mtime must have changed")

        let second = try await service.ingest(source: .codex, files: [quietRef], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(second.processed, 1, "file quiet well beyond the window must be re-ingested")
        XCTAssertEqual(second.skipped, 0)

        let newContentMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "quokkabramble", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(newContentMatches.count, 1, "new content must be findable after the quiet file is re-ingested")
    }

    func testIngestNeverIngestedHotFileIsIngestedImmediately() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        // Fresh file, mtime "now" (hot), and — critically — no prior row in the DB at
        // all (simulating a fresh backfill). Even with a long quiet window, this must
        // be ingested immediately: the exemption exists so first-time indexing is
        // never delayed by the quiet gate.
        let url = try makeCodexFixture(named: "fresh.jsonl", userText: "brand new content ocelotginger", assistantText: "ack ocelotginger", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let ref = try fileRef(for: url)

        let progress = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 3600)
        XCTAssertEqual(progress.processed, 1, "never-ingested file must be ingested regardless of quietness")
        XCTAssertEqual(progress.skipped, 0)

        let matches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "ocelotginger", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(matches.count, 1, "fresh hot file's content must be immediately findable")
    }

    // MARK: - SearchIngestService: size-aware re-ingest cooldown

    func testReingestCooldownTiers() {
        // Small tier: strictly under 2MB gets no additional cooldown (quiet gate alone).
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 0), 0)
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 1_999_999), 0)

        // Medium tier: [2MB, 20MB) -> 15 minutes.
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 2_000_000), 15 * 60)
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 19_999_999), 15 * 60)

        // Large tier: >= 20MB -> 45 minutes.
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 20_000_000), 45 * 60)
        XCTAssertEqual(SearchIngestService.reingestCooldown(forFileSize: 500_000_000), 45 * 60)
    }

    func testReingestCooldownSkipsSecondReingestWithinOverrideWindow() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "cooldown.jsonl", userText: "first pass content nightjarumber", assistantText: "ack nightjarumber", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let firstRef = try fileRef(for: url)

        // Call 1: first-time ingest (no existing row) — always proceeds, unaffected by
        // the cooldown gate (which only applies to RE-ingest). This also writes the
        // persisted `session_search.updated_at` timestamp that now backs the cooldown.
        let first = try await service.ingest(source: .codex, files: [firstRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 3600)
        XCTAssertEqual(first.processed, 1)

        // Mutate the file and push mtime 2 hours into the past so it clears the quiet
        // gate (quietSeconds: 0 disables that gate entirely).
        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"updated content jackalvermillion\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let secondRef = try fileRef(for: url)
        XCTAssertNotEqual(secondRef.mtime, firstRef.mtime, "sanity: mtime must have changed")

        // Call 2: the first RE-ingest attempt for this path. Under the persisted
        // (DB-backed) cooldown, `session_search.updated_at` from call 1 is only
        // moments old, so this is blocked immediately — unlike the old in-memory
        // mechanism, there is no "first re-ingest this process run is free" grace
        // period, because the cooldown's clock started at the first successful
        // ingest, not at process/actor start.
        let second = try await service.ingest(source: .codex, files: [secondRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 3600)
        XCTAssertEqual(second.skipped, 1, "re-ingest within the cooldown window (measured from the first ingest's persisted timestamp) must be skipped")
        XCTAssertEqual(second.processed, 0)

        let staleStillThere = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "nightjarumber", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(staleStillThere.count, 1, "content from the first ingest must be retained while cooldown blocks the re-ingest")
    }

    func testReingestCooldownOverrideZeroAllowsImmediateReingest() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "cooldown-zero.jsonl", userText: "first pass content ptarmigancobalt", assistantText: "ack ptarmigancobalt", in: ingestTempDir)
        let service = SearchIngestService(db: db)
        let firstRef = try fileRef(for: url)

        let first = try await service.ingest(source: .codex, files: [firstRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 1)

        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"updated content flamingoazure\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let secondRef = try fileRef(for: url)
        XCTAssertNotEqual(secondRef.mtime, firstRef.mtime, "sanity: mtime must have changed")

        let second = try await service.ingest(source: .codex, files: [secondRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(second.processed, 1, "a zero-length cooldown override must not block re-ingest")
        XCTAssertEqual(second.skipped, 0)

        let newContentMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "flamingoazure", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(newContentMatches.count, 1, "new content must be findable after cooldown-override-0 re-ingest")
    }

    /// Pins the actual bug this cooldown mechanism was rewritten to fix: the old
    /// `lastReingestAt` map lived in the `SearchIngestService` actor's own memory, so it
    /// was wiped every time a fresh service instance was constructed — exactly what
    /// happens on every app relaunch. This test proves the cooldown now survives that:
    /// it is re-derived from `session_search.updated_at` (read fresh via
    /// `sessionSearchUpdatedAt` at the top of every `ingest` call), not carried in
    /// process/actor state.
    func testReingestCooldownPersistsAcrossServiceInstances() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "cooldown-persist.jsonl", userText: "first pass content wombatsienna", assistantText: "ack wombatsienna", in: ingestTempDir)

        // Instance 1 performs the first-time ingest, writing `session_search.updated_at`.
        let serviceOne = SearchIngestService(db: db)
        let firstRef = try fileRef(for: url)
        let first = try await serviceOne.ingest(source: .codex, files: [firstRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 3600)
        XCTAssertEqual(first.processed, 1)

        // Mutate the file and push mtime 2 hours into the past so it clears the quiet
        // gate entirely (quietSeconds: 0) and looks like a settled, changed file.
        try "{\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"updated content coyotebergamot\"}]}}\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let secondRef = try fileRef(for: url)
        XCTAssertNotEqual(secondRef.mtime, firstRef.mtime, "sanity: mtime must have changed")

        // Brand-new SearchIngestService actor, same underlying DB — simulates the
        // service being torn down and reconstructed across an app relaunch. It has no
        // in-memory state whatsoever; the cooldown must be honored purely from the
        // DB-persisted `updated_at` written by instance 1.
        let serviceTwo = SearchIngestService(db: db)
        let blocked = try await serviceTwo.ingest(source: .codex, files: [secondRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 3600)
        XCTAssertEqual(blocked.skipped, 1, "a fresh service instance must still honor the cooldown recorded by a prior instance")
        XCTAssertEqual(blocked.processed, 0)

        let staleStillThere = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "wombatsienna", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(staleStillThere.count, 1, "content from instance 1's ingest must be retained while the cross-instance cooldown blocks the re-ingest")

        // A third, also-fresh instance with cooldown override 0 must re-ingest
        // immediately: proves the block above is cooldown-driven, not a stuck gate.
        let serviceThree = SearchIngestService(db: db)
        let allowed = try await serviceThree.ingest(source: .codex, files: [secondRef], toolIOEnabled: false, quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(allowed.processed, 1, "cooldown override 0 on yet another fresh instance must allow immediate re-ingest")
        XCTAssertEqual(allowed.skipped, 0)

        let newContentMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "coyotebergamot", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(newContentMatches.count, 1, "new content must be findable once the override-0 instance re-ingests")
    }

    // MARK: - SearchIngestService: tool-IO retention prune

    func testIngestPrunesOldToolIORowsBeyondBytesCap() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let now = Int64(Date().timeIntervalSince1970)
        let oldTS = now - Int64(FeatureFlags.toolIOIndexRecentDays + 5) * 24 * 60 * 60
        let recentTS = now

        // Seed two old tool-IO rows and one recent row directly (bypassing the
        // ingest loop's own recency gate, which only writes tool-IO for sessions
        // whose refTS is within the recent window). This isolates the prune step
        // under test from the ingest recency gate.
        try await db.begin()
        try await db.upsertFile(path: "/tmp/old1.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "old1", source: "codex", path: "/tmp/old1.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "old1", source: "codex", mtime: 1, size: 10, text: "old one")
        try await db.upsertSessionToolIO(sessionID: "old1", source: "codex", mtime: 1, size: 10, refTS: oldTS, text: String(repeating: "x", count: 5_000))

        try await db.upsertFile(path: "/tmp/old2.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "old2", source: "codex", path: "/tmp/old2.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "old2", source: "codex", mtime: 1, size: 10, text: "old two")
        try await db.upsertSessionToolIO(sessionID: "old2", source: "codex", mtime: 1, size: 10, refTS: oldTS, text: String(repeating: "y", count: 5_000))

        try await db.upsertFile(path: "/tmp/recent.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "recent", source: "codex", path: "/tmp/recent.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "recent", source: "codex", mtime: 1, size: 10, text: "recent one")
        try await db.upsertSessionToolIO(sessionID: "recent", source: "codex", mtime: 1, size: 10, refTS: recentTS, text: String(repeating: "z", count: 5_000))
        try await db.commit()

        let idsBefore = try await db.toolIOSessionIDs(sources: ["codex"])
        XCTAssertEqual(Set(idsBefore), ["old1", "old2", "recent"], "sanity: all three seeded rows present before prune")

        // A single empty-files ingest run with toolIOEnabled + a tiny cap should
        // trigger the retention prune as its post-loop step, evicting old rows
        // (oldest ref_ts first) until under cap, while leaving the recent row alone.
        let service = SearchIngestService(db: db)
        _ = try await service.ingest(
            source: .codex,
            files: [],
            toolIOEnabled: true,
            toolIOOldBytesCap: 1
        )

        let idsAfter = try await db.toolIOSessionIDs(sources: ["codex"])
        XCTAssertFalse(idsAfter.contains("old1"), "old row must be pruned once old-bytes exceed the cap")
        XCTAssertFalse(idsAfter.contains("old2"), "old row must be pruned once old-bytes exceed the cap")
        XCTAssertTrue(idsAfter.contains("recent"), "recent row must survive the prune regardless of cap")
    }

    func testIngestSkipsPruneWhenToolIODisabled() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let oldTS = Int64(Date().timeIntervalSince1970) - Int64(FeatureFlags.toolIOIndexRecentDays + 5) * 24 * 60 * 60

        try await db.begin()
        try await db.upsertFile(path: "/tmp/old1.jsonl", mtime: 1, size: 10, source: "codex")
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "old1", source: "codex", path: "/tmp/old1.jsonl", mtime: 1))
        try await db.upsertSessionSearch(sessionID: "old1", source: "codex", mtime: 1, size: 10, text: "old one")
        try await db.upsertSessionToolIO(sessionID: "old1", source: "codex", mtime: 1, size: 10, refTS: oldTS, text: String(repeating: "x", count: 5_000))
        try await db.commit()

        let service = SearchIngestService(db: db)
        _ = try await service.ingest(
            source: .codex,
            files: [],
            toolIOEnabled: false,
            toolIOOldBytesCap: 1
        )

        let idsAfter = try await db.toolIOSessionIDs(sources: ["codex"])
        XCTAssertTrue(idsAfter.contains("old1"), "prune must not run at all when tool-IO indexing is disabled")
    }

    // MARK: - SearchIngestService: toolIO-window skip gate (old cohort)

    /// The skip-gate must not demand a `session_tool_io` row from a file whose refTS
    /// falls outside `toolIOIndexRecentDays` — the ingest loop itself (`ingestFile`)
    /// deliberately never writes a tool-IO row for such a file (see the `refTS >=
    /// toolIOCutoffTS` guard around the `toolIOText` computation), so requiring one at
    /// the gate makes an old-cohort file permanently un-skippable: every ingest kick
    /// re-parses it forever. This pins the fix.
    func testOldCohortSkipsWithoutToolIORow() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let oldDays = FeatureFlags.toolIOIndexRecentDays + 5
        let oldDate = Date().addingTimeInterval(-Double(oldDays) * 24 * 60 * 60)
        let iso = ISO8601DateFormatter.init()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoTimestamp = iso.string(from: oldDate)

        let url = try makeCodexFixture(named: "old-cohort.jsonl", userText: "ancient content narwhalpewter", assistantText: "ack narwhalpewter", in: ingestTempDir, isoTimestamp: isoTimestamp)
        let service = SearchIngestService(db: db)
        let ref = try fileRef(for: url)

        // First ingest: toolIOEnabled true, but the session's refTS is outside the
        // recent window, so `ingestFile` must produce a search row and deliberately
        // NO tool-IO row.
        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: true, quietSeconds: 0)
        XCTAssertEqual(first.processed, 1)

        let hasSearchRow = try await db.hasSearchData(sources: ["codex"])
        XCTAssertTrue(hasSearchRow, "sanity: old-cohort file must still get a search row")

        let toolIOReady = try await db.fetchToolIOReadyPaths(for: "codex")
        XCTAssertFalse(toolIOReady.contains(url.path), "sanity: old-cohort file must NOT receive a tool-IO row (outside the recency window)")

        // Second ingest, identical file: must be skipped, not re-ingested forever
        // waiting for a tool-IO row that will never come.
        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: true, quietSeconds: 0)
        XCTAssertEqual(second.skipped, 1, "old-cohort file (outside the toolIO window) must be skipped even though it has no session_tool_io row")
        XCTAssertEqual(second.processed, 0)
    }

    /// Inverse pin: a file INSIDE the toolIO window that legitimately has no toolIO row
    /// yet (e.g. the toolIO preference was off during its first ingest, then later
    /// turned on) must still re-ingest exactly once to backfill that row. The new
    /// "outside window" exemption must not accidentally swallow this case.
    func testRecentFileWithoutToolIORowReingestsToGainIt() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoTimestamp = iso.string(from: Date())

        let url = try makeCodexFixture(named: "recent-no-toolio.jsonl", userText: "fresh content ospreyvelvet", assistantText: "ack ospreyvelvet", in: ingestTempDir, isoTimestamp: isoTimestamp)
        let service = SearchIngestService(db: db)
        let ref = try fileRef(for: url)

        // First ingest with toolIO disabled: search row only, no tool-IO row, even
        // though this file's refTS is well within the recent window.
        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false, quietSeconds: 0)
        XCTAssertEqual(first.processed, 1)

        let toolIOReadyBefore = try await db.fetchToolIOReadyPaths(for: "codex")
        XCTAssertFalse(toolIOReadyBefore.contains(url.path), "sanity: no tool-IO row yet (toolIO was disabled on first ingest)")

        // Second ingest, same unchanged file, toolIO now enabled: must re-ingest (not
        // skip) so the file gains its tool-IO row.
        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: true, quietSeconds: 0)
        XCTAssertEqual(second.processed, 1, "recent file missing its tool-IO row must re-ingest to gain it, not be skipped")
        XCTAssertEqual(second.skipped, 0)

        let toolIOReadyAfter = try await db.fetchToolIOReadyPaths(for: "codex")
        XCTAssertTrue(toolIOReadyAfter.contains(url.path), "file must now have a tool-IO row")
    }

    func testOldSearchFormatMigrationBypassesQuietAndCooldownAfterServiceRestart() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "old-search-format.jsonl",
                                       userText: "before version migration lynxcerulean",
                                       assistantText: "ack lynxcerulean",
                                       in: ingestTempDir,
                                       isoTimestamp: currentISOTimestamp())
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let oldRef = try fileRef(for: url)
        let first = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [oldRef], toolIOEnabled: false,
            quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 1)

        let sessionID = try XCTUnwrap(SessionIndexer().parseFileFull(at: url)?.id)
        try makeCodexFixture(named: url.lastPathComponent,
                             userText: "after migration otterindigo",
                             assistantText: "ack otterindigo",
                             in: ingestTempDir,
                             isoTimestamp: currentISOTimestamp())
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let hotRef = try fileRef(for: url)
        XCTAssertNotEqual(hotRef.mtime, oldRef.mtime, "sanity: source changed after the first ingest")

        try await db.begin()
        try await db.upsertSessionSearch(sessionID: sessionID, source: "codex",
                                         mtime: oldRef.mtime, size: oldRef.size,
                                         text: "old-format lynxcerulean",
                                         formatVersion: FeatureFlags.sessionSearchFormatVersion - 1)
        try await db.commit()

        // A fresh actor models app restart: the format migration must still outrank both
        // the hot-file quiet period and the persisted search-row cooldown.
        let restarted = SearchIngestService(db: db)
        let migrated = try await restarted.ingest(
            source: .codex, files: [hotRef], toolIOEnabled: false,
            quietSeconds: 3600, reingestCooldownOverride: 3600)
        XCTAssertEqual(migrated.processed, 1, "old search format must be rebuilt through both time gates")
        XCTAssertEqual(migrated.skipped, 0)

        let currentReady = try await db.fetchSearchReadyPaths(for: "codex")
        XCTAssertTrue(currentReady.contains(url.path), "successful migration must write the current search format")
        let oldMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "lynxcerulean", includeSystemProbes: true, limit: 10)
        let newMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "otterindigo", includeSystemProbes: true, limit: 10)
        XCTAssertTrue(oldMatches.isEmpty, "old content must be replaced during migration")
        XCTAssertEqual(newMatches, [sessionID], "new source content must be indexed during migration")
    }

    func testRecentMissingAndOldToolIOFormatsBackfillAfterServiceRestart() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let timestamp = currentISOTimestamp()
        let missingURL = try makeCodexFixture(named: "missing-toolio.jsonl",
                                              userText: "recent missing tool io ibisblue",
                                              assistantText: "ack ibisblue",
                                              in: ingestTempDir,
                                              isoTimestamp: timestamp)
        let oldURL = try makeCodexFixture(named: "old-toolio.jsonl",
                                          userText: "recent old tool io heronumber",
                                          assistantText: "ack heronumber",
                                          in: ingestTempDir,
                                          isoTimestamp: timestamp)
        let missingRef = try fileRef(for: missingURL)
        let oldRef = try fileRef(for: oldURL)
        let first = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [missingRef, oldRef], toolIOEnabled: false,
            quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(first.processed, 2)

        let oldSessionID = try XCTUnwrap(SessionIndexer().parseFileFull(at: oldURL)?.id)
        try await db.begin()
        try await db.upsertSessionToolIO(
            sessionID: oldSessionID, source: "codex", mtime: oldRef.mtime, size: oldRef.size,
            refTS: Int64(Date().timeIntervalSince1970), text: "old tool io format",
            formatVersion: FeatureFlags.sessionToolIOFormatVersion - 1)
        try await db.commit()

        let oldVersionPaths = try await db.fetchToolIOReadyPaths(
            for: "codex", formatVersion: FeatureFlags.sessionToolIOFormatVersion - 1)
        let currentBefore = try await db.fetchToolIOReadyPaths(for: "codex")
        XCTAssertTrue(oldVersionPaths.contains(oldURL.path), "sanity: old-version tool-IO row is present")
        XCTAssertFalse(currentBefore.contains(missingURL.path), "sanity: the second path has no tool-IO row")

        // Both sessions are recent, so missing or obsolete tool-IO format is a required
        // migration and must bypass the quiet/cooldown windows on the new service actor.
        let restarted = SearchIngestService(db: db)
        let backfilled = try await restarted.ingest(
            source: .codex, files: [missingRef, oldRef], toolIOEnabled: true,
            quietSeconds: 3600, reingestCooldownOverride: 3600)
        XCTAssertEqual(backfilled.processed, 2, "recent missing/old tool-IO rows must be rebuilt")
        XCTAssertEqual(backfilled.skipped, 0)

        let currentAfter = try await db.fetchToolIOReadyPaths(for: "codex")
        let oldAfter = try await db.fetchToolIOReadyPaths(
            for: "codex", formatVersion: FeatureFlags.sessionToolIOFormatVersion - 1)
        XCTAssertTrue(currentAfter.contains(missingURL.path))
        XCTAssertTrue(currentAfter.contains(oldURL.path))
        XCTAssertFalse(oldAfter.contains(oldURL.path), "backfill must replace the old format version")
    }

    func testFailedSearchFormatMigrationStaysPendingUntilSourceIsFixed() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "retry-search-migration.jsonl",
                                       userText: "before failure retry walruscopper",
                                       assistantText: "ack walruscopper",
                                       in: ingestTempDir,
                                       isoTimestamp: currentISOTimestamp())
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: url.path)
        let originalRef = try fileRef(for: url)
        let initial = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [originalRef], toolIOEnabled: false,
            quietSeconds: 0, reingestCooldownOverride: 0)
        XCTAssertEqual(initial.processed, 1)
        let sessionID = try XCTUnwrap(SessionIndexer().parseFileFull(at: url)?.id)

        try await db.begin()
        try await db.upsertSessionSearch(
            sessionID: sessionID, source: "codex", mtime: originalRef.mtime, size: originalRef.size,
            text: "old-format walruscopper",
            formatVersion: FeatureFlags.sessionSearchFormatVersion - 1)
        try await db.commit()

        try "not valid json\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let malformedRef = try fileRef(for: url)
        let failed = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [malformedRef], toolIOEnabled: false,
            quietSeconds: 3600, reingestCooldownOverride: 3600)
        XCTAssertEqual(failed.processed, 0)
        XCTAssertEqual(failed.skipped, 1, "malformed source must fail the required migration")

        let cutoff = Int64(Date().addingTimeInterval(-Double(FeatureFlags.toolIOIndexRecentDays) * 86_400).timeIntervalSince1970)
        let pendingAfterFailure = try await db.requiredSearchMigrations(
            source: "codex", includeToolIO: false, toolIOCutoff: cutoff)
        XCTAssertTrue(pendingAfterFailure.paths.contains(url.path), "failed migration must remain pending")

        try makeCodexFixture(named: url.lastPathComponent,
                             userText: "fixed retry narwhalplum",
                             assistantText: "ack narwhalplum",
                             in: ingestTempDir,
                             isoTimestamp: currentISOTimestamp())
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let fixedRef = try fileRef(for: url)
        let retried = try await SearchIngestService(db: db).ingest(
            source: .codex, files: [fixedRef], toolIOEnabled: false,
            quietSeconds: 3600, reingestCooldownOverride: 3600)
        XCTAssertEqual(retried.processed, 1, "fixed source must retry without waiting out either gate")

        let pendingAfterRetry = try await db.requiredSearchMigrations(
            source: "codex", includeToolIO: false, toolIOCutoff: cutoff)
        XCTAssertFalse(pendingAfterRetry.paths.contains(url.path), "successful retry must clear the migration obligation")
        let newMatches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "narwhalplum", includeSystemProbes: true, limit: 10)
        XCTAssertEqual(newMatches, [sessionID])
    }

    func testIngestSkipsUnchangedIncompleteTranscriptAndRetriesSameSizeRepair() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let url = try makeCodexFixture(named: "unchanged-incomplete.jsonl",
                                       userText: "repaired fixture",
                                       assistantText: "response",
                                       in: ingestTempDir,
                                       isoTimestamp: currentISOTimestamp())
        let metadata = try XCTUnwrap(SessionIndexer().parseFileFull(at: url))
        let modificationDate = Date(timeIntervalSince1970: 1_720_000_000)

        func rewriteFirstByte(_ byte: UInt8) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data([byte]))
            try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
        }
        try rewriteFirstByte(0x21) // An invalid leading character.
        let baseline = try fileRef(for: url)
        let ref = SearchIngestService.FileRef(path: baseline.path, mtime: baseline.mtime,
                                              size: baseline.size, metadata: metadata)
        let service = SearchIngestService(db: db)
        let first = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false)
        XCTAssertEqual(first.processed, 0)
        XCTAssertEqual(first.unchangedIncomplete, 0)

        let second = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false)
        XCTAssertEqual(second.processed, 0)
        XCTAssertEqual(second.unchangedIncomplete, 1)

        try rewriteFirstByte(0x7B) // Restore the opening brace with the same size and mtime.
        let repaired = try fileRef(for: url)
        XCTAssertEqual(repaired.size, ref.size)
        XCTAssertEqual(repaired.mtime, ref.mtime)
        let third = try await service.ingest(source: .codex, files: [ref], toolIOEnabled: false)
        XCTAssertEqual(third.processed, 1)
        XCTAssertEqual(third.unchangedIncomplete, 0)
    }

    // MARK: - SearchIngestCoordinator (pure single-flight + coalesce state machine)

    func testIdleOnlyRetryDoesNotQueuePreflightButProviderUpdateDoes() {
        var coordinator = SearchIngestCoordinator()

        XCTAssertEqual(coordinator.request(source: .codex, onlyIfIdle: true), .startNow)
        XCTAssertEqual(coordinator.request(source: .codex, onlyIfIdle: true), .alreadyInFlight)
        XCTAssertFalse(coordinator.finish(source: .codex))

        XCTAssertEqual(coordinator.request(source: .codex, onlyIfIdle: true), .startNow)
        XCTAssertEqual(coordinator.request(source: .codex), .coalesced)
        XCTAssertEqual(coordinator.request(source: .codex, onlyIfIdle: true), .alreadyInFlight)
        XCTAssertTrue(coordinator.finish(source: .codex), "a provider update still earns a follow-up")
        XCTAssertFalse(coordinator.finish(source: .codex))
    }

    func testCoordinatorStartsImmediatelyWhenIdle() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)
    }

    func testCoordinatorCoalescesRequestWhileInFlight() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)

        // A second request while the first is still running must coalesce, not start
        // a second overlapping run.
        XCTAssertEqual(coordinator.request(source: .codex), .coalesced)
        XCTAssertTrue(coordinator.isInFlight(source: .codex))
    }

    func testCoordinatorBurstOfRequestsCoalescesToExactlyOneFollowUp() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)

        // A burst of N requests while in flight must still yield exactly one follow-up,
        // not N follow-ups.
        for _ in 0..<5 {
            XCTAssertEqual(coordinator.request(source: .codex), .coalesced)
        }

        XCTAssertTrue(coordinator.finish(source: .codex), "a coalesced request must trigger exactly one follow-up run")
        XCTAssertTrue(coordinator.isInFlight(source: .codex), "the same tracked task owns the follow-up, so the source must remain in flight")

        // A request during that follow-up must coalesce into the same tracked task rather
        // than opening an overlap window and replacing its cancellation handle.
        XCTAssertEqual(coordinator.request(source: .codex), .coalesced)
        XCTAssertTrue(coordinator.finish(source: .codex), "a request during the follow-up schedules one final pass on the same task")
        XCTAssertFalse(coordinator.finish(source: .codex), "no further requests arrived during the follow-up run")
    }

    func testTrackedCoordinatorCancelsOriginalTaskAfterCoalescedKickAndOwnerDeinit() async throws {
        let ownerDeallocated = expectation(description: "owner deallocated")
        let originalStarted = expectation(description: "original operation started")
        let originalCancelled = expectation(description: "original operation cancelled")
        let followerStarted = expectation(description: "coalesced follower did not start")
        followerStarted.isInverted = true

        let coordinator = SearchIngestCoordinatorBox()
        var owner: SearchIngestLifecycleTestOwner? = SearchIngestLifecycleTestOwner(
            coordinator: coordinator,
            onDeinit: { ownerDeallocated.fulfill() }
        )
        weak var weakOwner = owner

        let firstKick = try XCTUnwrap(owner).kick(source: .codex) {
            originalStarted.fulfill()
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch is CancellationError {
                originalCancelled.fulfill()
            } catch {
                // Task.sleep only throws CancellationError; leave the cancellation
                // expectation unfulfilled so the test reports the lifecycle failure.
            }
        }
        let firstDecision = await firstKick.value
        XCTAssertEqual(firstDecision, .startNow)
        await fulfillment(of: [originalStarted], timeout: 2)

        let followerKick = try XCTUnwrap(owner).kick(source: .codex) {
            followerStarted.fulfill()
        }
        let followerDecision = await followerKick.value
        XCTAssertEqual(followerDecision, .coalesced)

        owner = nil
        XCTAssertNil(weakOwner, "the blocked ingest must not retain its lifecycle owner")
        await fulfillment(of: [ownerDeallocated, originalCancelled, followerStarted], timeout: 2)
    }

    func testCoordinatorFinishWithoutPendingReportsNoFollowUp() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)
        XCTAssertFalse(coordinator.finish(source: .codex), "no coalesced request arrived, so no follow-up is owed")
        XCTAssertFalse(coordinator.isInFlight(source: .codex))
    }

    func testCoordinatorTracksSourcesIndependently() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)
        // A different source must not be affected by codex's in-flight state.
        XCTAssertEqual(coordinator.request(source: .claude), .startNow)
        XCTAssertTrue(coordinator.isInFlight(source: .codex))
        XCTAssertTrue(coordinator.isInFlight(source: .claude))
    }

    func testCoordinatorAllowsRestartAfterCleanFinish() {
        var coordinator = SearchIngestCoordinator()
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)
        XCTAssertFalse(coordinator.finish(source: .codex))
        // A brand-new request after a clean finish (no coalescing) starts immediately again.
        XCTAssertEqual(coordinator.request(source: .codex), .startNow)
    }

    // MARK: - UnifiedSessionIndexer.SessionListFingerprint (E4 kickSearchIngest skip-gate)

    /// `performProviderRefresh` gates `kickSearchIngest` on this fingerprint being
    /// unchanged before vs. after a refresh's wait loop (see
    /// `UnifiedSessionIndexer.performProviderRefresh`). The indexer itself is not
    /// practically unit-testable in isolation (it owns and drives the provider catalog),
    /// so these tests exercise the actual decision-bearing unit directly:
    /// the fingerprint's equality semantics over `Session` fixtures built the same way
    /// `currentSessions(for:)` would see them.
    private func makeFingerprintSession(id: String,
                                        source: SessionSource = .codex,
                                        endTime: Date?,
                                        sizeBytes: Int?,
                                        eventCount: Int = 1) -> Session {
        let path = source == .opencode ? "/tmp/opencode.db" : "/tmp/\(id).jsonl"
        return Session(id: id, source: source, startTime: nil, endTime: endTime, model: nil,
                filePath: path, fileSizeBytes: sizeBytes, eventCount: eventCount, events: [],
                cwd: nil, repoName: nil, lightweightTitle: id)
    }

    func testFingerprintEqualForIdenticalSessionLists() {
        let end = Date(timeIntervalSince1970: 1_000_000)
        let before = [
            makeFingerprintSession(id: "a", endTime: end, sizeBytes: 100),
            makeFingerprintSession(id: "b", endTime: end.addingTimeInterval(-10), sizeBytes: 200)
        ]
        let after = [
            makeFingerprintSession(id: "a", endTime: end, sizeBytes: 100),
            makeFingerprintSession(id: "b", endTime: end.addingTimeInterval(-10), sizeBytes: 200)
        ]

        let fpBefore = UnifiedSessionIndexer.SessionListFingerprint(sessions: before)
        let fpAfter = UnifiedSessionIndexer.SessionListFingerprint(sessions: after)
        XCTAssertEqual(fpBefore, fpAfter, "an unchanged session list must produce an equal fingerprint, so kickSearchIngest is skipped for a no-op refresh")
    }

    func testFingerprintChangesWhenSessionAdded() {
        let end = Date(timeIntervalSince1970: 1_000_000)
        let before = [makeFingerprintSession(id: "a", endTime: end, sizeBytes: 100)]
        let after = [
            makeFingerprintSession(id: "a", endTime: end, sizeBytes: 100),
            makeFingerprintSession(id: "c", endTime: end.addingTimeInterval(5), sizeBytes: 50)
        ]

        let fpBefore = UnifiedSessionIndexer.SessionListFingerprint(sessions: before)
        let fpAfter = UnifiedSessionIndexer.SessionListFingerprint(sessions: after)
        XCTAssertNotEqual(fpBefore, fpAfter, "a newly discovered session must change the fingerprint so kickSearchIngest is NOT skipped")
    }

    func testFingerprintChangesWhenExistingSessionGrows() {
        // Same session count, but the file grew (size) and got a newer endTime — the
        // common "session still being appended to" case a refresh must not treat as
        // a no-op.
        let before = [makeFingerprintSession(id: "a", endTime: Date(timeIntervalSince1970: 1_000_000), sizeBytes: 100)]
        let after = [makeFingerprintSession(id: "a", endTime: Date(timeIntervalSince1970: 1_000_100), sizeBytes: 5_000)]

        let fpBefore = UnifiedSessionIndexer.SessionListFingerprint(sessions: before)
        let fpAfter = UnifiedSessionIndexer.SessionListFingerprint(sessions: after)
        XCTAssertNotEqual(fpBefore, fpAfter, "a grown/updated session must change the fingerprint so kickSearchIngest is NOT skipped")
    }

    func testFingerprintChangesWhenOlderSharedDatabaseSessionUpdates() {
        let newest = makeFingerprintSession(id: "newest", source: .opencode,
                                            endTime: Date(timeIntervalSince1970: 2_000),
                                            sizeBytes: nil)
        let older = makeFingerprintSession(id: "older", source: .opencode,
                                           endTime: Date(timeIntervalSince1970: 1_000),
                                           sizeBytes: nil)
        let changedOlder = makeFingerprintSession(id: "older", source: .opencode,
                                                  endTime: Date(timeIntervalSince1970: 1_100),
                                                  sizeBytes: nil,
                                                  eventCount: 2)

        XCTAssertNotEqual(
            UnifiedSessionIndexer.SessionListFingerprint(sessions: [newest, older]),
            UnifiedSessionIndexer.SessionListFingerprint(sessions: [newest, changedOlder]),
            "a non-newest identity revision must kick ingest even when count, file sizes, and max end time are unchanged"
        )
    }

    func testFingerprintStableAcrossSessionOrdering() {
        // `currentSessions(for:)` ordering is not guaranteed to be stable across two
        // reads of the same underlying `allSessions` array in every provider indexer;
        // the fingerprint must not spuriously differ purely from list order.
        let s1 = makeFingerprintSession(id: "a", endTime: Date(timeIntervalSince1970: 1_000_000), sizeBytes: 100)
        let s2 = makeFingerprintSession(id: "b", endTime: Date(timeIntervalSince1970: 1_000_050), sizeBytes: 200)

        let fpForward = UnifiedSessionIndexer.SessionListFingerprint(sessions: [s1, s2])
        let fpReversed = UnifiedSessionIndexer.SessionListFingerprint(sessions: [s2, s1])
        XCTAssertEqual(fpForward, fpReversed, "fingerprint must be order-independent (count/total-size/max-endTime), matching how currentSessions(for:) is compared before/after the wait loop")
    }

    func testFingerprintEqualForEmptyLists() {
        let fpBefore = UnifiedSessionIndexer.SessionListFingerprint(sessions: [])
        let fpAfter = UnifiedSessionIndexer.SessionListFingerprint(sessions: [])
        XCTAssertEqual(fpBefore, fpAfter, "two empty session lists (e.g. a disabled/never-populated source) must compare equal")
    }

    func testFingerprintChangesWhenIdentityReadRecoversToAuthoritativeEmpty() {
        let failedRead = UnifiedSessionIndexer.SessionListFingerprint(
            sessions: [],
            identitySnapshot: nil
        )
        let authoritativeEmpty = UnifiedSessionIndexer.SessionListFingerprint(
            sessions: [],
            identitySnapshot: .empty
        )

        XCTAssertNotEqual(failedRead, authoritativeEmpty,
                          "nil-to-empty identity recovery must kick ingest so stale rows are reconciled")
    }

    // MARK: - Path-backed live authority (DSH)

    /// Same id/count/size/end but a v2->v3 selected-generation move must compare
    /// unequal: the fingerprint carries sorted standardized path identity for
    /// ordinary/path-backed sessions.
    func testFingerprintChangesWhenDSHSelectedPathChanges() {
        let end = Date(timeIntervalSince1970: 1_000_000)
        func makeDSHSession(path: String) -> Session {
            Session(id: "dsh-1", source: .deepseekHarness, startTime: nil, endTime: end,
                    model: nil, filePath: path, fileSizeBytes: 100, eventCount: 1, events: [],
                    cwd: nil, repoName: nil, lightweightTitle: "dsh-1")
        }
        let v2 = makeDSHSession(path: "/tmp/dsh-live/proj/sess/session.v2.jsonl")
        let v3 = makeDSHSession(path: "/tmp/dsh-live/proj/sess/session.v3.jsonl")

        let fpV2 = UnifiedSessionIndexer.SessionListFingerprint(sessions: [v2])
        let fpV3 = UnifiedSessionIndexer.SessionListFingerprint(sessions: [v3])
        XCTAssertNotEqual(fpV2, fpV3,
                          "same id/count/size/end with a v2->v3 selected path change must compare unequal")
    }

    /// Unknown (nil) vs authoritative-empty live snapshots must compare unequal so
    /// nil->empty recovery kicks ingest and reconciles stale live rows.
    func testFingerprintChangesWhenLivePathReadRecoversToAuthoritativeEmpty() {
        let failedRead = UnifiedSessionIndexer.SessionListFingerprint(
            sessions: [],
            livePathSnapshot: nil
        )
        let authoritativeEmpty = UnifiedSessionIndexer.SessionListFingerprint(
            sessions: [],
            livePathSnapshot: []
        )

        XCTAssertNotEqual(failedRead, authoritativeEmpty,
                          "nil-to-empty live-path recovery must kick ingest so stale live rows are reconciled")
    }

    /// Ingest a live path with authoritative {live}, then authoritative empty:
    /// the live session's files/meta/search rows must be removed.
    func testAuthoritativeEmptyLivePathsRemoveLiveRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "live.jsonl", userText: "live content wombatquartz", assistantText: "ack wombatquartz", in: ingestTempDir)
        let ref = try fileRef(for: url)
        let live: Set<String> = [ref.path]

        let service = SearchIngestService(db: db)
        let first = try await service.ingest(
            source: .codex,
            files: [ref],
            toolIOEnabled: false,
            quietSeconds: 0,
            reingestCooldownOverride: 0,
            livePathAuthority: .authoritative(live)
        )
        XCTAssertEqual(first.processed, 1)
        let hasDataAfterFirst = try await db.hasSearchData(sources: ["codex"])
        XCTAssertTrue(hasDataAfterFirst, "sanity: live ingest must populate search rows")
        let ownedAfterFirst = try await db.searchLivePaths(source: "codex")
        XCTAssertEqual(ownedAfterFirst, live)

        _ = try await service.ingest(
            source: .codex,
            files: [],
            toolIOEnabled: false,
            livePathAuthority: .authoritative([])
        )

        let hasDataAfterEmpty = try await db.hasSearchData(sources: ["codex"])
        XCTAssertFalse(hasDataAfterEmpty,
                       "authoritative empty must remove the live session's search rows")
        let filesCount = try await db.rowCountForTesting(table: "files", source: "codex")
        XCTAssertEqual(filesCount, 0)
        let metaCount = try await db.rowCountForTesting(table: "session_meta", source: "codex")
        XCTAssertEqual(metaCount, 0)
        let ownedAfterEmpty = try await db.searchLivePaths(source: "codex")
        XCTAssertEqual(ownedAfterEmpty, [],
                       "authoritative empty must be persisted as the new ownership")
    }

    /// Unknown authority may run but must preserve rows and ownership state and
    /// delete nothing.
    func testUnknownLivePathAuthorityPreservesRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "live.jsonl", userText: "live content quokkafeldspar", assistantText: "ack quokkafeldspar", in: ingestTempDir)
        let ref = try fileRef(for: url)
        let live: Set<String> = [ref.path]

        let service = SearchIngestService(db: db)
        let first = try await service.ingest(
            source: .codex,
            files: [ref],
            toolIOEnabled: false,
            quietSeconds: 0,
            reingestCooldownOverride: 0,
            livePathAuthority: .authoritative(live)
        )
        XCTAssertEqual(first.processed, 1)

        _ = try await service.ingest(
            source: .codex,
            files: [],
            toolIOEnabled: false,
            livePathAuthority: .unknown
        )

        let hasDataAfterUnknown = try await db.hasSearchData(sources: ["codex"])
        XCTAssertTrue(hasDataAfterUnknown,
                      "unknown authority must preserve rows")
        let unknownFilesCount = try await db.rowCountForTesting(table: "files", source: "codex")
        XCTAssertEqual(unknownFilesCount, 1)
        let unknownMetaCount = try await db.rowCountForTesting(table: "session_meta", source: "codex")
        XCTAssertEqual(unknownMetaCount, 1)
        let ownedAfterUnknown = try await db.searchLivePaths(source: "codex")
        XCTAssertEqual(ownedAfterUnknown, live,
                       "unknown authority must preserve ownership state")
    }

    /// The same session re-ingested at an archive path while the authoritative live
    /// set still owns the old live path: authoritative empty must remove the old
    /// live file ownership but preserve the archive files/meta/search rows.
    func testAuthoritativeEmptyPreservesArchiveRows() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let url = try makeCodexFixture(named: "live.jsonl", userText: "live content archivesable wombatquartz", assistantText: "ack wombatquartz", in: ingestTempDir)
        let ref = try fileRef(for: url)
        let live: Set<String> = [ref.path]
        let sessionID = try XCTUnwrap(SessionIndexer().parseFileFull(at: url)?.id)

        let service = SearchIngestService(db: db)
        let first = try await service.ingest(
            source: .codex,
            files: [ref],
            toolIOEnabled: false,
            quietSeconds: 0,
            reingestCooldownOverride: 0,
            livePathAuthority: .authoritative(live)
        )
        XCTAssertEqual(first.processed, 1)

        // Simulate the archive pin re-ingest: the same session now lives at an
        // archive path (archive FileRefs are never members of the authoritative
        // live set). The meta row is re-keyed to the archive path while the old
        // live `files` row is still owned by the live set.
        let archivePath = ingestTempDir.appendingPathComponent("archive-s1.jsonl").path
        let allMeta = try await db.fetchSessionMeta(for: "codex")
        let stored = try XCTUnwrap(allMeta.first { $0.sessionID == sessionID })
        let archivedMeta = SessionMetaRow(
            sessionID: stored.sessionID,
            source: stored.source,
            path: archivePath,
            mtime: stored.mtime,
            size: stored.size,
            startTS: stored.startTS,
            endTS: stored.endTS,
            model: stored.model,
            cwd: stored.cwd,
            repo: stored.repo,
            title: stored.title,
            codexInternalSessionID: stored.codexInternalSessionID,
            isHousekeeping: stored.isHousekeeping,
            messages: stored.messages,
            commands: stored.commands,
            parentSessionID: stored.parentSessionID,
            subagentType: stored.subagentType,
            customTitle: stored.customTitle
        )
        try await db.begin()
        try await db.upsertFile(path: archivePath, mtime: ref.mtime, size: ref.size, source: "codex")
        try await db.upsertSessionMeta(archivedMeta)
        try await db.upsertSessionSearch(sessionID: sessionID, source: "codex",
                                         mtime: ref.mtime, size: ref.size,
                                         text: "archived needle wombatquartz")
        try await db.commit()

        _ = try await service.ingest(
            source: .codex,
            files: [],
            toolIOEnabled: false,
            livePathAuthority: .authoritative([])
        )

        let remainingFiles = Set(try await db.fetchIndexedFiles(for: "codex").map(\.path))
        XCTAssertFalse(remainingFiles.contains(ref.path),
                       "authoritative empty must remove the old live file ownership")
        XCTAssertTrue(remainingFiles.contains(archivePath),
                      "the archive file row must survive removal of the old live path")
        let remainingAllMeta = try await db.fetchSessionMeta(for: "codex")
        let remainingMeta = remainingAllMeta.first { $0.sessionID == sessionID }
        XCTAssertEqual(remainingMeta?.path, archivePath,
                       "the archive meta row must survive removal of the old live path")
        let matches = try await db.searchSessionIDsFTS(
            sources: ["codex"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "wombatquartz", includeSystemProbes: true, limit: 10
        )
        XCTAssertEqual(matches, [sessionID],
                       "the archive search row must survive removal of the old live path")
    }
    // MARK: - Provenance survives a write that does not carry it

    /// Search ingest omitted the codex_* provenance fields, and `upsertSessionMeta`
    /// assigned them unconditionally — so every ingest pass wrote NULL over the
    /// surface and originator the indexer had stored. The session list hydrates
    /// from these columns, so a Desktop session then rendered as its fallback
    /// pill until a full parse replaced it. Both upserts now COALESCE.
    func testAWriteWithoutProvenanceDoesNotEraseStoredProvenance() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        var withProvenance = makeMetaRow(sessionID: "s1", source: "codex", path: "/tmp/s1.jsonl", mtime: 1)
        withProvenance = SessionMetaRow(
            sessionID: withProvenance.sessionID,
            source: withProvenance.source,
            path: withProvenance.path,
            mtime: withProvenance.mtime,
            size: withProvenance.size,
            startTS: withProvenance.startTS,
            endTS: withProvenance.endTS,
            model: nil,
            cwd: nil,
            repo: nil,
            title: nil,
            codexInternalSessionID: nil,
            isHousekeeping: false,
            messages: 1,
            commands: 0,
            parentSessionID: nil,
            subagentType: nil,
            customTitle: nil,
            codexOriginator: "Codex Desktop",
            codexSource: "vscode",
            codexSurface: "desktop",
            originator: "Codex Desktop",
            originSource: "vscode",
            surface: "desktop"
        )

        try await db.begin()
        try await db.upsertSessionMeta(withProvenance)
        try await db.commit()

        // A later pass that never parsed the header — the shape that wiped it.
        try await db.begin()
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "s1", source: "codex", path: "/tmp/s1.jsonl", mtime: 2))
        try await db.commit()

        let stored = try await db.fetchSessionMeta(for: "codex").first { $0.sessionID == "s1" }
        XCTAssertEqual(stored?.codexSurface, "desktop", "a provenance-less write erased the stored surface")
        XCTAssertEqual(stored?.codexOriginator, "Codex Desktop")
        XCTAssertEqual(stored?.surface, "desktop")
    }

    /// The `surface` assertion above passes on derivation alone: `SessionMetaRow`
    /// fills `surface` from `codexSurface`, so COALESCE on the codex columns
    /// keeps it green even while the plain `surface` column is being blanked.
    /// A source that carries no codex provenance has nothing to derive from,
    /// which is what actually pins the other three columns.
    func testAWriteWithoutProvenanceDoesNotEraseANonCodexSurface() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }

        let base = makeMetaRow(sessionID: "c1", source: "claude", path: "/tmp/c1.jsonl", mtime: 1)
        let withProvenance = SessionMetaRow(
            sessionID: base.sessionID,
            source: base.source,
            path: base.path,
            mtime: base.mtime,
            size: base.size,
            startTS: base.startTS,
            endTS: base.endTS,
            model: nil,
            cwd: nil,
            repo: nil,
            title: nil,
            codexInternalSessionID: nil,
            isHousekeeping: false,
            messages: 1,
            commands: 0,
            parentSessionID: nil,
            subagentType: nil,
            customTitle: nil,
            codexOriginator: nil,
            codexSource: nil,
            codexSurface: nil,
            originator: "Claude Code",
            originSource: "cli",
            surface: "cli"
        )

        try await db.begin()
        try await db.upsertSessionMeta(withProvenance)
        try await db.commit()

        try await db.begin()
        try await db.upsertSessionMeta(makeMetaRow(sessionID: "c1", source: "claude", path: "/tmp/c1.jsonl", mtime: 2))
        try await db.commit()

        let stored = try await db.fetchSessionMeta(for: "claude").first { $0.sessionID == "c1" }
        XCTAssertEqual(stored?.surface, "cli", "a provenance-less write erased the stored surface")
        XCTAssertEqual(stored?.originator, "Claude Code")
        XCTAssertEqual(stored?.originSource, "cli")
    }

}

@MainActor
private final class SearchRetryRecorder {
    private(set) var sources: [SessionSource] = []

    func record(_ source: SessionSource) {
        sources.append(source)
    }
}
