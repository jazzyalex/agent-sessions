import XCTest
import CryptoKit
import SQLite3
@testable import AgentSessions

/// OpenCode 2.0 writes sessions to `session_v2` + `session_message` and keeps
/// the v1 `session`/`message`/`part` tables in the same opencode.db. Row shapes
/// here mirror a real OpenCode 2.1.1 database (anomalyco/opencode
/// packages/schema/src/session-message.ts).
final class OpenCodeV2StoreTests: XCTestCase {
    private var directory: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentSessions-OpenCodeV2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dbURL = directory.appendingPathComponent("opencode.db")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Discovery

    func testBusyTimestampColumnSurvivesDiscoveryAndFullLoad() throws {
        try createV1Tables()
        try createV2Tables()
        try insertNativeV2Session()
        let before = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        try exec("ALTER TABLE session_v2 ADD COLUMN time_busy INTEGER;")
        try exec("UPDATE session_v2 SET time_busy = 9001 WHERE id = 'ses_native';")
        let after = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        XCTAssertEqual(after.events.count, before.events.count)
        XCTAssertFalse(after.events.isEmpty)
        XCTAssertTrue(OpenCodeSqliteReader.listSessions(customRoot: dbURL.path).contains { $0.id == "ses_native" })
    }

    func testListMergesV2AndUncopiedV1SessionsWithV2Winning() throws {
        try createV1Tables()
        try createV2Tables()
        try insertMigratedSession()
        try insertV1OnlySession()
        try insertNativeV2Session()

        XCTAssertTrue(OpenCodeBackendDetector.isSQLiteAvailable(customRoot: dbURL.path))
        let sessions = try XCTUnwrap(OpenCodeSqliteReader.listSessionsIfReadable(customRoot: dbURL.path))

        XCTAssertEqual(sessions.map(\.id), ["ses_native", "ses_migrated", "ses_v1_only"],
                       "one row per session, newest first")
        let migrated = try XCTUnwrap(sessions.first { $0.id == "ses_migrated" })
        XCTAssertEqual(migrated.customTitle, "Migrated title",
                       "the v2 copy is the row OpenCode 2.0 keeps updating")
        XCTAssertEqual(migrated.model, "v2-model")

        let native = try XCTUnwrap(sessions.first { $0.id == "ses_native" })
        XCTAssertEqual(native.cwd, "/tmp/v2repo")
        XCTAssertEqual(native.model, "deepseek-v4.1-flash-free")
        XCTAssertEqual(native.eventCount, 4, "user, two assistant steps, and shell; system and idle are not messages")
        XCTAssertEqual(native.customTitle, "Native v2 session")

        let v1Only = try XCTUnwrap(sessions.first { $0.id == "ses_v1_only" })
        XCTAssertEqual(v1Only.customTitle, "Not yet copied")
        XCTAssertEqual(v1Only.eventCount, 1)
    }

    func testDatabaseWithOnlyV2TablesIsReadable() throws {
        try createV2Tables()
        try insertNativeV2Session()

        XCTAssertTrue(OpenCodeBackendDetector.isSQLiteAvailable(customRoot: dbURL.path))
        let sessions = try XCTUnwrap(OpenCodeSqliteReader.listSessionsIfReadable(customRoot: dbURL.path))
        XCTAssertEqual(sessions.map(\.id), ["ses_native"])
        XCTAssertNotNil(OpenCodeSqliteReader.sessionUpdatedAt(customRoot: dbURL.path, sessionID: "ses_native"))
    }

    func testGeneratedDefaultTitleFallsBackToFirstUserText() throws {
        try createV2Tables()
        try insertNativeV2Session(title: "New session - 2026-10-20T19:14:36.000Z")

        let session = try XCTUnwrap(OpenCodeSqliteReader.listSessions(customRoot: dbURL.path).first)
        XCTAssertNil(session.customTitle)
        XCTAssertEqual(session.title, "so no more Big Pickle in opencode?")
    }

    // MARK: - Transcript

