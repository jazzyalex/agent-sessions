import Foundation
import Darwin
import SQLite3

// MARK: - Antigravity Session Discovery

/// Discovery for Antigravity local brain stores.
/// Desktop/IDE: ~/.gemini/antigravity/brain/<conversation-id>/ holds either
/// `.system_generated/logs/transcript.jsonl` (desktop app) or legacy `*.md` artifacts.
/// CLI: ~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl.
final class AntigravitySessionDiscovery: SessionDiscovery {
    struct DiscoverySnapshot {
        var files: [URL]
        var authoritativeRoots: [URL]
        var surfacesByPath: [String: SessionSurface] = [:]
        var shadowedPaths: Set<String> = []

        func isAuthoritative(path: String) -> Bool {
            let needle = AntigravitySessionDiscovery.normalizedPath(path)
            for root in authoritativeRoots {
                let base = AntigravitySessionDiscovery.normalizedPath(root.path)
                if needle == base || needle.hasPrefix(base + "/") { return true }
            }
            return false
        }
    }

    static func normalizedPath(_ path: String) -> String {
        // Resolve the closest existing ancestor too. macOS reports both /var and
        // /private/var, and a confirmed missing transcript still needs the same
        // comparison key as the surviving brain root.
        let standardized = URL(fileURLWithPath: path).standardizedFileURL
        var current = standardized
        var unchecked: [String] = []
        while true {
            if let buffer = realpath(current.path, nil) {
                defer { free(buffer) }
                let resolved = String(cString: buffer)
                guard !unchecked.isEmpty else { return resolved }
                let base = resolved == "/" ? "" : resolved
                return base + "/" + unchecked.reversed().joined(separator: "/")
            }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path, !current.lastPathComponent.isEmpty else {
                return standardized.path
            }
            unchecked.append(current.lastPathComponent)
            current = parent
        }
    }

    private let customRoot: String?
    private let cliRoot: String?
    private let cliTranscriptProbe: (URL) throws -> Bool

    init(
        customRoot: String? = nil,
        cliRoot: String? = nil,
        cliTranscriptProbe: ((URL) throws -> Bool)? = nil
    ) {
        self.customRoot = customRoot
        self.cliRoot = cliRoot
        self.cliTranscriptProbe = cliTranscriptProbe ?? Self.defaultCLITranscriptProbe
    }

