import Combine
import Foundation

struct AntigravityQuotaSnapshot: Equatable, Sendable {
    struct Group: Identifiable, Equatable, Sendable {
        var id: String { name }
        let name: String
        let buckets: [Bucket]

        var compactLabel: String {
            if buckets.allSatisfy({ $0.id.hasPrefix("gemini-") }) { return "Gemini" }
            if buckets.allSatisfy({ $0.id.hasPrefix("3p-") }) { return "Claude/GPT" }
            return name
        }

        func bucket(for window: Bucket.Window) -> Bucket? {
            buckets.first { $0.window == window }
        }
    }

    struct Bucket: Identifiable, Equatable, Sendable {
        enum Window: String, Sendable {
            case weekly
            case fiveHour = "5h"
        }

        let id: String
        let window: Window
        let remainingFraction: Double
        let resetAt: Date?

        var isFull: Bool { remainingFraction == 1 }
        var isExhausted: Bool { remainingFraction == 0 }

        func displayedFraction(showUsed: Bool) -> Double {
            showUsed ? 1 - remainingFraction : remainingFraction
        }

        func compactPercentLabel(showUsed: Bool) -> String {
            let fraction = displayedFraction(showUsed: showUsed)
            if fraction > 0, fraction < 0.01 { return "<1%" }
            if fraction > 0.99, fraction < 1 { return ">99%" }
            return "\(Int((fraction * 100).rounded()))%"
        }

        /// A full five-hour bucket reports a rolling timestamp until usage starts.
        var showsReset: Bool { window != .fiveHour || !isFull }

        func futureReset(at now: Date) -> Date? {
            guard showsReset, let resetAt, resetAt > now else { return nil }
            return resetAt
        }
    }

    let observedAt: Date
    let groups: [Group]

    static func decode(_ data: Data, observedAt: Date) throws -> Self {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.status == "SUCCESS", payload.numTurns == 0,
              payload.usage.totalTokens == 0, payload.conversationID?.isEmpty != false,
              payload.command.name == "usage" || payload.command.name == "quota" else {
            throw AntigravityQuotaError.invalidResponse
        }

        let iso = ISO8601DateFormatter()
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var groupNames = Set<String>()
        var bucketIDs = Set<String>()
        let groups = try payload.command.data.groups.compactMap { group -> Group? in
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, groupNames.insert(name).inserted else {
                throw AntigravityQuotaError.invalidResponse
            }
            var windows = Set<Bucket.Window>()
            let buckets = try group.buckets.compactMap { bucket -> Bucket? in
                guard let window = Bucket.Window(rawValue: bucket.window) else { return nil }
                guard !bucket.id.isEmpty, bucketIDs.insert(bucket.id).inserted, windows.insert(window).inserted,
                      (0...1).contains(bucket.remainingFraction) else {
                    throw AntigravityQuotaError.invalidResponse
                }

                let candidate = bucket.resetTime.flatMap { iso.date(from: $0) ?? fractionalISO.date(from: $0) }
                let resetAt = candidate.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                return Bucket(id: bucket.id, window: window, remainingFraction: bucket.remainingFraction, resetAt: resetAt)
            }
            return buckets.isEmpty ? nil : Group(name: name, buckets: buckets)
        }
        guard !groups.isEmpty else { throw AntigravityQuotaError.invalidResponse }
        return Self(observedAt: observedAt, groups: groups)
    }

    private struct Payload: Decodable {
        struct Usage: Decodable {
            let totalTokens: Int
            enum CodingKeys: String, CodingKey { case totalTokens = "total_tokens" }
        }

        struct Command: Decodable {
            struct Data: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String
                        let window: String
                        let remainingFraction: Double
                        let resetTime: String?
                        enum CodingKeys: String, CodingKey {
                            case id, window
                            case remainingFraction = "remaining_fraction"
                            case resetTime = "reset_time"
                        }
                    }

                    let name: String
                    let buckets: [Bucket]
                }

                let groups: [Group]
            }

            let name: String
            let data: Data
        }

        let status: String
        let numTurns: Int
        let conversationID: String?
        let usage: Usage
        let command: Command

        enum CodingKeys: String, CodingKey {
            case status, usage, command
            case numTurns = "num_turns"
            case conversationID = "conversation_id"
        }
    }
}

enum AntigravityQuotaError: Error, Sendable {
    case cliUnavailable, unsupportedCLI, signedOut, accountUnavailable, timedOut, invalidResponse, requestFailed

    var message: LocalizedStringResource {
        switch self {
        case .cliUnavailable: "Antigravity CLI unavailable. Check its path in Settings."
        case .unsupportedCLI: "Update Antigravity CLI to read account quota."
        case .signedOut: "Sign in to Antigravity CLI to read usage."
        case .accountUnavailable: "Account quota is unavailable for this Antigravity CLI sign-in method."
        case .timedOut: "Antigravity quota request timed out."
        case .invalidResponse: "Antigravity returned unreadable quota data."
        case .requestFailed: "Could not refresh Antigravity quota."
        }
    }
}