    func testStoredMessageCountsSurviveTranscriptLoading() throws {
        try createV1Tables()
        try createV2Tables()
        try insertV1OnlySession()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO part VALUES ('prt_extra', 'msg_v1_only', 'ses_v1_only', 501, 501,
            '{"type":"text","text":"second part of the same message"}');
        """)

        let listed = OpenCodeSqliteReader.listSessions(customRoot: dbURL.path)
        for (id, expectedCount) in [("ses_v1_only", 1), ("ses_native", 4)] {
            let lightweight = try XCTUnwrap(listed.first { $0.id == id })
            let loaded = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: id))

            XCTAssertGreaterThan(loaded.nonMetaCount, expectedCount, "the fixture must expand messages into more events")
            XCTAssertEqual(lightweight.messageCount, expectedCount)
            XCTAssertEqual(loaded.messageCount, expectedCount)
            XCTAssertEqual(SearchCoordinator.searchRow(loaded).messageCount, expectedCount)
            let revision = SearchIngestService.contentRevision(for: lightweight)
            XCTAssertEqual(SearchIngestService.contentRevision(for: loaded), revision)
            XCTAssertTrue(SearchIngestService.contentRevision(revision, matches: loaded))
            XCTAssertFalse(SearchIngestService.contentRevision(
                .init(updatedMillis: revision.updatedMillis, extent: revision.extent + 1), matches: loaded
            ))
            XCTAssertEqual(UnifiedSessionIndexer.SessionListFingerprint(sessions: [lightweight]),
                           UnifiedSessionIndexer.SessionListFingerprint(sessions: [loaded]))
        }
    }

    @MainActor
    func testPinnedHydratedOpenCodeSessionKeepsStoredCountWhenUpstreamIsMissing() async throws {
        try createV1Tables()
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        try exec("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", using: writer)
        let checkpointedDB = try Data(contentsOf: dbURL)
        try createV2Tables(using: writer)
        try insertNativeV2Session(using: writer)
        let loaded = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        XCTAssertGreaterThan(loaded.eventCount, loaded.messageCount)

        let previousProvider = SessionArchiveManagerTestHooks.applicationSupportDirectoryProvider
        let support = directory.appendingPathComponent("AppSupport", isDirectory: true)
        SessionArchiveManagerTestHooks.applicationSupportDirectoryProvider = { support }
        let defaultsKey = StarredSessionsStore.defaultsKey
        let priorStars = UserDefaults.standard.object(forKey: defaultsKey)
        let rootKey = PreferencesKey.Paths.opencodeSessionsRootOverride
        let priorRoot = UserDefaults.standard.object(forKey: rootKey)
        UserDefaults.standard.set(dbURL.path, forKey: rootKey)
        defer {
            UserDefaults.standard.set(priorRoot, forKey: rootKey)
            SessionArchiveManagerTestHooks.applicationSupportDirectoryProvider = previousProvider
            UserDefaults.standard.set(priorStars, forKey: defaultsKey)
        }

        var stars = StarredSessionsStore()
        stars.setStarred(true, id: loaded.id, source: .opencode)
        let manager = SessionArchiveManager.shared
        manager.pinSessionForTesting(loaded)
        let pinned = try XCTUnwrap(manager.archiveInfoForTesting(source: .opencode, id: loaded.id))
        XCTAssertNil(pinned.lastError)
        XCTAssertEqual(pinned.estimatedStoredMessageCount, 4)

        try exec("""
        INSERT INTO session_message VALUES
            ('msg_later', 'ses_native', 'user', 6, 10000, 10000, '{"text":"after pin"}');
        UPDATE session_v2 SET time_updated = 10000 WHERE id = 'ses_native';
        """, using: writer)
        XCTAssertEqual(try Data(contentsOf: dbURL), checkpointedDB, "the V2 session and its updates are still in the WAL")
        manager.syncSessionForTesting(loaded)
        let synced = try XCTUnwrap(manager.archiveInfoForTesting(source: .opencode, id: loaded.id))
        let archiveLog = support.appendingPathComponent("AgentSessions/Archives/archive.log")
        XCTAssertNil(synced.lastError, (try? String(contentsOf: archiveLog, encoding: .utf8)) ?? "")
        XCTAssertEqual(synced.estimatedStoredMessageCount, 5)
        XCTAssertEqual(synced.endTime, Date(timeIntervalSince1970: 10))

        try exec("DELETE FROM session_v2 WHERE id = 'ses_native';", using: writer)
        manager.syncSessionForTesting(loaded)
        XCTAssertEqual(manager.archiveInfoForTesting(source: .opencode, id: loaded.id)?.upstreamMissing, true)
        XCTAssertEqual(sqlite3_close(writer), SQLITE_OK)
        writer = nil
        try FileManager.default.moveItem(at: dbURL, to: directory.appendingPathComponent("saved-upstream.db"))
        manager.syncSessionForTesting(loaded)
        let fallback = try XCTUnwrap(manager.mergePinnedArchiveFallbacks(into: [], source: .opencode)
            .first(where: { $0.id == loaded.id }))
        XCTAssertTrue(fallback.events.isEmpty)
        XCTAssertEqual(fallback.eventCount, loaded.eventCount)
        XCTAssertEqual(fallback.messageCount, 5)

        let indexer = OpenCodeSessionIndexer()
        indexer.refresh()
        for _ in 0..<200 where indexer.isIndexing {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(indexer.allSessions.first(where: { $0.id == loaded.id })?.filePath, fallback.filePath)
        indexer.reloadSession(id: loaded.id, force: true)
        for _ in 0..<200 where indexer.allSessions.first?.events.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        let reloaded = try XCTUnwrap(indexer.allSessions.first(where: { $0.id == loaded.id }))
        XCTAssertFalse(reloaded.events.isEmpty)
        XCTAssertEqual(reloaded.messageCount, 5)

        let archiveDB = URL(fileURLWithPath: fallback.filePath)
        XCTAssertNoThrow(try SearchSQLiteReader(session: fallback))
        let movedDB = directory.appendingPathComponent("original-archive.db")
        try FileManager.default.moveItem(at: archiveDB, to: movedDB)
        try FileManager.default.createSymbolicLink(at: archiveDB, withDestinationURL: movedDB)
        XCTAssertNil(OpenCodeSqliteReader.loadFullSession(customRoot: archiveDB.path, sessionID: fallback.id))
        XCTAssertThrowsError(try SearchSQLiteReader(session: fallback))
        try FileManager.default.moveItem(at: archiveDB, to: directory.appendingPathComponent("archive-link"))
        try FileManager.default.moveItem(at: movedDB, to: archiveDB)

        // Simulate a legacy archive with a matching manifest but with its selected
        // session still in the lost upstream WAL at the time the copy was made.
        try checkpointedDB.write(to: archiveDB, options: .atomic)
        let legacyManifest = SessionArchiveManifest(entries: [
            .init(relativePath: "opencode.db", sizeBytes: Int64(checkpointedDB.count),
                  mtimeSeconds: 0, sha256: SHA256.hash(data: checkpointedDB).map { String(format: "%02x", $0) }.joined())
        ])
        let manifestURL = archiveDB.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("manifest.json")
        try JSONEncoder().encode(legacyManifest).write(to: manifestURL, options: .atomic)
        XCTAssertTrue(manager.mergePinnedArchiveFallbacks(into: [], source: .opencode).isEmpty)

        let pinsKey = PreferencesKey.Archives.starPinsSessions
        let priorPins = UserDefaults.standard.object(forKey: pinsKey)
        defer { UserDefaults.standard.set(priorPins, forKey: pinsKey) }
        UserDefaults.standard.set(false, forKey: pinsKey)
        manager.syncPinnedSessionsNow()
        for _ in 0..<200 where manager.info(source: .opencode, id: loaded.id)?.status != .error {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(manager.info(source: .opencode, id: loaded.id)?.status, .error)
        XCTAssertNotNil(manager.info(source: .opencode, id: loaded.id)?.lastError)
        XCTAssertEqual(manager.archiveInfoForTesting(source: .opencode, id: loaded.id)?.status, .final)

        manager.syncSessionForTesting(loaded)
        let legacy = try XCTUnwrap(manager.archiveInfoForTesting(source: .opencode, id: loaded.id))
        XCTAssertEqual(legacy.status, .error)
        XCTAssertNotNil(legacy.lastError)
        XCTAssertEqual(try Data(contentsOf: archiveDB), checkpointedDB)
    }

    func testFullSessionBuildsTranscriptFromSessionMessageRows() throws {
        try createV2Tables()
        try insertNativeV2Session()

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        let visible = full.events.filter { $0.kind != .meta }

        XCTAssertEqual(visible.first?.kind, .user)
        XCTAssertEqual(visible.first?.text, "so no more Big Pickle in opencode?")
        XCTAssertTrue(visible.contains { $0.kind == .assistant && $0.text == "Big Pickle is still listed." })

        let call = try XCTUnwrap(visible.first { $0.kind == .tool_call && $0.toolName == "execute" })
        XCTAssertTrue((call.toolInput ?? "").contains("tools.opencode.models"))
        let result = try XCTUnwrap(visible.first { $0.kind == .tool_result && $0.parentID == call.id })
        XCTAssertEqual(result.toolOutput, "{\"providers\":[]}")

        let failed = try XCTUnwrap(visible.first { $0.kind == .error && $0.toolName == "read" })
        XCTAssertEqual(failed.text, "File not found: /tmp/missing.swift")

        let shell = try XCTUnwrap(visible.first { $0.kind == .tool_call && $0.toolName == "shell" })
        XCTAssertTrue((shell.toolInput ?? "").contains("git status"))
        let shellResult = try XCTUnwrap(visible.first { $0.kind == .tool_result && $0.parentID == shell.id })
        // 2.x stores shell output as a page object; the transcript shows its text.
        XCTAssertEqual(shellResult.toolOutput, "nothing to commit, working tree clean\nExit Code: 0")
        XCTAssertFalse((shellResult.toolOutput ?? "").contains("cursor"))

        XCTAssertFalse(visible.contains { ($0.text ?? "").contains("The available tools have changed") },
                       "system rows are model-facing context, not conversation")
        XCTAssertTrue(full.events.contains { $0.kind == .meta && $0.text == "[OpenCode part: system]" })
        XCTAssertTrue(full.events.contains { $0.kind == .meta && $0.text == "[OpenCode part: idle]" })
        XCTAssertFalse(visible.contains { ($0.text ?? "").isEmpty && $0.kind == .assistant },
                       "no blank assistant rows")
        XCTAssertEqual(full.model, "deepseek-v4.1-flash-free")
        XCTAssertEqual(full.lightweightCommands, 3)
    }

    func testExternalAssistantPartsRestoreTranscriptAndSearchInMixedStore() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try createExternalParts()
        try exec("""
        UPDATE session_v2 SET version = '2.4.1' WHERE id = 'ses_native';
        INSERT INTO session_message VALUES ('msg_external', 'ses_native', 'assistant', 6, 9070, 9080,
            '{"content":[{"type":"text","text":"appendedinline"}],"tokens":{"input":5,"output":1}}');
        INSERT INTO session_part VALUES
            ('msg_external', 'ses_native', 3, 'text', NULL, 9074, 9074, '{"type":"text","text":"externalclosing"}'),
            ('msg_external', 'ses_native', 0, 'text', NULL, 9071, 9071, '{"type":"text","text":"externalopening"}'),
            ('msg_external', 'ses_native', 1, 'tool', 'call_external', 9072, 9072,
             '{"type":"tool","id":"call_external","name":"execute","state":{"status":"completed","content":[{"type":"text","text":"externaltoolresult"}]}}'),
            ('msg_external', 'ses_native', 2, 'reasoning', NULL, 9073, 9073,
             '{"type":"reasoning","text":"privatereasoningdetails","native":true}'),
            ('msg_external', 'ses_other', 4, 'text', NULL, 9075, 9075, '{"type":"text","text":"foreigndata"}');
        """)

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        XCTAssertEqual(full.events.filter { $0.kind == .assistant }.compactMap(\.text),
                       ["Big Pickle is still listed.", "externalopening", "externalclosing", "appendedinline"])
        let opening = try XCTUnwrap(full.events.firstIndex { $0.text == "externalopening" })
        let tool = try XCTUnwrap(full.events.firstIndex { $0.toolOutput == "externaltoolresult" })
        let closing = try XCTUnwrap(full.events.firstIndex { $0.text == "externalclosing" })
        let inline = try XCTUnwrap(full.events.firstIndex { $0.text == "appendedinline" })
        XCTAssertLessThan(closing, inline)
        XCTAssertNotEqual(full.events[opening].id, full.events[inline].id)
        XCTAssertLessThan(opening, tool)
        XCTAssertLessThan(tool, closing)
        XCTAssertTrue(full.events[tool..<closing].contains { $0.text == "[OpenCode reasoning part]" })

        let session = selected("ses_native")
        let tokenizer = try SearchTokenizer()
        let cases: [(String, SearchQuery.Truth)] = [
            ("externalopening", .yes), ("externaltoolresult", .yes),
            ("appendedinline", .yes), ("foreigndata", .no), ("privatereasoningdetails", .no),
        ]
        for (text, expected) in cases {
            let result = await SearchSourceScanner.scan(session: session, query: try SearchQuery(text, tokenizer: tokenizer))
            XCTAssertEqual(result.truth, expected, text)
            XCTAssertTrue(result.summary.complete, text)
        }
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["AS_OPENCODE_V2_REPLAY_DB"] ?? environment["AS_OPENCODE_241_REPLAY_DB"] {
            try await verifyNativeExternalReply(at: path, tokenizer: tokenizer)
        }
    }

    /// Opt-in check against a native store. Never prints the session ID or reply.
    private func verifyNativeExternalReply(at path: String, tokenizer: SearchTokenizer) async throws {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return XCTFail("Could not open the native OpenCode store read-only") }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
            SELECT p.session_id, json_extract(p.data, '$.text')
            FROM session_part p JOIN session_v2 s ON s.id = p.session_id
            JOIN session_message m ON m.id = p.message_id AND m.session_id = p.session_id
            WHERE s.time_archived IS NULL AND p.type = 'text'
              AND m.type = 'assistant' AND json_array_length(m.data, '$.content') = 0
              AND length(trim(json_extract(p.data, '$.text'))) > 10
            ORDER BY s.time_updated DESC, m.seq, p.ordinal LIMIT 1;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              let sessionID = sqlite3_column_text(statement, 0), let reply = sqlite3_column_text(statement, 1) else {
            return XCTFail("No native OpenCode v2 external assistant reply found")
        }
        let id = String(cString: sessionID)
        let expected = String(cString: reply).trimmingCharacters(in: .whitespacesAndNewlines)
        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: id))
        XCTAssertTrue(full.events.contains {
            $0.kind == .assistant && $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) == expected
        }, "Native assistant reply was missing from the transcript")
        let token = try XCTUnwrap(try tokenizer.tokens(expected).first { $0.count >= 4 })
        let query = try SearchQuery("\"\(token)\"", tokenizer: tokenizer)
        let result = await SearchSourceScanner.scan(session: full, query: query)
        XCTAssertEqual(result.truth, .yes, "Native assistant reply was missing from verified search")
        var foundExternalText = false
        let source = SearchSourceScanner.scanSegments(session: full) { segment in
            if segment.kind == .message && segment.text.trimmingCharacters(in: .whitespacesAndNewlines) == expected {
                foundExternalText = true
            }
        }
        XCTAssertTrue(foundExternalText, "Native assistant reply was missing from search source segments")
        XCTAssertTrue(source.complete, "Native search source scan was incomplete")
        print("OpenCode v2 native transcript and search replay verified")
    }

    func testMalformedExternalPartDoesNotCertifyAnEmptySearch() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try createExternalParts()
        try exec("""
        INSERT INTO session_part VALUES ('msg_native_a2', 'ses_native', 0, 'text', NULL, 9030, 9040, 'not-json');
        """)
        let query = try SearchQuery("neverpresent", tokenizer: SearchTokenizer())
        let result = await SearchSourceScanner.scan(session: selected("ses_native"), query: query)
        XCTAssertEqual(result.truth, .unknown)
        XCTAssertFalse(result.summary.complete)
    }

    func testUpgradeReindexesExternalPartsWithoutMessageRevisionChange() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try createExternalParts()
        try exec("""
        UPDATE session_message SET data = '{"content":[]}' WHERE id = 'msg_native_a2';
        """)
        let index = try makeTestIndexDBWithDirectory()
        defer { index.cleanup() }
        let session = try XCTUnwrap(OpenCodeSqliteReader.listSessions(customRoot: dbURL.path).first)
        let ref = SearchIngestService.FileRef(path: dbURL.path, mtime: 1, size: 10,
            sessionID: session.id, contentRevision: SearchIngestService.contentRevision(for: session))
        let snapshot = SearchIngestService.IdentitySnapshot(storagePaths: [dbURL.path], sessionIDs: [session.id])
        let before = try await SearchIngestService(db: index.db).ingest(
            source: .opencode, files: [ref], toolIOEnabled: false,
            identitySnapshot: snapshot, yieldNanoseconds: 0)
        XCTAssertEqual(before.processed, 1)
        try exec("""
        INSERT INTO session_part VALUES ('msg_native_a2', 'ses_native', 0, 'text', NULL, 9030, 9040,
            '{"type":"text","text":"recoveredexternalreply"}');
        """)
        try await index.db.exec("DELETE FROM schema_migrations WHERE key = 'opencode_external_parts_reindex_v1';")

        let originalProvider = IndexDBTestHooks.applicationSupportDirectoryProvider
        let upgraded: IndexDB
        do {
            IndexDBTestHooks.applicationSupportDirectoryProvider = { index.directory }
            defer { IndexDBTestHooks.applicationSupportDirectoryProvider = originalProvider }
            upgraded = try IndexDB()
        }
        let ingest = SearchIngestService(db: upgraded)
        let repair = try await ingest.ingest(source: .opencode, files: [ref], toolIOEnabled: false,
            identitySnapshot: snapshot, yieldNanoseconds: 0, quietSeconds: 3600,
            reingestCooldownOverride: 3600)
        XCTAssertEqual(repair.processed, 1)
        let hits = try await upgraded.searchSessionIDsFTS(
            sources: ["opencode"], model: nil, repoSubstr: nil, pathSubstr: nil,
            dateFrom: nil, dateTo: nil, query: "recoveredexternalreply", includeSystemProbes: true, limit: 10)
        XCTAssertEqual(hits, [session.id])
        let current = try await ingest.ingest(source: .opencode, files: [ref], toolIOEnabled: false,
            identitySnapshot: snapshot, yieldNanoseconds: 0)
        XCTAssertEqual(current.processed, 0)
        XCTAssertEqual(current.skipped, 1)
    }

    func testMigratedSessionLoadsFromV2CopyNotV1Rows() throws {
        try createV1Tables()
        try createV2Tables()
        try insertMigratedSession()

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_migrated"))
        XCTAssertTrue(full.events.contains { $0.kind == .user && $0.text == "continued in 2.0" })
        XCTAssertFalse(full.events.contains { $0.text == "old v1 text" })
    }

    // MARK: - Telemetry

    func testAssistantRowTokensBecomeStepFinishUsage() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))

        let value = await engine.telemetry(for: selected("ses_native"))
        let telemetry = try XCTUnwrap(value)

        XCTAssertNil(telemetry.usageSummary?.unavailableReason)
        XCTAssertEqual(telemetry.usageEvents.count, 2)
        XCTAssertEqual(Set(telemetry.usageEvents.map(\.usageFamily)), ["opencode.step-finish.tokens"])
        // (100 + 10 cache read + 5 + 2) + (50 + 0 + 3 + 1)
        XCTAssertEqual(telemetry.usageSummary?.topLineTokens, 171)
        XCTAssertEqual(telemetry.usageEvents.first?.outputTokens, 7,
                       "OpenCode output excludes reasoning; normalize it into common output")
        XCTAssertEqual(telemetry.usageEvents.first?.cacheReadTokens, 10)
        XCTAssertEqual(telemetry.usageEvents.first?.model, "deepseek-v4.1-flash-free")
        XCTAssertEqual(telemetry.currentConfiguration?.model, "deepseek-v4.1-flash-free")
        XCTAssertEqual(telemetry.currentConfiguration?.modelProvenance, .sessionMetadata)
    }

    func testRecordedRequestCostSurvivesRepricingAndPreservesZero() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        UPDATE session_message SET data = json_set(data, '$.cost', 0.125) WHERE id = 'msg_native_a1';
        """)
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let session = selected("ses_native")

