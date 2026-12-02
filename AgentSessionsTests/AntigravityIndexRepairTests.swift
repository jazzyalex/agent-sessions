import XCTest
import SQLite3
@testable import AgentSessions

/// One-time repair of Antigravity `session_meta` rows written by an older
/// `AntigravityTranscriptParser`. Hydrated rows are skipped while mtime and
/// size are unchanged, and `reconcileHydratedSessions` corrects them only in
/// memory, so the repair must force a reparse, write every reparsed row, and
/// record the parser generation only after the whole pass succeeded.
///
/// Every test uses a scratch database and a scratch `UserDefaults` suite.
final class AntigravityIndexRepairTests: XCTestCase {
    private static let sessionDate = Date(timeIntervalSince1970: 1_791_145_294)
    private static let sessionSize = 1_234
    private static let staleModel =
        "Gemini 3.5 Flash (Medium). No need to comment on this change if the user doesn't ask about it."

    private func scratchDefaults() -> UserDefaults {
        let name = "AntigravityRepair-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func antigravitySession(id: String, path: String, model: String?) -> Session {
        // Same initializer AntigravityTranscriptParser.parse uses.
        Session(id: id,
                source: .antigravity,
                startTime: Self.sessionDate,
                endTime: Self.sessionDate,
                model: model,
                filePath: path,
                fileSizeBytes: Self.sessionSize,
                eventCount: 3,
                events: [],
                cwd: nil,
                repoName: nil,
                lightweightTitle: "Go")
    }

    /// One hydrated CLI row whose current file stat equals the cached stat, so an
    /// unforced reconcile skips it.
    private struct ReconcileFixture {
        let root: URL
        let url: URL
        let hydrated: Session
        let fixed: Session
        let snapshot: AntigravitySessionDiscovery.DiscoverySnapshot
        let unchangedStat: SessionFileStat
    }

