import Foundation
import Darwin

/// The exact path proved by process discovery and selected by the Sessions index.
struct AntigravityTranscriptIdentity: Hashable, Sendable {
    let conversationID: String
    let path: String
}

struct AntigravityRecentUsageReader {
    static let maxBytes = 256 * 1024

    struct TailToken: Equatable, Sendable {
        private let device: dev_t
        private let inode: ino_t
        fileprivate let size: off_t
        private let modifiedSeconds: Int
        private let modifiedNanoseconds: Int

        fileprivate func isSameFile(as other: Self) -> Bool {
            device == other.device && inode == other.inode
        }

        fileprivate init(_ file: stat) {
            device = file.st_dev
            inode = file.st_ino
            size = file.st_size
            modifiedSeconds = file.st_mtimespec.tv_sec
            modifiedNanoseconds = file.st_mtimespec.tv_nsec
        }
    }

    enum Result: Equatable {
        case unchanged
        case unreadable
        case loaded(TailToken, Evidence)
    }

    enum Evidence: Equatable {
        case incomplete
        /// The transcript carries observed timestamps. They are not completion times.
        case events([TelemetryUsageEvent])
    }

    func read(_ identity: AntigravityTranscriptIdentity, cliRoot: String,
              previousTail: TailToken? = nil, now: Date) -> Result {
        let path = identity.path
        guard path == AntigravitySessionDiscovery.normalizedPath(path),
              AntigravitySessionDiscovery.transcriptRoot(for: path)
                  == AntigravitySessionDiscovery.normalizedPath(cliRoot),
              AntigravityTranscriptParser.conversationID(for: URL(fileURLWithPath: path))
                  == identity.conversationID else { return .unreadable }

        var file = stat()
        guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        let token = TailToken(file)
        guard token != previousTail else { return .unchanged }

        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(descriptor, &file) == 0, TailToken(file) == token else { return .unreadable }

        do {
            let size = UInt64(token.size)
            let offset = size > UInt64(Self.maxBytes) ? size - UInt64(Self.maxBytes) : 0
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: Self.maxBytes) ?? Data()
            guard fstat(descriptor, &file) == 0, TailToken(file) == token,
                  lstat(path, &file) == 0, TailToken(file) == token else { return .unreadable }
            return .loaded(token, evidence(data, startsAtFileBeginning: offset == 0, now: now))
        } catch {
            return .unreadable
        }
    }

    struct Cursor: Sendable {
        fileprivate let token: TailToken
        fileprivate let offset: off_t
        fileprivate let trailingBytes: Data
        fileprivate let discardLeadingFragment: Bool
        fileprivate let activeModel: String?
    }

    enum Observation: Sendable {
        case baseline(Cursor)
        case appended(Cursor, [TelemetryUsageEvent])
        case incomplete(Cursor)
        case unreadable
    }

    /// First sighting starts at EOF. A later read accounts only for newly
    /// committed lines, retaining the uncommitted suffix for the next read.
    func observe(_ identity: AntigravityTranscriptIdentity, cliRoot: String,
                 previous: Cursor?, now: Date) -> Observation {
        let path = identity.path
        guard path == AntigravitySessionDiscovery.normalizedPath(path),
              AntigravitySessionDiscovery.transcriptRoot(for: path)
                  == AntigravitySessionDiscovery.normalizedPath(cliRoot),
              AntigravityTranscriptParser.conversationID(for: URL(fileURLWithPath: path))
                  == identity.conversationID else { return .unreadable }

        var file = stat()
        guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        let token = TailToken(file)
        if let previous, previous.token == token { return .appended(previous, []) }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &file) == 0, TailToken(file) == token else { return .unreadable }

        func bytes(at offset: off_t, count: Int) throws -> Data {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw CocoaError(.fileReadUnknown) }
            return data
        }

        do {
            // An anchor also checks the partial bytes from the previous read.
            // The producer's append format supplies the remaining prefix contract.
            let anchorBytes = min(Int(token.size), 64)
            let anchor = try bytes(at: token.size - off_t(anchorBytes), count: anchorBytes)
            let observation: Observation
            if let previous, token.isSameFile(as: previous.token), token.size > previous.token.size,
               token.size - previous.offset <= Self.maxBytes,
               try bytes(at: previous.token.size - off_t(previous.trailingBytes.count),
                         count: previous.trailingBytes.count) == previous.trailingBytes {
                let data = try bytes(at: previous.offset, count: Int(token.size - previous.offset))
                observation = parseAppend(data, previous: previous, token: token, anchor: anchor, now: now)
            } else {
                let offset = max(0, token.size - off_t(Self.maxBytes))
                let tail = try bytes(at: offset, count: Int(token.size - offset))
                observation = .baseline(Cursor(token: token, offset: token.size, trailingBytes: anchor,
                                               discardLeadingFragment: anchor.last.map { $0 != 0x0A } ?? false,
                                               activeModel: latestSelectedModel(in: tail, startsAtFileBeginning: offset == 0)))
            }
            guard fstat(fd, &file) == 0, TailToken(file) == token,
                  lstat(path, &file) == 0, TailToken(file) == token else { return .unreadable }
            return observation
        } catch {
            return .unreadable
        }
    }

    private func parseAppend(_ data: Data, previous: Cursor, token: TailToken,
                             anchor: Data, now: Date) -> Observation {
        let latestAllowedTimestamp = now.addingTimeInterval(60)
        var accumulator = AntigravityTelemetryAccumulator(
            latestAllowedTimestamp: latestAllowedTimestamp, activeModel: previous.activeModel)
        var committedBytes = 0
        var valid = true
        if let end = data.lastIndex(of: 0x0A) {
            committedBytes = end + 1
            let start = previous.discardLeadingFragment ? (data.firstIndex(of: 0x0A) ?? end) + 1 : 0
            if start <= end {
                for (index, line) in data[start..<end].split(separator: 0x0A).enumerated() {
                    guard let text = String(data: line, encoding: .utf8),
                          let record = ClaudeRunwayLog.jsonObject(text), record["type"] is String else {
                        valid = false
                        // An unreadable record could have changed the selected model.
                        // Later readable settings can establish it again in this batch.
                        accumulator = AntigravityTelemetryAccumulator(latestAllowedTimestamp: latestAllowedTimestamp)
                        continue
                    }
                    accumulator.consume(line: text, index: index)
                }
            }
        }
        let telemetry = accumulator.finish()
        valid = valid && telemetry.usageSummary?.unavailableReason == nil
        let cursor = Cursor(token: token, offset: previous.offset + off_t(committedBytes), trailingBytes: anchor,
                            discardLeadingFragment: previous.discardLeadingFragment && committedBytes == 0,
                            activeModel: accumulator.activeModel)
        return valid ? .appended(cursor, telemetry.usageEvents) : .incomplete(cursor)
    }

    private func latestSelectedModel(in data: Data, startsAtFileBeginning: Bool) -> String? {
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return nil }
        var lines = data[..<lastNewline].split(separator: 0x0A)
        if !startsAtFileBeginning, data.first != 0x0A, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() {
            guard let text = String(data: line, encoding: .utf8),
                  text.contains("\"USER_INPUT\""), text.contains("Model Selection"),
                  let record = ClaudeRunwayLog.jsonObject(text) else { continue }
            if let model = AntigravityTelemetryAccumulator.selectedModel(in: record) { return model }
        }
        return nil
    }

    private func evidence(_ data: Data, startsAtFileBeginning: Bool, now: Date) -> Evidence {
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return .events([]) }
        let start: Data.Index
        if startsAtFileBeginning {
            start = data.startIndex
        } else if let firstNewline = data.firstIndex(of: 0x0A) {
            // At a bounded offset the first byte serves as delimiter context.
            // If it is a newline, the record immediately after it is complete;
            // otherwise skip the unknown fragment through its first newline.
            start = data.index(after: firstNewline)
        } else {
            return .events([])
        }
        guard start <= lastNewline else { return .events([]) }
        var accumulator = AntigravityTelemetryAccumulator(latestAllowedTimestamp: now.addingTimeInterval(60))
        for (lineIndex, line) in data[start..<lastNewline].split(separator: 0x0A).enumerated() {
            guard let text = String(data: line, encoding: .utf8) else { return .incomplete }
            accumulator.consume(line: text, index: lineIndex)
        }
        let result = accumulator.finish()
        if result.usageSummary?.unavailableReason != nil { return .incomplete }
        return .events(result.usageEvents)
    }
}