enum AntigravityQuotaProbe {
    static func advertisesDedicatedQuota(in help: String) -> Bool {
        help.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: \.isWhitespace).first == "usage"
        }
    }

    static func fetch(override: String) -> Result<AntigravityQuotaSnapshot, AntigravityQuotaError> {
        do {
            for executable in AntigravityCLIEnvironment.quotaBinaryCandidates(customPath: override) {
                let help = try run(executable, arguments: ["--help"], timeout: 3)
                let helpText = help.diagnosticText
                guard help.exitCode == 0, helpText.contains("--conversation"),
                      helpText.contains("--print"), helpText.contains("--output-format") else {
                    continue
                }

                // A dedicated subcommand cannot fall through to an agent prompt.
                guard advertisesDedicatedQuota(in: helpText) else {
                    return .failure(.unsupportedCLI)
                }
                let result = try run(executable, arguments: ["usage", "--json"], timeout: 15)
                guard result.exitCode == 0 else {
                    let errorText = result.diagnosticText.lowercased()
                    if errorText.contains("api key") || errorText.contains("api-key") || errorText.contains("api_key") {
                        return .failure(.accountUnavailable)
                    }
                    if errorText.contains("sign in") || errorText.contains("/login") || errorText.contains("not authenticated") {
                        return .failure(.signedOut)
                    }
                    return .failure(.requestFailed)
                }

                guard let snapshot = try? AntigravityQuotaSnapshot.decode(result.output, observedAt: Date()) else {
                    return .failure(.invalidResponse)
                }
                return .success(snapshot)
            }
            return .failure(.cliUnavailable)
        } catch let error as AntigravityQuotaError {
            return .failure(error)
        } catch {
            return .failure(.requestFailed)
        }
    }

    private struct Output {
        let exitCode: Int32
        let output: Data
        let errors: Data

        var diagnosticText: String {
            String(decoding: output, as: UTF8.self) + "\n" + String(decoding: errors, as: UTF8.self)
        }
    }

    private static func run(_ executable: URL, arguments: [String], timeout: TimeInterval) throws -> Output {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("agy-usage-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        // Files let a bounded process write output without waiting for a pipe reader.
        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        guard files.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              files.createFile(atPath: stderr.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw AntigravityQuotaError.requestFailed
        }
        let output = try FileHandle(forWritingTo: stdout)
        defer { try? output.close() }
        let errors = try FileHandle(forWritingTo: stderr)
        defer { try? errors.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        guard process.waitForExit(timeout: timeout) else { throw AntigravityQuotaError.timedOut }
        return Output(exitCode: process.terminationStatus, output: try readOutput(at: stdout), errors: try readOutput(at: stderr))
    }

    private static func readOutput(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 256 * 1024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw AntigravityQuotaError.invalidResponse }
        return data
    }
}

@MainActor
final class AntigravityQuotaStore: ObservableObject {
    static let shared = AntigravityQuotaStore()

    enum State {
        case loading
        case ready(AntigravityQuotaSnapshot)
        case unavailable(AntigravityQuotaError)
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var refreshing = false

    private var demands: [UUID: String] = [:]
    private var activeOverride: String?
    private var generation = 0
    private var polling: Task<Void, Never>?
    private var inFlight: Task<Void, Never>?
    private var nextRefreshAt: Date?

    private init() {}

    func setDemand(_ surface: UUID, binaryOverride: String?) {
        demands[surface] = binaryOverride
        let nextOverride = binaryOverride ?? demands.values.first
        guard nextOverride != activeOverride else { return }

        activeOverride = nextOverride
        generation += 1
        state = .loading
        nextRefreshAt = nil
        polling?.cancel()
        polling = nil
        guard nextOverride != nil else { return }

        refresh()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                if let nextRefreshAt = self.nextRefreshAt, nextRefreshAt <= Date() {
                    self.refresh()
                }
            }
        }
    }

    func refresh() {
        guard let override = activeOverride, inFlight == nil else { return }
        let requestedGeneration = generation
        refreshing = true
        inFlight = Task {
            let result = await Task.detached(priority: .utility) { AntigravityQuotaProbe.fetch(override: override) }.value
            inFlight = nil
            refreshing = false
            guard requestedGeneration == generation else {
                refresh()
                return
            }

            switch result {
            case .success(let snapshot):
                state = .ready(snapshot)
                nextRefreshAt = Date().addingTimeInterval(120)
            case .failure(let error):
                state = .unavailable(error)
                switch error {
                case .signedOut, .accountUnavailable, .cliUnavailable, .unsupportedCLI, .invalidResponse:
                    nextRefreshAt = nil
                case .timedOut, .requestFailed:
                    nextRefreshAt = Date().addingTimeInterval(120)
                }
            }
        }
    }
}