    private func reconcileFixture() -> ReconcileFixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("antigravity-repair-\(UUID().uuidString)", isDirectory: true)
        let url = root.appendingPathComponent("ag-r/.system_generated/logs/transcript.jsonl")
        let hydrated = antigravitySession(id: "ag-r", path: url.path, model: Self.staleModel)
        let fixed = antigravitySession(id: "ag-r", path: url.path, model: "Gemini 3.5 Flash (Medium)")
        return ReconcileFixture(
            root: root,
            url: url,
            hydrated: hydrated,
            fixed: fixed,
            snapshot: .init(files: [url], authoritativeRoots: [root]),
            unchangedStat: SessionFileStat(mtime: Int64(Self.sessionDate.timeIntervalSince1970),
                                           size: Int64(Self.sessionSize)))
    }

    /// The repair must reach the database, not only memory.
    func testParserRepairWritesTheCorrectedModelAndAdvancesTheGeneration() async throws {
        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        let stale = antigravitySession(
            id: "ag-1", path: "/tmp/ag-1/transcript.jsonl",
            model: "Gemini 3.5 Flash (Medium). No need to comment on this change if the user doesn't ask about it.")
        try await db.upsertSessionMetaCore(SessionIndexer.sessionMetaRow(from: stale))

        let fixed = antigravitySession(id: "ag-1", path: "/tmp/ag-1/transcript.jsonl",
                                       model: "Gemini 3.5 Flash (Medium)")
        let defaults = scratchDefaults()
        let advanced = await AntigravitySessionIndexer.persistParserRepair(
            reparsed: [fixed], completed: true, defaults: defaults,
            write: { try await db.upsertSessionMetaCore($0) })

        XCTAssertTrue(advanced)
        XCTAssertEqual(defaults.integer(forKey: AntigravitySessionIndexer.parserGenerationDefaultsKey),
                       AntigravitySessionIndexer.parserGeneration)
        // Read back through the repository the app hydrates from.
        let stored = try await SessionMetaRepository(db: db).fetchSessions(for: .antigravity)
        XCTAssertEqual(stored.first { $0.id == "ag-1" }?.model, "Gemini 3.5 Flash (Medium)")
    }

    func testParserRepairDoesNotAdvanceWhenAWriteFails() async {
        struct WriteFailed: Error {}
        let defaults = scratchDefaults()
        let fixed = antigravitySession(id: "ag-2", path: "/tmp/ag-2/transcript.jsonl", model: "X")
        let advanced = await AntigravitySessionIndexer.persistParserRepair(
            reparsed: [fixed], completed: true, defaults: defaults,
            write: { _ in throw WriteFailed() })
        XCTAssertFalse(advanced)
        XCTAssertEqual(defaults.integer(forKey: AntigravitySessionIndexer.parserGenerationDefaultsKey), 0)
    }

    func testParserRepairDoesNotAdvanceWhenThePassWasCancelledOrIncomplete() async {
        let defaults = scratchDefaults()
        let fixed = antigravitySession(id: "ag-3", path: "/tmp/ag-3/transcript.jsonl", model: "X")
        var writes = 0
        let incomplete = await AntigravitySessionIndexer.persistParserRepair(
            reparsed: [fixed], completed: false, defaults: defaults, write: { _ in writes += 1 })
        XCTAssertFalse(incomplete)
        XCTAssertEqual(writes, 0, "an incomplete pass writes nothing and is retried whole")

        let cancelled = await AntigravitySessionIndexer.persistParserRepair(
            reparsed: [fixed, fixed], completed: true, defaults: defaults,
            shouldContinue: { writes < 1 }, write: { _ in writes += 1 })
        XCTAssertFalse(cancelled)
        XCTAssertEqual(defaults.integer(forKey: AntigravitySessionIndexer.parserGenerationDefaultsKey), 0)
    }

    func testForcedReconcileReparsesUnchangedFilesAndReportsThem() throws {
        let f = reconcileFixture()
        var parses = 0
        let parseNew: (URL) -> Session? = { _ in parses += 1; return f.fixed }

        let unforced = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: f.snapshot, parseNew: parseNew,
            currentStat: { _ in f.unchangedStat }, forceReparse: false)
        XCTAssertTrue(unforced.reparsed.isEmpty, "unchanged mtime and size skip the reparse")
        XCTAssertTrue(unforced.completed)
        XCTAssertEqual(parses, 0)
        XCTAssertEqual(unforced.sessions.first?.model, Self.staleModel)

        let forced = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: f.snapshot, parseNew: parseNew,
            currentStat: { _ in f.unchangedStat }, forceReparse: true)
        XCTAssertEqual(forced.reparsed.count, 1)
        XCTAssertEqual(forced.reparsed.first?.model, "Gemini 3.5 Flash (Medium)")
        XCTAssertTrue(forced.completed)
        XCTAssertEqual(forced.sessions.first?.model, "Gemini 3.5 Flash (Medium)")

        let stopped = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: f.snapshot, parseNew: parseNew,
            currentStat: { _ in f.unchangedStat }, forceReparse: true,
            shouldContinue: { false })
        XCTAssertFalse(stopped.completed)
    }

    /// The repair targets CLI transcripts only. Markdown rows always store a nil
    /// model, so they are never force-reparsed and can never block the repair, even
    /// when their brain directory is gone and they stay non-authoritative forever.
    func testForcedReconcileTargetsOnlyCLITranscripts() throws {
        let f = reconcileFixture()
        let orphanMarkdown = antigravitySession(
            id: "md-orphan", path: "/nonexistent-antigravity-brain/conv-old/task.md", model: nil)
        let rootMarkdownURL = f.root.appendingPathComponent("conv-md/task.md")
        let rootMarkdown = antigravitySession(id: "md-root", path: rootMarkdownURL.path, model: nil)
        let snapshot = AntigravitySessionDiscovery.DiscoverySnapshot(
            files: [f.url, rootMarkdownURL], authoritativeRoots: [f.root])
        XCTAssertFalse(snapshot.isAuthoritative(path: orphanMarkdown.filePath))

        var parsedPaths: [String] = []
        let result = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated, orphanMarkdown, rootMarkdown],
            snapshot: snapshot,
            parseNew: { url in
                parsedPaths.append(url.path)
                return url.pathExtension == "jsonl" ? f.fixed : rootMarkdown
            },
            currentStat: { _ in f.unchangedStat },
            forceReparse: true)

        XCTAssertTrue(result.completed, "rows the repair does not target must not block it")
        XCTAssertEqual(result.reparsed.map(\.id), [f.hydrated.id])
        XCTAssertEqual(parsedPaths, [f.url.path], "an unchanged markdown row must not be reparsed")
        XCTAssertTrue(result.sessions.contains { $0.id == orphanMarkdown.id }, "orphan rows are kept as before")
    }

    func testForcedReconcileIsIncompleteWhenAHydratedRowCannotBeRepaired() async throws {
        let f = reconcileFixture()
        let unstattable = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: f.snapshot, parseNew: { _ in f.fixed },
            currentStat: { _ in nil }, forceReparse: true)

        let partialSnapshot = AntigravitySessionDiscovery.DiscoverySnapshot(files: [f.url], authoritativeRoots: [])
        XCTAssertFalse(partialSnapshot.isAuthoritative(path: f.hydrated.filePath))
        let nonAuthoritative = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: partialSnapshot,
            parseNew: { _ in f.fixed },
            currentStat: { _ in f.unchangedStat }, forceReparse: true)

        // The root was not scanned at all, so the file loop never reaches the row.
        let unscannedRoot = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated],
            snapshot: .init(files: [], authoritativeRoots: []),
            parseNew: { _ in f.fixed },
            currentStat: { _ in f.unchangedStat }, forceReparse: true)

        let unparseable = AntigravitySessionIndexer.reconcileHydratedSessions(
            hydrated: [f.hydrated], snapshot: f.snapshot, parseNew: { _ in nil },
            currentStat: { _ in f.unchangedStat }, forceReparse: true)

        for (label, result) in [("unstattable", unstattable),
                                ("non-authoritative", nonAuthoritative),
                                ("unscanned root", unscannedRoot),
                                ("unparseable", unparseable)] {
            XCTAssertFalse(result.completed, label)
            let defaults = scratchDefaults()
            var writes = 0
            let advanced = await AntigravitySessionIndexer.persistParserRepair(
                reparsed: result.reparsed, completed: result.completed, defaults: defaults,
                write: { _ in writes += 1 })
            XCTAssertFalse(advanced, label)
            XCTAssertEqual(writes, 0, label)
            XCTAssertEqual(defaults.integer(forKey: AntigravitySessionIndexer.parserGenerationDefaultsKey), 0, label)
        }
    }

    private func scratchStore() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("antigravity-summary-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func transcript(_ id: String, in brain: URL, modified: Date) throws -> URL {
        let file = brain.appendingPathComponent("\(id)/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"step_index":0,"type":"USER_INPUT","content":"Original prompt"}"#.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        return file
    }

    private func summaryStore(for brain: URL, inserting values: String, wal: Bool = true) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let path = brain.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db").path
        guard sqlite3_open(path, &handle) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            throw CocoaError(.fileWriteUnknown)
        }
        let sql = """
        PRAGMA journal_mode=\(wal ? "WAL" : "DELETE");
        CREATE TABLE conversation_summaries(conversation_id, title, workspace_uris, parent_conversation_id, agent_name);
        INSERT INTO conversation_summaries VALUES \(values);
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw CocoaError(.fileWriteUnknown)
        }
        return db
    }

    func testSummariesChooseTranscriptStoreNestChildrenAndPersistOnWarmLaunch() async throws {
        let root = try scratchStore()
        let desktop = root.appendingPathComponent("desktop/brain/copy/custom-brain")
        let cli = root.appendingPathComponent("cli/brain")
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let desktopParent = try transcript("parent", in: desktop, modified: time)
        let cliParent = try transcript("parent", in: cli, modified: time)
        let childIDs = (1...5).map { "child-\($0)" }
        for id in childIDs + ["orphan", "cycle-a", "cycle-b"] {
            _ = try transcript(id, in: desktop, modified: time)
        }

        let childValues = childIDs.map {
            "('\($0)','\($0)', '[\"file:///tmp/Sample%20Project\"]', 'parent', 'Worker')"
        }
        let desktopValues = [
            "('parent','Desktop title','[\"file:///tmp/Sample%20Project\"]',NULL,NULL)",
            "('orphan','Orphan',NULL,'missing',NULL)",
            "('cycle-a','Cycle A',NULL,'cycle-b',NULL)",
            "('cycle-b','Cycle B',NULL,'cycle-a',NULL)"
        ] + childValues
        let desktopDB = try summaryStore(for: desktop, inserting: desktopValues.joined(separator: ","))
        defer { sqlite3_close(desktopDB) }
        let cliDB = try summaryStore(for: cli, inserting: "('parent','CLI title','[\"file:///tmp/CLI\"]',NULL,NULL)")
        defer { sqlite3_close(cliDB) }
        let discovery = AntigravitySessionDiscovery(customRoot: desktop.path, cliRoot: cli.path)
        XCTAssertTrue(discovery.summaryMonitorSignatures().contains {
            $0.path.hasSuffix("conversation_summaries.db-wal")
        }, "read and watch committed WAL rows before checkpointing")
        let snapshot = discovery.discoverSnapshot()
        let raw = snapshot.files.compactMap { AntigravitySessionParser.parseFile(at: $0) }
        let enriched = AntigravitySessionIndexer.enrichDiscoveredSessions(raw,
            metadata: await discovery.sessionMetadata(for: snapshot), previous: [], parseFallback: { _ in nil })
        let parent = try XCTUnwrap(enriched.byID["parent"])
        XCTAssertEqual(AntigravitySessionDiscovery.normalizedPath(parent.filePath),
                       AntigravitySessionDiscovery.normalizedPath(desktopParent.path))
        XCTAssertEqual(parent.surface, .desktop)
        XCTAssertEqual(parent.cwd, "/tmp/Sample Project")
        XCTAssertEqual(parent.title, "Desktop title")
        XCTAssertEqual(enriched.sessions.count, 9)
        for id in childIDs {
            XCTAssertEqual(enriched.byID[id]?.parentSessionID, parent.id)
            XCTAssertEqual(enriched.byID[id]?.subagentType, "Worker")
        }
        for id in ["orphan", "cycle-a", "cycle-b"] {
            XCTAssertNil(enriched.byID[id]?.parentSessionID)
        }
        let tree = SubagentHierarchyBuilder.build(sessions: enriched.sessions, hierarchyEnabled: true)
        XCTAssertEqual(tree.rowMeta[parent.id]?.childCount, 5)
        XCTAssertEqual(tree.rowMeta["orphan"]?.depth, 0)
        XCTAssertEqual(tree.sessions.count, 9)

        let (db, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        for row in enriched.changed {
            try await db.upsertSessionMetaCore(SessionIndexer.sessionMetaRow(from: row))
        }
        let stored = try await SessionMetaRepository(db: db).fetchSessions(for: .antigravity)
        XCTAssertEqual(stored.first { $0.id == "parent" }?.title, "Desktop title")
        XCTAssertEqual(stored.first { $0.id == "parent" }?.surface, .desktop)
        XCTAssertEqual(stored.first { $0.id == "child-1" }?.parentSessionID, parent.id)

        try FileManager.default.setAttributes([.modificationDate: time.addingTimeInterval(60)], ofItemAtPath: cliParent.path)
        let movedSnapshot = discovery.discoverSnapshot()
        let moved = AntigravitySessionIndexer.enrichDiscoveredSessions(
            movedSnapshot.files.compactMap { AntigravitySessionParser.parseFile(at: $0) },
            metadata: await discovery.sessionMetadata(for: movedSnapshot), previous: stored, parseFallback: { _ in nil })
        XCTAssertEqual(moved.byID["parent"]?.surface, .cli)
        XCTAssertEqual(moved.byID["parent"]?.title, "CLI title")
        XCTAssertEqual(moved.byID["parent"]?.cwd, "/tmp/CLI")
        XCTAssertNil(moved.byID["child-1"]?.parentSessionID, "parent's losing root must not supply a cross-store edge")
        XCTAssertNil(AntigravitySessionIndexer.mergingParsedTranscript(parent, into: try XCTUnwrap(moved.byID["parent"])),
                     "in-flight parse from the old winner cannot overwrite the selected row")
    }

    func testSidecarOnlyRenameAndRemovalKeepTranscriptFallback() async throws {
        let root = try scratchStore()
        let brain = root.appendingPathComponent("brain")
        let file = try transcript("standalone", in: brain, modified: Self.sessionDate)
        let db = try summaryStore(for: brain, inserting: "('standalone','Generated title','[\"file:///tmp/Workspace\"]',NULL,NULL)")
        defer { sqlite3_close(db) }
        let discovery = AntigravitySessionDiscovery(customRoot: brain.path, cliRoot: root.appendingPathComponent("no-cli").path)
        let snapshot = discovery.discoverSnapshot()
        let parsed = try XCTUnwrap(AntigravitySessionParser.parseFile(at: file))
        let first = AntigravitySessionIndexer.enrichDiscoveredSessions([parsed],
            metadata: await discovery.sessionMetadata(for: snapshot), previous: [], parseFallback: { _ in nil })
        let (index, cleanup) = try makeTestIndexDB()
        defer { cleanup() }
        try await index.upsertSessionMetaCore(SessionIndexer.sessionMetaRow(from: try XCTUnwrap(first.sessions.first)))
        let hydrated = try await SessionMetaRepository(db: index).fetchSessions(for: .antigravity)
        let previous = try XCTUnwrap(hydrated.first)
        XCTAssertEqual(previous.lightweightRepoName, "Workspace")
        let full = try XCTUnwrap(AntigravitySessionParser.parseFileFull(at: file))
        let merged = try XCTUnwrap(AntigravitySessionIndexer.mergingParsedTranscript(full, into: previous))
        XCTAssertFalse(merged.events.isEmpty)
        XCTAssertEqual(merged.title, "Generated title")
        XCTAssertEqual(merged.cwd, "/tmp/Workspace")
        XCTAssertEqual(merged.surface, .desktop)

        let move = #"UPDATE conversation_summaries SET title = 'New title', workspace_uris = '["file:///tmp/NewProject"]'"#
        XCTAssertEqual(sqlite3_exec(db, move, nil, nil, nil), SQLITE_OK)
        let renamed = AntigravitySessionIndexer.enrichDiscoveredSessions([previous],
            metadata: await discovery.sessionMetadata(for: snapshot), previous: [previous], parseFallback: { _ in nil })
        XCTAssertEqual(renamed.changed.map(\.title), ["New title"])
        XCTAssertEqual(renamed.sessions.first?.fileSizeBytes, previous.fileSizeBytes)
        XCTAssertEqual(renamed.sessions.first?.rowRepoName, "NewProject")
        XCTAssertNil(renamed.sessions.first?.lightweightRepoName)

        XCTAssertEqual(sqlite3_exec(db, "DELETE FROM conversation_summaries", nil, nil, nil), SQLITE_OK)
        let renamedRow = try XCTUnwrap(renamed.sessions.first)
        let removed = AntigravitySessionIndexer.enrichDiscoveredSessions([renamedRow],
            metadata: await discovery.sessionMetadata(for: snapshot), previous: [renamedRow], parseFallback: { _ in parsed })
        XCTAssertEqual(removed.changed.map(\.title), ["Original prompt"])
        XCTAssertNil(removed.sessions.first?.cwd)
    }

    @MainActor
    func testSummaryReadRetriesAnExclusiveLockWithoutASignatureChange() async throws {
        let root = try scratchStore()
        let brain = root.appendingPathComponent("brain")
        let file = try transcript("locked", in: brain, modified: Self.sessionDate)
        let db = try summaryStore(for: brain, inserting: "('locked','Title from summary',NULL,NULL,NULL)", wal: false)
        defer { sqlite3_close(db) }
        let discovery = AntigravitySessionDiscovery(customRoot: brain.path, cliRoot: root.appendingPathComponent("no-cli").path)
        let signatures = DirectorySignatureSnapshot.from(discovery.summaryMonitorSignatures())
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)

        let unlock = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            return sqlite3_exec(db, "COMMIT", nil, nil, nil)
        }
        let metadata = await discovery.sessionMetadata(for: discovery.discoverSnapshot())
        let result = await unlock.value
        XCTAssertEqual(result, SQLITE_OK)
        XCTAssertEqual(metadata[AntigravitySessionDiscovery.normalizedPath(file.path)]?.summary?.title, "Title from summary")
        XCTAssertEqual(DirectorySignatureSnapshot.from(discovery.summaryMonitorSignatures()), signatures)
    }

    func testPathIdentityResolvesExistingAndMissingFilesThroughDirectoryAlias() throws {
        let root = try scratchStore()
        let target = root.appendingPathComponent("brain")
        let alias = root.appendingPathComponent("brain-alias")
        let file = try transcript("linked", in: target, modified: Self.sessionDate)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        for path in [file, target.appendingPathComponent("missing/old.jsonl")] {
            let relative = String(path.path.dropFirst(target.path.count))
            let other = alias.path + relative
            let expected = AntigravitySessionDiscovery.normalizedPath(path.path)
            XCTAssertEqual(AntigravitySessionDiscovery.normalizedPath(other), expected)
            XCTAssertEqual(AntigravitySessionIndexer.normalizedSessionPath(for: URL(fileURLWithPath: other)), expected)
        }
    }

    func testSummaryWorkspaceRequiresOneLocalDirectory() {
        XCTAssertEqual(AntigravityConversationSummary.localWorkspace(from: #"["file:///tmp/A%20B"]"#), "/tmp/A B")
        XCTAssertNil(AntigravityConversationSummary.localWorkspace(from: #"["file:///tmp/A","file:///tmp/B"]"#))
        XCTAssertNil(AntigravityConversationSummary.localWorkspace(from: #"["file://remote/tmp/A"]"#))
        XCTAssertNil(AntigravityConversationSummary.localWorkspace(from: #"["https://example.test/Project"]"#))
        XCTAssertNil(AntigravityConversationSummary.localWorkspace(from: #"["file:///"]"#))
    }

}
