import CoreFoundation
import Foundation
import SQLite3

/// Grok Build 2.x CLI session database. The SQLite manifest, rather than the
/// asynchronously updated sidecar, selects the committed conversation root.
enum GrokUnifiedStoreReader {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let maxBlobBytes = 8 * 1024 * 1024

    static func matches(_ url: URL) -> Bool {
        url.lastPathComponent == "session.sqlite"
    }

    static func revision(at url: URL) -> SessionArtifactRevision? {
        guard matches(url), let physical = SessionFileStat.precise(from: url) else { return nil }
        let directory = url.deletingLastPathComponent()
        let companions = ["meta.json", "session.sqlite-wal"].map {
            SessionFileStat.precise(from: directory.appendingPathComponent($0))
        }
        return .init(selectedURL: url, manifestRevision: String(reflecting: [physical] + companions),
                     physicalStat: physical)
    }

    static func parse(at url: URL, includeEvents: Bool, forSearch: Bool = false) -> Session? {
        guard let before = revision(at: url) else { return nil }
        let directory = url.deletingLastPathComponent()
        let databasePath = CursorBackendDetector.normalizedSystemAliasPath(url.path)
        let directoryID = UUID(uuidString: directory.lastPathComponent)
        let sidecar = directory.appendingPathComponent("meta.json")
        guard let size = try? sidecar.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024,
              let contents = try? Data(contentsOf: sidecar), contents.count <= 64 * 1024,
              let meta = object(contents), version(meta["schemaVersion"]),
              let id = meta["sessionId"] as? String, let uuid = UUID(uuidString: id),
              directoryID == nil || directoryID == uuid, meta["isArchived"] as? Bool != true else { return nil }

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              sqlite3_exec(db, "BEGIN;", nil, nil, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_exec(db, "ROLLBACK;", nil, nil, nil) }

        var item: OpaquePointer?
        var blob: OpaquePointer?
        defer { sqlite3_finalize(item); sqlite3_finalize(blob) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = ? AND length(value) <= ?;", -1, &item, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT value FROM cursorDiskKV WHERE key = ? AND length(value) <= ?;", -1, &blob, nil) == SQLITE_OK,
              let manifestData = value(item, key: "agentHost:sessionManifest"),
              let manifest = object(manifestData), version(manifest["manifestVersion"]),
              sameID(manifest["sessionId"], id),
              let rootID = manifest["latestRootBlobIdHex"] as? String, validHash(rootID),
              let root = value(blob, key: "agentKv:blob:" + rootID),
              let protobuf = ProtoMessage(root) else { return nil }

        let messageIDs = protobuf.dataFields(number: 1)
        guard !messageIDs.isEmpty, messageIDs.count <= 16_384,
              messageIDs.allSatisfy({ $0.count == 32 }) else { return nil }
        let listing = value(item, key: "agentHost:listingProjection").flatMap(object)
        let model = value(item, key: "agentHost:turnModel").flatMap(object)?["modelId"] as? String
        let created = date(meta["createdAtMs"] ?? manifest["createdAtMs"])
        let updated = date(listing?["updatedAtMs"] ?? meta["updatedAtMs"]) ?? created
        let cwd = (meta["workspacePaths"] as? [String])?.first
        let title = (listing?["title"] as? String) ?? (meta["title"] as? String)

        var events: [SessionEvent] = []
        var hadOmissions = false
        if includeEvents {
            var bytesRead = root.count
            let limit = forSearch ? 4 * 1024 * 1024 : 32 * 1024 * 1024
            for (messageIndex, key) in messageIDs.enumerated() {
                guard !Task.isCancelled,
                      let data = value(blob, key: "agentKv:blob:" + key.map { String(format: "%02x", $0) }.joined()),
                      bytesRead + data.count <= limit, let message = object(data),
                      let role = message["role"] as? String else { return nil }
                bytesRead += data.count
                if role == "system" || role == "developer" { continue }
                let cursor = (message["providerOptions"] as? [String: Any])?["cursor"] as? [String: Any]
                if role == "user", cursor?["userInfoRenderedWorkspaceFolders"] != nil { continue }
                let blocks: [[String: Any]]
                if let text = message["content"] as? String {
                    blocks = [["type": "text", "text": text]]
                } else if let array = message["content"] as? [[String: Any]] {
                    blocks = array
                } else { hadOmissions = true; continue }
                for (index, block) in blocks.enumerated() {
                    let eventID = "\(id)-grok-\(messageIndex)-\(index)"
                    switch block["type"] as? String {
                    case "reasoning": continue
                    case "text":
                        guard role == "user" || role == "assistant",
                              let text = block["text"] as? String else { hadOmissions = true; continue }
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            events.append(event(eventID, kind: role == "user" ? .user : .assistant,
                                                role: role, text: text))
                        }
                    case "tool-call":
                        guard role == "assistant", let name = block["toolName"] as? String,
                              let callID = block["toolCallId"] as? String, !callID.isEmpty else {
                            hadOmissions = true; continue
                        }
                        let input = block["args"].flatMap(jsonText)
                        events.append(event(eventID, kind: .tool_call, role: "assistant", name: name,
                                            input: input, callID: callID))
                    case "tool-result":
                        guard role == "tool", let name = block["toolName"] as? String,
                              let callID = block["toolCallId"] as? String, !callID.isEmpty,
                              let output = block["result"].flatMap(jsonText) else {
                            hadOmissions = true; continue
                        }
                        events.append(event(eventID, kind: .tool_result, role: "tool", name: name,
                                            output: output, callID: callID))
                    default: hadOmissions = true
                    }
                }
            }
        }
        guard !Task.isCancelled, before == revision(at: url) else { return nil }
        var session = Session(id: id, source: .grok, startTime: created, endTime: updated, model: model,
                              filePath: url.path, fileSizeBytes: Int(before.physicalStat.size),
                              eventCount: includeEvents ? events.count : messageIDs.count, events: events,
                              cwd: cwd, repoName: cwd.map { URL(fileURLWithPath: $0).lastPathComponent },
                              lightweightTitle: title,
                              lightweightCommands: includeEvents ? events.filter { $0.kind == .tool_call }.count : nil,
                              originator: "grok", originSource: "agent-host", surface: .cli)
        session.sourceSearchHasOmissions = hadOmissions
        return session
    }

    private static func event(_ id: String, kind: SessionEventKind, role: String,
                              text: String? = nil, name: String? = nil, input: String? = nil,
                              output: String? = nil, callID: String? = nil) -> SessionEvent {
        SessionEvent(id: id, timestamp: nil, kind: kind, role: role, text: text, toolName: name,
                     toolInput: input, toolOutput: output, toolCallID: callID,
                     messageID: nil, parentID: nil, isDelta: false, rawJSON: "")
    }

    private static func value(_ statement: OpaquePointer?, key: String) -> Data? {
        sqlite3_reset(statement)
        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(statement, 2, Int64(maxBlobBytes)) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              let pointer = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func jsonText(_ value: Any) -> String? {
        if let text = value as? String { return text }
        guard JSONSerialization.isValidJSONObject(value),
              let encoded = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return nil }
        return String(data: encoded, encoding: .utf8)
    }

    private static func version(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == 1
    }

    private static func sameID(_ value: Any?, _ expected: String) -> Bool {
        guard let value = value as? String, let parsed = UUID(uuidString: value) else { return false }
        return parsed == UUID(uuidString: expected)
    }

    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func date(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue > 0 else { return nil }
        let value = number.doubleValue
        return Date(timeIntervalSince1970: value / 1000)
    }
}
