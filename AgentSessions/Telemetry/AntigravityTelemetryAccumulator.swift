import Foundation

/// Builds token telemetry from Antigravity CLI planner responses.
///
/// Antigravity's CLI transcript records per-step `input_tokens`,
/// `cache_read_tokens`, and `output_tokens` on `PLANNER_RESPONSE`. Newer
/// responses also identify the actual model. Older responses use the most
/// recent `Model Selection` change embedded in a `USER_INPUT` record.
struct AntigravityTelemetryAccumulator {
    private static let speed = "standard-normalized"

    static func accumulate<S: Sequence<String>>(lines: S) -> SessionTelemetry {
        var accumulator = AntigravityTelemetryAccumulator()
        for (index, line) in lines.enumerated() {
            accumulator.consume(line: line, index: index)
        }
        return accumulator.finish()
    }

    private var slices = UsageSliceTable()
    private var events: [TelemetryUsageEvent] = []
    private var sawAnyRecord = false
    private var sawUsageRecord = false
    private var invalidUsageRecord = false
    private var totalTokens = 0
    private let latestAllowedTimestamp: Date?
    private let timestamps = ClaudeRunwayLog.TimestampParser()

    init(latestAllowedTimestamp: Date? = nil, activeModel: String? = nil) {
        self.latestAllowedTimestamp = latestAllowedTimestamp
        self.activeModel = activeModel
    }
    /// The latest explicit selection. Each response can override it for that turn.
    private(set) var activeModel: String?

    static func selectedModel(in object: [String: Any]) -> String? {
        guard object["type"] as? String == "USER_INPUT" else { return nil }
        return AntigravityTranscriptParser.modelName(fromUserInput: object["content"] as? String ?? "")
    }

    static func plannerModel(in object: [String: Any]) -> String? {
        guard object["type"] as? String == "PLANNER_RESPONSE",
              let model = (object["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !model.isEmpty else { return nil }
        return model
    }

    mutating func consume(line: String, index: Int) {
        // Model selections arrive embedded in USER_INPUT content. Only such a line
        // that mentions the setting is decoded; any other non-planner line is skipped
        // without JSON work.
        if line.contains("\"USER_INPUT\""), line.contains("Model Selection"),
           let object = ClaudeRunwayLog.jsonObject(line),
           let selected = Self.selectedModel(in: object) {
            activeModel = selected
            return
        }
        // The quoted form keeps a user message that merely names the record type
        // from being treated as a malformed planner row.
        guard line.contains("\"PLANNER_RESPONSE\"") else { return }
        guard let object = ClaudeRunwayLog.jsonObject(line) else {
            // A candidate planner row that cannot be decoded is invalid
            // evidence, not an ignorable comment or metadata line.
            sawAnyRecord = true
            invalidUsageRecord = true
            return
        }
        guard object["type"] as? String == "PLANNER_RESPONSE" else { return }
        sawAnyRecord = true
        let timestamp = timestamps.date(object["created_at"])
        if let latestAllowedTimestamp, timestamp.map({ $0 <= latestAllowedTimestamp }) != true {
            invalidUsageRecord = true
            return
        }
        guard let components = Self.components(in: object), let tokens = components.topLine else {
            invalidUsageRecord = true
            return
        }
        let (total, overflow) = totalTokens.addingReportingOverflow(tokens)
        guard !overflow else {
            invalidUsageRecord = true
            return
        }
        totalTokens = total
        sawUsageRecord = true

        let fresh = components.fresh
        let cacheRead = components.cacheRead
        let output = components.output
        let model = Self.plannerModel(in: object) ?? activeModel
        slices.addComponents(fresh: fresh,
                             cacheRead: cacheRead,
                             write5m: 0,
                             write1h: 0,
                             output: output,
                             model: model,
                             effort: nil,
                             speed: Self.speed)
        guard tokens > 0 else { return }

        events.append(TelemetryUsageEvent(
            recordID: "PLANNER_RESPONSE:\(index)",
            observedAt: timestamp,
            anchorLine: index,
            usageFamily: "PLANNER_RESPONSE",
            ownership: .session,
            model: model,
            reasoningEffort: nil,
            speed: Self.speed,
            freshInputTokens: fresh,
            cacheReadTokens: cacheRead,
            cacheWrite5mTokens: 0,
            cacheWrite1hTokens: 0,
            outputTokens: output,
            contextInputTokens: fresh + cacheRead))
    }

    func finish() -> SessionTelemetry {
        let summary: TelemetryUsageSummary? = sawAnyRecord
            ? TelemetryUsageSummary(
                topLineTokens: invalidUsageRecord ? 0 : totalTokens,
                hasComponentBreakdown: sawUsageRecord && !invalidUsageRecord,
                recordedTotalTokens: nil,
                usageFamilies: sawUsageRecord || invalidUsageRecord ? ["PLANNER_RESPONSE"] : [],
                usageFamilyConflict: false,
                unavailableReason: invalidUsageRecord
                    ? "Antigravity planner token components are incomplete or malformed."
                    : (sawUsageRecord ? nil : "Antigravity did not record planner token components."))
            : nil

        let usageSlices = invalidUsageRecord ? [] : slices.ordered
        let usageEvents = invalidUsageRecord ? [] : events

        return SessionTelemetry(source: .antigravity,
                                initialConfiguration: nil,
                                currentConfiguration: nil,
                                configurationChanges: [],
                                usageSlices: usageSlices,
                                usageEvents: usageEvents,
                                usageSummary: summary,
                                costEstimate: nil)
    }

    private struct Components {
        let fresh: Int
        let cacheRead: Int
        let output: Int

        var topLine: Int? {
            let (input, inputOverflow) = fresh.addingReportingOverflow(cacheRead)
            let (total, outputOverflow) = input.addingReportingOverflow(output)
            return inputOverflow || outputOverflow ? nil : total
        }
    }

    private static func components(in object: [String: Any]) -> Components? {
        guard let fresh = count(object["input_tokens"]),
              let cacheRead = count(object["cache_read_tokens"]),
              let output = count(object["output_tokens"]) else { return nil }
        let components = Components(fresh: fresh, cacheRead: cacheRead, output: output)
        guard components.topLine != nil else { return nil }
        return components
    }

    private static func count(_ value: Any?) -> Int? {
        guard let value = ClaudeRunwayLog.double(value),
              value.isFinite,
              value >= 0,
              value < Double(Int.max),
              value.rounded(.towardZero) == value else { return nil }
        return Int(value)
    }
}

struct AntigravityTelemetryProvider: SessionTelemetryProvider {
    private var accumulator = AntigravityTelemetryAccumulator()

    mutating func consume(line: String, index: Int) {
        accumulator.consume(line: line, index: index)
    }

    func finish() -> SessionTelemetryProviderResult {
        SessionTelemetryProviderResult(telemetry: accumulator.finish(), durableAccountHash: nil)
    }
}