        let withZero = await engine.telemetry(for: session)
        XCTAssertEqual(try XCTUnwrap(withZero).usageEvents.map(\.recordedCostUSD), [0.125, 0])

        try exec("""
        UPDATE session_message SET data = json_remove(data, '$.cost') WHERE id = 'msg_native_a2';
        """)
        let withMissingCost = await engine.telemetry(for: session)
        XCTAssertEqual(try XCTUnwrap(withMissingCost).usageEvents.map(\.recordedCostUSD), [0.125, nil])
    }

    func testZeroTokenRecordedCostSurvivesColdAndIndexedEconomicsReads() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        UPDATE session_message
        SET data = json_set(json_remove(data, '$.cost'), '$.tokens',
            json('{"input":0,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}'))
        WHERE id IN ('msg_native_a1', 'msg_native_a2');
        UPDATE session_message SET data = json_set(data, '$.cost', 0) WHERE id = 'msg_native_a1';
        """)
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let result = await engine.economicsIndexEvidence(for: selected("ses_native"))
        let evidence = try XCTUnwrap(result)
        let telemetry = evidence.telemetry
        XCTAssertEqual(telemetry.usageEvents.map(\.topLineTokens), [0, 0])
        XCTAssertEqual(telemetry.sessionRecordedCostUSD, 0)
        XCTAssertNil(telemetry.costEstimate?.apiEquivalentUSD)

        let first = try XCTUnwrap(telemetry.usageEvents.first)
        let date = try XCTUnwrap(first.completedAt ?? first.observedAt)
        let period = EconomicsPeriod(start: date.addingTimeInterval(-1), end: date.addingTimeInterval(1))
        let cold = EconomicsEventSelection.select(from: telemetry, period: period)
        XCTAssertEqual(cold.eventsInPeriod.map(\.recordedCostUSD), [0])

        let made = try makeTestIndexDB()
        defer { made.cleanup() }
        let key = EconomicsTelemetryIndexKey(source: .opencode, sessionID: "ses_native")
        try await made.db.upsertEconomicsTelemetry(EconomicsTelemetryIndexEntry(
            source: key.source, sessionID: key.sessionID, revisionKey: evidence.revisionKey,
            parserVersion: SessionTelemetry.parserVersion, durableAccountHash: nil,
            referenceDate: Date(timeIntervalSince1970: 100), telemetry: telemetry))
        let matching = try await made.db.economicsTelemetryLookups(keys: [key], periodStart: period.start, periodEnd: period.end)
        let stored = try XCTUnwrap(matching.first?.telemetry)
        XCTAssertEqual(EconomicsEventSelection.select(from: stored, period: period).eventsInPeriod, cold.eventsInPeriod)
        let outside = try await made.db.economicsTelemetryLookups(
            keys: [key], periodStart: date.addingTimeInterval(2), periodEnd: date.addingTimeInterval(120))
        XCTAssertNil(outside.first?.telemetry)
    }

    func testLegacyTotalOnlyRowRetainsCostWithoutInventingTokenComponents() async throws {
        try createV1Tables()
        try exec("""
        DROP TABLE part;
        INSERT INTO session VALUES ('ses_legacy', 'proj', NULL, 's', '/tmp', 'Legacy', '1.0',
            1000, 3000, NULL, NULL);
        INSERT INTO message VALUES ('legacy_total', 'ses_legacy', 2000, 2000,
            '{"role":"assistant","tokens":{"total":41},"cost":0.004}');
        """)
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let result = await engine.telemetry(for: selected("ses_legacy"))
        let telemetry = try XCTUnwrap(result)
        XCTAssertEqual(telemetry.sessionRecordedCostUSD, 0.004)
        XCTAssertEqual(telemetry.usageSummary?.recordedTotalTokens, 41)
        XCTAssertEqual(telemetry.usageSummary?.hasComponentBreakdown, false)
        XCTAssertNil(telemetry.sessionOwnedTopLineTokens)
        XCTAssertNil(telemetry.costEstimate?.apiEquivalentUSD)
        XCTAssertEqual(telemetry.usageEvents.first?.hasTokenComponents, false)
    }

    func testLegacyCostOnlyRequestKeepsOtherRequestsPricable() async throws {
        try createV1Tables()
        try exec("""
        DROP TABLE part;
        INSERT INTO session VALUES ('ses_mixed', 'proj', NULL, 's', '/tmp', 'Mixed', '1.0', 1000, 3000, NULL, NULL);
        INSERT INTO message VALUES ('with_token_components', 'ses_mixed', 2000, 2000,
            '{"role":"assistant","modelID":"deepseek-v4.1-flash-free","tokens":{"input":100,"output":10}}');
        INSERT INTO message VALUES ('with_cost_only', 'ses_mixed', 2500, 2500,
            '{"role":"assistant","cost":0.004}');
        """)
        let telemetry = try await telemetry(for: "ses_mixed")
        XCTAssertEqual(telemetry.sessionRecordedCostUSD, 0.004)
        XCTAssertEqual(telemetry.usageSummary?.hasComponentBreakdown, true)
        XCTAssertEqual(telemetry.sessionOwnedTopLineTokens, 110)
        XCTAssertNotNil(telemetry.costEstimate?.apiEquivalentUSD)
    }

    func testSessionListReusesSharedCostLookupAndInvalidatesWALAndPriceChanges() async throws {
        actor Reads {
            var count = 0
            func increment() { count += 1 }
        }
        try createV2Tables()
        try insertNativeV2Session()
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        try exec("""
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        WITH RECURSIVE seq(n) AS (SELECT 100 UNION ALL SELECT n+1 FROM seq WHERE n<2099)
        INSERT INTO session_message
        SELECT 'large_' || n, 'ses_native', 'assistant', n, 9030, 9030,
               json_remove(data, '$.cost')
        FROM seq, session_message WHERE id='msg_native_a2';
        """, using: writer)
        let prices = RunwayPriceTable(loadBundled: true, readCache: false)
        let engine = SessionTelemetryEngine(priceTable: prices)
        let reads = Reads()
        let loader = SessionListCostLoader { session, snapshot in
            await reads.increment()
            return await engine.economicsIndexEvidence(for: session, priceSnapshot: snapshot)?.telemetry
        }
        let session = selected("ses_native")
        let original = prices.snapshot()
        async let first = loader.costs(for: session, prices: original)
        async let second = loader.costs(for: session, prices: original)
        let sameRow = await (first, second)
        XCTAssertEqual(sameRow.0, sameRow.1)
        XCTAssertEqual(sameRow.0?.recorded, 0)
        for _ in 0..<8 {
            let end = await loader.costs(for: session, prices: original)
            XCTAssertEqual(end, sameRow.0)
        }
        let initialCount = await reads.count
        XCTAssertEqual(initialCount, 1)

        try exec("UPDATE session_message SET data = json_set(data, '$.cost', 0.004) WHERE id = 'msg_native_a1';",
                 using: writer)
        let updated = await loader.costs(for: session, prices: original)
        XCTAssertEqual(updated?.recorded, 0.004)
        let changed = RunwayPriceSnapshot(models: [:], updatedDate: original.updatedDate, revision: -1,
                                          manifestFingerprint: "replacement-prices")
        let repriced = await loader.costs(for: session, prices: changed)
        XCTAssertEqual(repriced?.recorded, 0.004)
        XCTAssertNil(repriced?.apiEquivalent)
        let finalCount = await reads.count
        XCTAssertEqual(finalCount, 3)
    }

    func testForkRecordedCostRequiresCreationAndRevisionTracksTypeAndCreation() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        UPDATE session_v2 SET parent_id='parent' WHERE id='ses_native';
        UPDATE session_message SET time_created=0, data=json_set(data, '$.cost', 0.004) WHERE id='msg_native_a1';
        """)
        let session = selected("ses_native")
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let missingCreation = OpenCodeSqliteReader.telemetryRevision(for: session)
        let unknown = await engine.telemetry(for: session)
        XCTAssertNil(unknown?.sessionRecordedCostUSD)
        XCTAssertNotNil(unknown?.usageSummary?.unavailableReason)

        try exec("UPDATE session_message SET time_created=9002 WHERE id='msg_native_a1';")
        let ownedCreation = OpenCodeSqliteReader.telemetryRevision(for: session)
        XCTAssertNotEqual(missingCreation, ownedCreation)
        let corrected = await engine.telemetry(for: session)
        XCTAssertEqual(corrected?.sessionRecordedCostUSD, 0.004)

        try exec("UPDATE session_message SET type='system' WHERE id='msg_native_a1';")
        XCTAssertNotEqual(ownedCreation, OpenCodeSqliteReader.telemetryRevision(for: session))
        let changedType = await engine.telemetry(for: session)
        XCTAssertEqual(changedType?.sessionRecordedCostUSD, 0)
    }

    func testCostOnlyCompactionPreservesRecordedSpendAndOtherTokenEvidence() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('cost_only_compaction', 'ses_native', 'compaction', 10, 9070, 9200,
            '{"time":{"created":9070},"status":"completed","reason":"auto","summary":"s","cost":0.004}');
        """)
        let telemetry = try await telemetry(for: "ses_native")
        XCTAssertEqual(telemetry.sessionRecordedCostUSD, 0.004)
        XCTAssertEqual(telemetry.usageSummary?.topLineTokens, 171)
        let completion = Date(timeIntervalSince1970: 9.2)
        let period = EconomicsPeriod(start: Date(timeIntervalSince1970: 9.15), end: Date(timeIntervalSince1970: 10))
        let cost = try XCTUnwrap(EconomicsEventSelection.select(from: telemetry, period: period).eventsInPeriod.first)
        XCTAssertEqual(cost.recordedCostUSD, 0.004)
        XCTAssertEqual(cost.hasTokenComponents, false)
        XCTAssertEqual(cost.completedAt, completion)
    }

    func testRevisionChangesWhenASessionMessageRowChanges() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let session = selected("ses_native")

        let beforeValue = await engine.telemetry(for: session)
        XCTAssertEqual(try XCTUnwrap(beforeValue).usageSummary?.topLineTokens, 171)

        try exec("""
        UPDATE session_message
        SET data = replace(data, '"input":50,', '"input":60,')
        WHERE id = 'msg_native_a2';
        """)

        let afterValue = await engine.telemetry(for: session)
        XCTAssertEqual(try XCTUnwrap(afterValue).usageSummary?.topLineTokens, 181)
        XCTAssertEqual(engine.parseCount, 2, "a changed session_message row must invalidate the cache")
    }

    func testUntouchedMigratedSessionKeepsReadingV1Rows() throws {
        // OpenCode's v1→v2 copy can drop assistant steps. When the copy is not
        // newer than the v1 row, the complete v1 rows stay authoritative.
        try createV1Tables()
        try createV2Tables()
        try exec("""
        INSERT INTO session VALUES ('ses_copy', 'proj', NULL, 'c', '/tmp/repo', 'Original', '1.19.3',
            1000, 3000, NULL, NULL);
        INSERT INTO message VALUES ('msg_u', 'ses_copy', 1000, 1000, '{"role":"user","time":{"created":1000}}');
        INSERT INTO part VALUES ('prt_u', 'msg_u', 'ses_copy', 1000, 1000, '{"type":"text","text":"question"}');
        INSERT INTO message VALUES ('msg_a', 'ses_copy', 2000, 2000, '{"role":"assistant","time":{"created":2000}}');
        INSERT INTO part VALUES ('prt_a', 'msg_a', 'ses_copy', 2000, 2000, '{"type":"text","text":"v1 answer"}');
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, time_created, time_updated)
        VALUES ('ses_copy', 'proj', 'c', '/tmp/repo', 'Original', '1.19.3', 1000, 3000);
        INSERT INTO session_message VALUES ('msg_u', 'ses_copy', 'user', 0, 1000, 1000,
            '{"time":{"created":1000},"text":"question"}');
        """)

        let listed = try XCTUnwrap(OpenCodeSqliteReader.listSessions(customRoot: dbURL.path).first)
        XCTAssertEqual(listed.eventCount, 2, "the v1 row with both messages is listed")
        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_copy"))
        XCTAssertTrue(full.events.contains { $0.kind == .assistant && $0.text == "v1 answer" })
    }

    // MARK: - Review follow-ups

    func testSessionArchivedOnlyInV2IsHiddenEvenWithoutATimestampChange() throws {
        try createV1Tables()
        try createV2Tables()
        try insertSameAgeCopy(id: "ses_arch_v2", v1Archived: nil, v2Archived: 4000)
        try insertSameAgeCopy(id: "ses_arch_v2_newer", v1Archived: nil, v2Archived: 4000, v2Updated: 3500)

        let ids = try XCTUnwrap(OpenCodeSqliteReader.listSessionsIfReadable(customRoot: dbURL.path)).map(\.id)
        XCTAssertFalse(ids.contains("ses_arch_v2"), "archiving in OpenCode 2.x must hide the stale v1 copy")
        XCTAssertFalse(ids.contains("ses_arch_v2_newer"))
        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_arch_v2"))
        XCTAssertTrue(full.events.contains { $0.text == "v2 copy" }, "list and load pick the same store")
    }

    func testSessionArchivedOnlyInV1StaysHiddenAndLoadsFromV1() throws {
        try createV1Tables()
        try createV2Tables()
        try insertSameAgeCopy(id: "ses_arch_v1", v1Archived: 4000, v2Archived: nil)

        let ids = try XCTUnwrap(OpenCodeSqliteReader.listSessionsIfReadable(customRoot: dbURL.path)).map(\.id)
        XCTAssertFalse(ids.contains("ses_arch_v1"), "the unarchived v2 copy must not resurface it")
        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_arch_v1"))
        XCTAssertTrue(full.events.contains { $0.text == "v1 copy" })
    }

    func testUnreadableV1StoreFailsTheListInsteadOfHidingV1Sessions() throws {
        // A v1 `session` table the list query cannot read (here: no title or
        // directory column) must not look like an empty v1 store.
        try exec("""
        CREATE TABLE session (id TEXT PRIMARY KEY, time_updated INTEGER NOT NULL, time_archived INTEGER);
        INSERT INTO session VALUES ('ses_hidden_v1', 1000, NULL);
        """)
        try createV2Tables()
        try insertNativeV2Session()

        XCTAssertNil(OpenCodeSqliteReader.listSessionsIfReadable(customRoot: dbURL.path))
    }

    func testAssistantStepWithoutTokensMakesUsageUnavailable() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('msg_no_tokens', 'ses_native', 'assistant', 10, 9070, 9070,
            '{"time":{"created":9070},"agent":"build","model":{"id":"m","providerID":"p"},"cost":0.004,"content":[{"type":"text","text":"x"}]}');
        """)

        let telemetry = try await telemetry(for: "ses_native")
        XCTAssertNotNil(telemetry.usageSummary?.unavailableReason,
                        "a step without usage evidence must not leave the other steps' sum looking complete")
        XCTAssertEqual(telemetry.usageSummary?.topLineTokens, 0)
        XCTAssertEqual(telemetry.sessionRecordedCostUSD, 0.004)
        XCTAssertTrue(telemetry.usageEvents.allSatisfy { $0.hasTokenComponents == false })
        XCTAssertNil(telemetry.costEstimate?.apiEquivalentUSD)
    }

    func testAssistantStepWithMalformedTokensMakesUsageUnavailable() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('msg_bad_tokens', 'ses_native', 'assistant', 10, 9070, 9070,
            '{"time":{"created":9070},"agent":"build","model":{"id":"m","providerID":"p"},"content":[],"tokens":{"input":"12","output":1}}');
        """)

        let telemetry = try await telemetry(for: "ses_native")
        XCTAssertNotNil(telemetry.usageSummary?.unavailableReason)
        XCTAssertEqual(telemetry.usageEvents.map(\.recordedCostUSD), [0, 0])
        XCTAssertTrue(telemetry.usageEvents.allSatisfy { $0.topLineTokens == 0 && $0.hasTokenComponents == false })
        XCTAssertNil(telemetry.costEstimate?.apiEquivalentUSD)
    }

    func testCompactionUsageCountsAndCompactionWithoutUsageDoesNot() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('msg_compact_used', 'ses_native', 'compaction', 10, 9070, 9070,
            '{"time":{"created":9070},"status":"completed","reason":"auto","summary":"s","recent":"r","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"},"tokens":{"input":20,"output":4,"reasoning":0,"cache":{"read":0,"write":0}}}');
        INSERT INTO session_message VALUES ('msg_compact_free', 'ses_native', 'compaction', 11, 9080, 9080,
            '{"time":{"created":9080},"status":"completed","reason":"manual","summary":"s","recent":"r"}');
        """)

        let telemetry = try await telemetry(for: "ses_native")
        XCTAssertNil(telemetry.usageSummary?.unavailableReason)
        XCTAssertEqual(telemetry.usageEvents.count, 3)
        XCTAssertEqual(telemetry.usageSummary?.topLineTokens, 171 + 24)
    }

    func testFileOnlyAndMixedUserTurnsAreVisible() throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('msg_file_only', 'ses_native', 'user', 10, 9070, 9070,
            '{"time":{"created":9070},"text":"","files":[{"mime":"image/png","name":"/Users/me/Shot 1.png","data":"iVBORw0KGgo="}],"agents":[]}');
        INSERT INTO session_message VALUES ('msg_mixed', 'ses_native', 'user', 11, 9080, 9080,
            '{"time":{"created":9080},"text":"match this layout","files":[{"mime":"application/pdf","name":"spec.pdf","data":"JVBERi0="}],"agents":[]}');
        """)

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        let users = full.events.filter { $0.kind == .user }
        XCTAssertTrue(users.contains { $0.text == "[Attached: Shot 1.png]" })
        XCTAssertTrue(users.contains { $0.text == "match this layout\n\n[Attached: spec.pdf]" })
        XCTAssertFalse(users.contains { ($0.text ?? "").isEmpty }, "no empty user turns")
        XCTAssertTrue(full.events.contains { $0.kind == .meta && $0.text == "[OpenCode part: file]" },
                      "the attachment payload stays available as metadata")
    }

    func testAssistantContentKeepsItsOrderWithinOneStep() throws {
        try createV2Tables()
        try insertNativeV2Session()
        try exec("""
        INSERT INTO session_message VALUES ('msg_ordered', 'ses_native', 'assistant', 10, 9070, 9070,
            '{"time":{"created":9070},"agent":"build","model":{"id":"m","providerID":"p"},"content":[{"type":"text","text":"first I look"},{"type":"tool","id":"call_ls","name":"shell","state":{"status":"completed","input":{"command":"ls"},"content":[{"type":"text","text":"a.txt"}]},"time":{"created":9071,"completed":9072}},{"type":"text","text":"then I answer"}],"tokens":{"input":1,"output":1,"reasoning":0,"cache":{"read":0,"write":0}}}');
        """)

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        let step = full.events.filter { $0.messageID == "msg_ordered" || $0.messageID == "call_ls" }
            .filter { $0.kind != .meta }
        XCTAssertEqual(step.map(\.kind), [.assistant, .tool_call, .tool_result, .assistant])
        XCTAssertEqual(step.first?.text, "first I look")
        XCTAssertEqual(step.last?.text, "then I answer")
    }

    func testCancelledV2LoadReturnsNilInsteadOfAPartialTranscript() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let path = dbURL.path

        let task = Task.detached { () -> Session? in
            // The sleep throws once the task is cancelled; the load then runs
            // with Task.isCancelled already true.
            try? await Task.sleep(nanoseconds: 200_000_000)
            return OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: "ses_native")
        }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertNotNil(OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: "ses_native"),
                        "the same load succeeds when not cancelled")
    }

    func testCancellationMidScanReturnsNilAndStopsReading() async throws {
        try createV2Tables()
        try insertNativeV2Session() // six session_message rows
        let path = dbURL.path

        let outcome = await Task.detached { () -> (session: Session?, rowsRead: Int) in
            var rowsRead = 0
            let session = OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: "ses_native") { count in
                rowsRead = count
                // Cancel the running load after its second row.
                if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return (session, rowsRead)
        }.value

        XCTAssertNil(outcome.session, "rows already collected must not escape as a full transcript")
        XCTAssertEqual(outcome.rowsRead, 2, "the scan stops at the next row after cancellation")
    }

    func testCancelledLoadOfEmptyV2SessionReturnsNil() async throws {
        try createV2Tables()
        try exec("""
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, time_created, time_updated)
        VALUES ('ses_empty', 'proj', 'e', '/tmp/repo', 'Empty', '2.1.1', 1000, 1000);
        """)
        let path = dbURL.path

        let task = Task.detached { () -> Session? in
            try? await Task.sleep(nanoseconds: 200_000_000)
            return OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: "ses_empty")
        }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result, "a cancelled load reports cancellation even when there are no rows to read")
        XCTAssertNotNil(OpenCodeSqliteReader.loadFullSession(customRoot: path, sessionID: "ses_empty"))
    }

    func testGeneratedTitleFallsBackToAttachmentNamesForFileOnlyFirstPrompt() throws {
        try createV2Tables()
        try exec("""
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, time_created, time_updated)
        VALUES ('ses_file_title', 'proj', 'f', '/tmp/repo', 'New session - 2026-10-20T19:14:36.000Z', '2.1.1', 1000, 2000);
        INSERT INTO session_message VALUES ('msg_ft_u', 'ses_file_title', 'user', 0, 1000, 1000,
            '{"time":{"created":1000},"text":"","files":[{"mime":"image/png","name":"/Users/me/Shot 1.png","data":"iVBORw0KGgo="}],"agents":[]}');
        """)

        let listed = try XCTUnwrap(OpenCodeSqliteReader.listSessions(customRoot: dbURL.path).first)
        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_file_title"))
        XCTAssertTrue(listed.title.contains("Shot 1.png"), "got \(listed.title)")
        XCTAssertEqual(listed.title, full.title, "list and transcript agree on the fallback title")
    }

    func testV1UserMessageWithObjectDiffsKeepsItsPrompt() throws {
        // OpenCode stores summary.diffs as {file, patch} objects. Decoding them
        // as strings used to drop the whole user message.
        try createV1Tables()
        try exec("""
        INSERT INTO session VALUES ('ses_diffs', 'proj', NULL, 'd', '/tmp/repo', 'Diffs', '1.19.3', 1000, 2000, NULL, NULL);
        INSERT INTO message VALUES ('msg_d', 'ses_diffs', 1000, 1000,
            '{"role":"user","time":{"created":1000},"summary":{"diffs":[{"file":"a.swift","patch":"@@"}]}}');
        INSERT INTO part VALUES ('prt_d', 'msg_d', 'ses_diffs', 1000, 1000, '{"type":"text","text":"implement the fix"}');
        """)

        let full = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_diffs"))
        XCTAssertTrue(full.events.contains { $0.kind == .user && $0.text == "implement the fix" })
    }

    func testAdapterTurnsCompactionUsageIntoStepFinish() {
        let adapted = OpenCodeV2MessageAdapter.adapt(
            rowID: "msg_compact",
            type: "compaction",
            timeCreatedMillis: 1_000,
            data: ["status": "completed", "reason": "auto", "summary": "s", "recent": "r",
                   "model": ["id": "m", "providerID": "p"],
                   "tokens": ["input": 1, "output": 2, "reasoning": 0, "cache": ["read": 0, "write": 0]]])
        let stepFinish = adapted.parts.first { ($0.dict["type"] as? String) == "step-finish" }
        XCTAssertEqual(stepFinish?.dict["modelID"] as? String, "m")
        XCTAssertNotNil(stepFinish?.dict["tokens"])
    }

    func testAdapterKeepsUnknownRowTypesAsMeta() {
        let adapted = OpenCodeV2MessageAdapter.adapt(
            rowID: "msg_future",
            type: "future-kind",
            timeCreatedMillis: 1_000,
            data: ["time": ["created": 1_000], "payload": "x"])
        XCTAssertEqual(adapted.message["role"] as? String, "system")
        XCTAssertEqual(adapted.parts.count, 1)
        XCTAssertEqual(adapted.parts.first?.dict["type"] as? String, "future-kind")
    }

    func testAdapterKeepsOctoberFixtureRowsAsMeta() throws {
        // CLI 2.1.4: model-switched rows, idle rows with a failed outcome and
        // its error, and synthetic background-job notices.
        for name in ["model-switched", "idle-failed", "synthetic-job"] {
            let url = FixturePaths.stage0FixtureURL("agents/opencode/sqlite_v2/session_message/\(name).json")
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let type = try XCTUnwrap(row["type"] as? String)
            let data = try XCTUnwrap(row["data"] as? [String: Any])
            let adapted = OpenCodeV2MessageAdapter.adapt(rowID: "msg_\(name)", type: type, timeCreatedMillis: 1_000, data: data)
            XCTAssertEqual(adapted.message["role"] as? String, "system", name)
            XCTAssertEqual(adapted.parts.count, 1, name)
            XCTAssertEqual(adapted.parts.first?.dict["type"] as? String, type, name)
            XCTAssertFalse(adapted.parts.contains { ($0.dict["type"] as? String) == "step-finish" }, name)
        }
    }

    func testFailedRequestRowKeepsTheSessionUsageTotal() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let url = FixturePaths.stage0FixtureURL("agents/opencode/sqlite_v2/session_message/assistant-failed.json")
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["data"]), options: [.sortedKeys])
        try exec("""
        INSERT INTO session_message VALUES ('msg_failed', 'ses_native', 'assistant', 6, 9070, 9070,
            \(sql(String(decoding: data, as: UTF8.self))));
        """)

        let usage = try await telemetry(for: "ses_native")
        XCTAssertNil(usage.usageSummary?.unavailableReason, "a refused request used no tokens")
        XCTAssertEqual(usage.usageEvents.count, 2)
        XCTAssertEqual(usage.usageSummary?.topLineTokens, 171)
    }

    func testSessionOfOnlyRefusedRequestsHasNoUsageRatherThanUnavailable() async throws {
        try createV2Tables()
        try exec("""
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, model, time_created, time_updated)
        VALUES ('ses_refused', 'proj', 'r', '/tmp/v2repo', 'Refused', '2.2.0', '{"id":"m","providerID":"p"}', 9000, 9100);
        INSERT INTO session_message VALUES ('msg_r_u', 'ses_refused', 'user', 0, 9000, 9000,
            '{"time":{"created":9000},"text":"hi","files":[],"agents":[]}');
        INSERT INTO session_message VALUES ('msg_r_sh', 'ses_refused', 'shell', 1, 9001, 9001,
            '{"time":{"created":9001,"completed":9002},"shellID":"sh","command":"pwd","status":"exited","exit":0}');
        INSERT INTO session_message VALUES ('msg_r_a', 'ses_refused', 'assistant', 2, 9010, 9010,
            '{"time":{"created":9010,"completed":9011},"model":{"id":"m","providerID":"p"},"content":[],"finish":"error","error":{"type":"provider.free-limit","status":429,"retryAfterMs":1}}');
        """)
        let usage = try await telemetry(for: "ses_refused")
        XCTAssertNil(usage.usageSummary?.unavailableReason, "every request was refused: zero is proven")
        XCTAssertTrue(usage.usageEvents.isEmpty)

        try exec("""
        UPDATE session_message SET data = replace(data, 'provider.free-limit', 'provider.error')
            WHERE id = 'msg_r_a';
        UPDATE session_message SET data = replace(data, '"status":429', '"status":500') WHERE id = 'msg_r_a';
        """)
        let generic = try await telemetry(for: "ses_refused")
        XCTAssertNotNil(generic.usageSummary?.unavailableReason, "a generic error's usage is unknown")
    }

    func testAbortedEmptyStepKeepsTheSessionUsageTotal() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let before = try await telemetry(for: "ses_native")
        try exec("""
        INSERT INTO session_message VALUES ('msg_aborted', 'ses_native', 'assistant', 6, 9070, 9070,
            '{"time":{"created":9070,"completed":9071},"agent":"build","model":{"id":"m","providerID":"p"},"content":[],"finish":"error","error":{"type":"aborted","message":"Step interrupted"}}');
        """)
        let usage = try await telemetry(for: "ses_native")
        XCTAssertNil(usage.usageSummary?.unavailableReason, "an interrupted step with no output recorded no usage")
        XCTAssertEqual(usage.usageSummary?.topLineTokens, before.usageSummary?.topLineTokens)

        try exec("""
        UPDATE session_message SET data = replace(data, '"content":[]', '"content":[{"type":"text","text":"half"}]')
            WHERE id = 'msg_aborted';
        """)
        let partial = try await telemetry(for: "ses_native")
        XCTAssertNotNil(partial.usageSummary?.unavailableReason, "an interrupted step that streamed output has unknown usage")
    }

    func testReaderKeepsOctoberFixtureRowsAsMetaWithoutPromptsOrUsage() async throws {
        try createV2Tables()
        try insertNativeV2Session()
        let before = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))

        for (offset, name) in ["model-switched", "idle-failed", "synthetic-job"].enumerated() {
            let url = FixturePaths.stage0FixtureURL("agents/opencode/sqlite_v2/session_message/\(name).json")
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let type = try XCTUnwrap(row["type"] as? String)
            let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["data"]), options: [.sortedKeys])
            let created = 9070 + offset
            try exec("""
            INSERT INTO session_message VALUES (\(sql("msg_oct_\(offset)")), 'ses_native', \(sql(type)), \(6 + offset),
                \(created), \(created), \(sql(String(decoding: data, as: UTF8.self))));
            """)
        }

        let after = try XCTUnwrap(OpenCodeSqliteReader.loadFullSession(customRoot: dbURL.path, sessionID: "ses_native"))
        XCTAssertEqual(after.events.filter { $0.kind != .meta }.map(\.id),
                       before.events.filter { $0.kind != .meta }.map(\.id),
                       "the October rows add no prompt, reply or tool event")
        for offset in 0..<3 {
            let rowEvents = after.events.filter { $0.messageID == "msg_oct_\(offset)" }
            XCTAssertFalse(rowEvents.isEmpty, "October row \(offset) must survive the reader")
            XCTAssertTrue(rowEvents.allSatisfy { $0.kind == .meta }, "October row \(offset) must stay meta")
        }
        let usage = try await telemetry(for: "ses_native")
        XCTAssertNil(usage.usageSummary?.unavailableReason, "a failed idle row must not make usage unavailable")
        XCTAssertEqual(usage.usageEvents.count, 2, "the October rows add no usage")
        XCTAssertEqual(usage.usageSummary?.topLineTokens, 171)
    }

    // MARK: - Fixture

    private func telemetry(for id: String) async throws -> SessionTelemetry {
        let engine = SessionTelemetryEngine(priceTable: RunwayPriceTable(loadBundled: true, readCache: false))
        let value = await engine.telemetry(for: selected(id))
        return try XCTUnwrap(value)
    }

    /// A migrated session present in both stores with the same time_updated
    /// (3000) unless `v2Updated` says otherwise.
    private func insertSameAgeCopy(id: String, v1Archived: Int?, v2Archived: Int?, v2Updated: Int = 3000) throws {
        let v1Archive = v1Archived.map(String.init) ?? "NULL"
        let v2Archive = v2Archived.map(String.init) ?? "NULL"
        try exec("""
        INSERT INTO session VALUES (\(sql(id)), 'proj', NULL, 's', '/tmp/repo', 'Copy', '1.19.3', 1000, 3000, \(v1Archive), NULL);
        INSERT INTO message VALUES (\(sql(id + "_m")), \(sql(id)), 1000, 1000, '{"role":"user","time":{"created":1000}}');
        INSERT INTO part VALUES (\(sql(id + "_p")), \(sql(id + "_m")), \(sql(id)), 1000, 1000, '{"type":"text","text":"v1 copy"}');
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, time_created, time_updated, time_archived)
        VALUES (\(sql(id)), 'proj', 's', '/tmp/repo', 'Copy', '1.19.3', 1000, \(v2Updated), \(v2Archive));
        INSERT INTO session_message VALUES (\(sql(id + "_m")), \(sql(id)), 'user', 0, 1000, 1000,
            '{"time":{"created":1000},"text":"v2 copy"}');
        """)
    }

    private func selected(_ id: String) -> Session {
        Session(id: id, source: .opencode, startTime: nil, endTime: nil, model: nil,
                filePath: dbURL.path, eventCount: 0, events: [])
    }

    private func createV1Tables() throws {
        try exec("""
        CREATE TABLE session (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, parent_id TEXT, slug TEXT NOT NULL,
            directory TEXT NOT NULL, title TEXT NOT NULL, version TEXT NOT NULL,
            time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, time_archived INTEGER, model TEXT
        );
        CREATE TABLE message (
            id TEXT PRIMARY KEY, session_id TEXT NOT NULL,
            time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL
        );
        CREATE TABLE part (
            id TEXT PRIMARY KEY, message_id TEXT NOT NULL, session_id TEXT NOT NULL,
            time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL
        );
        """)
    }

    private func createV2Tables(using writer: OpaquePointer? = nil) throws {
        try exec("""
        CREATE TABLE session_v2 (
            id TEXT PRIMARY KEY, project_id TEXT NOT NULL, workspace_id TEXT, parent_id TEXT,
            fork_session_id TEXT, fork_boundary TEXT, slug TEXT NOT NULL, directory TEXT NOT NULL,
            path TEXT, title TEXT, version TEXT NOT NULL, agent TEXT, model TEXT,
            cost REAL DEFAULT 0 NOT NULL, tokens_input INTEGER DEFAULT 0 NOT NULL,
            time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL,
            time_archived INTEGER, time_suspended INTEGER
        );
        CREATE TABLE session_message (
            id TEXT PRIMARY KEY, session_id TEXT NOT NULL, type TEXT NOT NULL, seq INTEGER NOT NULL,
            time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL
        );
        CREATE UNIQUE INDEX session_message_session_seq_idx ON session_message (session_id, seq);
        """, using: writer)
    }

    private func createExternalParts() throws {
        try exec("""
        CREATE TABLE session_part (
            message_id TEXT NOT NULL, session_id TEXT NOT NULL, ordinal INTEGER NOT NULL,
            type TEXT NOT NULL, call_id TEXT, time_created INTEGER NOT NULL,
            time_updated INTEGER NOT NULL, data TEXT NOT NULL,
            PRIMARY KEY (message_id, ordinal)
        );
        CREATE INDEX session_part_session_message_ordinal_idx ON session_part (session_id, message_id, ordinal);
        """)
    }

    /// A v1 session that OpenCode 2.0 copied into session_v2 and then continued.
    private func insertMigratedSession() throws {
        try exec("""
        INSERT INTO session VALUES ('ses_migrated', 'proj', NULL, 'm', '/tmp/repo', 'Old v1 title', '1.19.3',
            1000, 2000, NULL, '{"id":"v1-model","providerID":"opencode"}');
        INSERT INTO message VALUES ('msg_old', 'ses_migrated', 1000, 1000, '{"role":"user","time":{"created":1000}}');
        INSERT INTO part VALUES ('prt_old', 'msg_old', 'ses_migrated', 1000, 1000, '{"type":"text","text":"old v1 text"}');
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, model, time_created, time_updated)
        VALUES ('ses_migrated', 'proj', 'm', '/tmp/repo', 'Migrated title', '1.19.3',
            '{"id":"v2-model","providerID":"opencode"}', 1000, 5000);
        INSERT INTO session_message VALUES ('msg_mig_u', 'ses_migrated', 'user', 0, 4000, 4000,
            '{"time":{"created":4000},"text":"continued in 2.0","files":[],"agents":[]}');
        """)
    }

    /// A v1 session the background copy has not reached yet.
    private func insertV1OnlySession() throws {
        try exec("""
        INSERT INTO session VALUES ('ses_v1_only', 'proj', NULL, 'o', '/tmp/repo', 'Not yet copied', '1.19.3',
            500, 1500, NULL, NULL);
        INSERT INTO message VALUES ('msg_v1_only', 'ses_v1_only', 500, 500, '{"role":"user","time":{"created":500}}');
        INSERT INTO part VALUES ('prt_v1_only', 'msg_v1_only', 'ses_v1_only', 500, 500, '{"type":"text","text":"v1 only"}');
        """)
    }

    private func insertNativeV2Session(title: String = "Native v2 session", using writer: OpaquePointer? = nil) throws {
        let model = #"{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"}"#
        try exec("""
        INSERT INTO session_v2 (id, project_id, slug, directory, title, version, model, time_created, time_updated)
        VALUES ('ses_native', 'proj', 'n', '/tmp/v2repo', \(sql(title)), '2.1.1', \(sql(model)), 9000, 9900);
        """, using: writer)
        let rows: [(String, String, Int, Int, String)] = [
            ("msg_native_sys", "system", 0, 9000,
             #"{"time":{"created":9000},"text":"The available tools have changed.","description":"tools changed"}"#),
            ("msg_native_u", "user", 1, 9001,
             #"{"time":{"created":9001},"text":"so no more Big Pickle in opencode?","files":[],"agents":[]}"#),
            ("msg_native_a1", "assistant", 2, 9002,
             #"{"time":{"created":9002,"streamed":9010,"completed":9020},"agent":"build","model":\#(model),"content":[{"type":"reasoning","text":"Check the catalog."},{"type":"tool","id":"call_exec","name":"execute","executed":false,"state":{"status":"completed","input":{"code":"return await tools.opencode.models({ query: \"pickle\" })"},"content":[{"type":"text","text":"{\"providers\":[]}"}]},"time":{"created":9003,"completed":9004}},{"type":"tool","id":"call_read","name":"read","state":{"status":"error","input":{"path":"/tmp/missing.swift"},"error":{"type":"tool.execution","message":"File not found: /tmp/missing.swift"}},"time":{"created":9005,"completed":9006}}],"finish":"tool-calls","cost":0,"tokens":{"input":100,"output":5,"reasoning":2,"cache":{"read":10,"write":0}}}"#),
            ("msg_native_a2", "assistant", 3, 9030,
             #"{"time":{"created":9030,"completed":9040},"agent":"build","model":\#(model),"content":[{"type":"text","text":"Big Pickle is still listed."}],"finish":"stop","cost":0,"tokens":{"input":50,"output":3,"reasoning":1,"cache":{"read":0,"write":0}}}"#),
            ("msg_native_sh", "shell", 4, 9050,
             #"{"time":{"created":9050,"completed":9051},"shellID":"sh_1","command":"git status","status":"exited","exit":0,"output":{"output":"nothing to commit, working tree clean","cursor":37,"size":37,"truncated":false}}"#),
            ("msg_native_idle", "idle", 5, 9060,
             #"{"time":{"created":9060},"outcome":"succeeded"}"#),
        ]
        for (id, type, seq, created, data) in rows {
            try exec("""
            INSERT INTO session_message VALUES (\(sql(id)), 'ses_native', \(sql(type)), \(seq), \(created), \(created), \(sql(data)));
            """, using: writer)
        }
    }

    private func sql(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func exec(_ statement: String, using writer: OpaquePointer? = nil) throws {
        var db = writer
        if writer == nil, sqlite3_open(dbURL.path, &db) != SQLITE_OK {
            sqlite3_close(db)
            throw NSError(domain: "OpenCodeV2Fixture", code: 1)
        }
        defer { if writer == nil { sqlite3_close(db) } }
        var error: UnsafeMutablePointer<Int8>?
        guard sqlite3_exec(db, statement, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown SQLite error"
            sqlite3_free(error)
            throw NSError(domain: "OpenCodeV2Fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