    func sessionsRoot() -> URL {
        if let custom = customRoot, !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath).standardizedFileURL
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity/brain")
    }

    private func cliSessionsRoot() -> URL {
        if let c = cliRoot, !c.isEmpty { return URL(fileURLWithPath: c) }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity-cli/brain")
    }

    func discoverSnapshot() -> DiscoverySnapshot {
        let fm = FileManager.default
        let markdownRoot = sessionsRoot()
        let cliRootURL = cliSessionsRoot()
        let desktop = scanDesktopSnapshot(root: markdownRoot, fm: fm)
        let cli = scanCLISnapshot(root: cliRootURL, fm: fm)
        var files = Self.dedupedByConversation(desktop.files + cli.files, mtime: mtime)
        files.sort {
            let left = mtime($0), right = mtime($1)
            return left == right ? $0.path < $1.path : left > right
        }
        var roots: [URL] = []
        if desktop.authoritative { roots.append(markdownRoot) }
        if cli.authoritative { roots.append(cliRootURL) }
        var surfaces: [String: SessionSurface] = [:]
        for file in desktop.files { surfaces[Self.normalizedPath(file.path)] = .desktop }
        // If the override points at the CLI brain, its transcripts still belong to CLI.
        for file in cli.files { surfaces[Self.normalizedPath(file.path)] = .cli }
        let selectedPaths = Set(files.map { Self.normalizedPath($0.path) })
        let shadowedPaths = Set(surfaces.keys).subtracting(selectedPaths)
        return DiscoverySnapshot(files: files, authoritativeRoots: roots, surfacesByPath: surfaces,
                                 shadowedPaths: shadowedPaths)
    }

    /// One session per conversation id. A transcript is the whole conversation, so it
    /// replaces the markdown artifacts of the same conversation (their ids are
    /// `<conversation>#<artifact>`, never the bare id). Transcripts share the bare
    /// conversation id as their session id, so when both brain roots hold one for the
    /// same conversation only the newer file is kept. Callers pass desktop first
    /// so an exact timestamp tie consistently retains the desktop copy.
    static func dedupedByConversation(_ files: [URL], mtime: (URL) -> Date) -> [URL] {
        var transcriptByConversation: [String: URL] = [:]
        for url in files where url.pathExtension.lowercased() == "jsonl" {
            guard let id = AntigravityTranscriptParser.conversationID(for: url) else { continue }
            if let existing = transcriptByConversation[id], mtime(existing) >= mtime(url) { continue }
            transcriptByConversation[id] = url
        }
        var emitted = Set<String>()
        return files.filter { url in
            guard emitted.insert(normalizedPath(url.path)).inserted else { return false }
            if url.pathExtension.lowercased() == "jsonl" {
                guard let id = AntigravityTranscriptParser.conversationID(for: url) else { return true }
                return transcriptByConversation[id] == url
            }
            guard let id = AntigravitySessionIDHelper.conversationID(fromArtifactURL: url) else { return true }
            return transcriptByConversation[id] == nil
        }
    }

    func discoverSessionFiles() -> [URL] {
        discoverSnapshot().files
    }

    /// Watch WAL as well as the main files because a conversation rename can
    /// commit without touching either transcript or the main database.
    func summaryMonitorSignatures() -> [(path: String, modifiedAt: Date)] {
        [sessionsRoot(), cliSessionsRoot()].flatMap { brain in
            let db = Self.summariesURL(for: brain)
            // The containing directory also changes when the database is removed.
            return [db.deletingLastPathComponent(), db, URL(fileURLWithPath: db.path + "-wal")]
                .compactMap { url -> (path: String, modifiedAt: Date)? in
                    guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                          let date = values.contentModificationDate else { return nil }
                    return (url.path, date)
                }
        }
    }

    struct SessionMetadata {
        let surface: SessionSurface
        // A nil summary means the sidecar could not be read. An empty summary
        // means the store was read successfully and supplies no metadata here.
        var summary: AntigravityConversationSummary?
    }

    func sessionMetadata(for snapshot: DiscoverySnapshot) async -> [String: SessionMetadata] {
        var result: [String: SessionMetadata] = [:]
        for (surface, root) in [(SessionSurface.desktop, sessionsRoot()), (.cli, cliSessionsRoot())] {
            let paths = snapshot.files.filter {
                snapshot.surfacesByPath[Self.normalizedPath($0.path)] == surface
            }
            guard !paths.isEmpty else { continue }
            let conversationID: (URL) -> String? = { file in
                if file.pathExtension.lowercased() == "md" {
                    return file.deletingLastPathComponent().lastPathComponent
                }
                return AntigravityTranscriptParser.conversationID(for: file)
            }
            let transcriptIDs = Set(paths.filter { $0.pathExtension.lowercased() == "jsonl" }.compactMap(conversationID))
            let summaries = await Self.readSummaries(at: Self.summariesURL(for: root), matching: Set(paths.compactMap(conversationID)))
            let parents = Self.validParents(in: summaries ?? [:], visibleIDs: transcriptIDs)
            for url in paths {
                let id = conversationID(url)
                var summary = summaries.map { rows in
                    id.flatMap { rows[$0] } ?? AntigravityConversationSummary()
                }
                summary?.parentID = id.flatMap { parents[$0] }
                if url.pathExtension.lowercased() == "md" {
                    // Legacy Markdown has several artifacts per conversation.
                    // Keep each artifact's own heading and independent row.
                    summary?.title = nil
                    summary?.parentID = nil
                }
                result[Self.normalizedPath(url.path)] = SessionMetadata(surface: surface, summary: summary)
            }
        }
        return result
    }

    static func transcriptRoot(for path: String) -> String? {
        let url = URL(fileURLWithPath: normalizedPath(path))
        let components = url.pathComponents
        guard components.count >= 5,
              components.suffix(3).elementsEqual([".system_generated", "logs", "transcript.jsonl"]) else {
            return nil
        }
        return url.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
    }

    private static func summariesURL(for brain: URL) -> URL {
        brain.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
    }

    private enum SummaryRead {
        case loaded([String: AntigravityConversationSummary])
        case busy
        case unavailable

        init(sqliteCode: Int32) {
            switch sqliteCode & 0xff {
            case SQLITE_BUSY, SQLITE_LOCKED: self = .busy
            default: self = .unavailable
            }
        }
    }

    private static func readSummaries(
        at url: URL, matching ids: Set<String>
    ) async -> [String: AntigravityConversationSummary]? {
        // Retry the read within this refresh. Releasing a SQLite lock does not
        // necessarily update the main or WAL mtime, so a later monitor tick
        // cannot reliably detect recovery from a brief lock.
        for delay: UInt64 in [0, 150_000_000, 600_000_000, 1_500_000_000] {
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled else { return nil }
            switch readSummariesOnce(at: url, matching: ids) {
            case .loaded(let summaries): return summaries
            case .unavailable: return nil
            case .busy: continue
            }
        }
        return nil
    }

    private static func readSummariesOnce(at url: URL, matching ids: Set<String>) -> SummaryRead {
        // READONLY retains SQLite's normal WAL snapshot semantics, including
        // committed records that have yet to checkpoint.
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return .unavailable }
        } catch {
            return isConfirmedMissing(error) ? .loaded([:]) : .unavailable
        }
        var db: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard result == SQLITE_OK else { return SummaryRead(sqliteCode: result) }
        sqlite3_busy_timeout(db, 100)

        let (columns, schemaResult) = summaryColumns(in: db)
        guard schemaResult == SQLITE_DONE else { return SummaryRead(sqliteCode: schemaResult) }
        guard columns.contains("conversation_id") else { return .unavailable }
        let fields = ["title", "workspace_uris", "parent_conversation_id", "agent_name"]
            .map { columns.contains($0) ? $0 : "NULL" }.joined(separator: ", ")
        let sql = "SELECT conversation_id, \(fields) FROM conversation_summaries"
        var stmt: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepared == SQLITE_OK else { return SummaryRead(sqliteCode: prepared) }
        defer { sqlite3_finalize(stmt) }
        func field(_ offset: Int32) -> String? {
            guard let text = sqlite3_column_text(stmt, offset) else { return nil }
            let trimmed = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var rows: [String: AntigravityConversationSummary] = [:]
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            if let id = field(0), ids.contains(id) {
                rows[id] = AntigravityConversationSummary(
                    title: field(1),
                    workingDirectory: AntigravityConversationSummary.localWorkspace(from: field(2)),
                    parentID: field(3),
                    agentName: field(4)
                )
            }
            step = sqlite3_step(stmt)
        }
        return step == SQLITE_DONE ? .loaded(rows) : SummaryRead(sqliteCode: step)
    }

    private static func summaryColumns(in db: OpaquePointer?) -> (Set<String>, Int32) {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "PRAGMA table_info(conversation_summaries)", -1, &statement, nil)
        guard prepared == SQLITE_OK else { return ([], prepared) }
        defer { sqlite3_finalize(statement) }
        var columns: Set<String> = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: text))
            }
            step = sqlite3_step(statement)
        }
        return (columns, step)
    }

    private static func validParents(
        in rows: [String: AntigravityConversationSummary],
        visibleIDs: Set<String>
    ) -> [String: String] {
        var edges: [String: String] = [:]
        for (id, row) in rows {
            if let parent = row.parentID, parent != id, visibleIDs.contains(parent), visibleIDs.contains(id) {
                edges[id] = parent
            }
        }

        // Remove cycle edges while retaining ordinary chains and independent roots.
        var visited: Set<String> = []
        for id in edges.keys.sorted() where !visited.contains(id) {
            var chain: [String] = []
            var position: [String: Int] = [:]
            var current: String? = id
            while let node = current, !visited.contains(node) {
                if let cycleStart = position[node] {
                    for invalid in chain[cycleStart...] { edges.removeValue(forKey: invalid) }
                    break
                }
                position[node] = chain.count
                chain.append(node)
                current = edges[node]
            }
            visited.formUnion(chain)
        }
        return edges
    }

    private func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// The desktop brain root holds two generations of one layout. Older IDE builds
    /// left only `*.md` artifacts per conversation; the desktop app (2.25.0+) writes
    /// the same `.system_generated/logs/transcript.jsonl` as the CLI. A conversation
    /// with a transcript is listed by its transcript, so its artifacts do not show as
    /// separate sessions; one without a transcript keeps its markdown artifacts.
    private func scanDesktopSnapshot(root: URL, fm: FileManager) -> (files: [URL], authoritative: Bool) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return ([], false) }
        do {
            let conversations = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            var out: [URL] = []
            var authoritative = true
            for conversation in conversations {
                let values = try conversation.resourceValues(forKeys: [.isDirectoryKey])
                guard values.isDirectory == true else { continue }
                let t = conversation.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                do {
                    if try cliTranscriptProbe(t) {
                        out.append(t)
                        continue
                    }
                } catch {
                    // Unknown whether a transcript exists: keep the artifacts so the
                    // conversation stays listed, and stop claiming the root is complete.
                    authoritative = false
                }
                let files = try fm.contentsOfDirectory(at: conversation, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                out.append(contentsOf: files.filter { $0.pathExtension.lowercased() == "md" })
            }
            return (out, authoritative)
        } catch {
            return ([], false)
        }
    }

    private func scanCLISnapshot(root: URL, fm: FileManager) -> (files: [URL], authoritative: Bool) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return ([], false) }
        do {
            let conversations = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            var out: [URL] = []
            var authoritative = true
            for conversation in conversations {
                let values = try conversation.resourceValues(forKeys: [.isDirectoryKey])
                guard values.isDirectory == true else { continue }
                let t = conversation.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                do {
                    if try cliTranscriptProbe(t) { out.append(t) }
                } catch {
                    authoritative = false
                }
            }
            return (out, authoritative)
        } catch {
            return ([], false)
        }
    }

    private static func defaultCLITranscriptProbe(_ url: URL) throws -> Bool {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            return values.isRegularFile == true
        } catch {
            if isConfirmedMissing(error) { return false }
            throw error
        }
    }

    private static func isConfirmedMissing(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let candidate = current {
            if candidate.domain == NSCocoaErrorDomain,
               candidate.code == CocoaError.Code.fileReadNoSuchFile.rawValue {
                return true
            }
            if candidate.domain == NSPOSIXErrorDomain,
               candidate.code == Int(POSIXErrorCode.ENOENT.rawValue) {
                return true
            }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

struct AntigravityConversationSummary {
    var title: String?
    var workingDirectory: String?
    var parentID: String?
    var agentName: String?

    static func providesWorkspace(_ session: Session) -> Bool {
        session.originSource?.contains("+summary-workspace") == true
    }

    static func provenance(for summary: Self) -> String {
        var source = "antigravity-transcript"
        if summary.title != nil { source += "+summary-title" }
        if summary.workingDirectory != nil { source += "+summary-workspace" }
        return source
    }

    static func localWorkspace(from json: String?) -> String? {
        guard let json, let data = json.data(using: .utf8),
              let uris = try? JSONDecoder().decode([String].self, from: data),
              !uris.isEmpty else { return nil }
        var paths: Set<String> = []
        for uri in uris {
            guard let url = URL(string: uri), url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost",
                  url.user == nil, url.query == nil, url.fragment == nil,
                  url.path.hasPrefix("/"), !url.path.contains("\0") else { return nil }
            let path = url.standardizedFileURL.path
            guard path != "/" else { return nil }
            paths.insert(path)
        }
        return paths.count == 1 ? paths.first : nil
    }
}
