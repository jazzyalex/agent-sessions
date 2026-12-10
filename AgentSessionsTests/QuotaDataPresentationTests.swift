import XCTest
@testable import AgentSessions

final class QuotaDataPresentationTests: XCTestCase {

    func testAntigravityQuotaReferenceReplaysSonnetHoldoutAndGeminiSpotCheck() throws {
        let prices = RunwayPriceTable.makeForTesting().snapshot()
        let rate = try referenceRate("claude-sonnet-5-5-low", prices: prices,
                                     input: 18_166, cached: 8_689, output: 17)
        XCTAssertEqual(rate.weeklyPercentPerHour, 0.859154, accuracy: 0.000001)
        XCTAssertEqual(rate.fiveHourMinutesPerHour, 1.718317 * 3, accuracy: 0.000003)

        let gemini = try referenceRate("gemini-4-neon-medium", prices: prices,
                                       input: 7_398, cached: 11_974, output: 79)
        XCTAssertEqual(gemini.weeklyPercentPerHour, 0.020981, accuracy: 0.000001)
        XCTAssertEqual(gemini.fiveHourMinutesPerHour, 0.083917 * 3, accuracy: 0.000003)
    }

    func testAntigravityQuotaReferenceSharesEffortRatesAndCoversUnpricedModels() throws {
        let prices = RunwayPriceTable.makeForTesting().snapshot()
        let compact = try referenceRate("gemini-4-neon-xhigh", prices: prices)
        XCTAssertEqual(compact, try referenceRate("Gemini 4 Neon (High)", prices: prices))
        XCTAssertEqual(compact, try referenceRate("gemini-unpublished-low", prices: prices))
        let unknown = try referenceRate("MODEL_PLACEHOLDER_M533", prices: prices)
        XCTAssertEqual(unknown, try referenceRate("Claude Sonnet 5.5 (Medium)", prices: prices))
        XCTAssertNotEqual(compact.weeklyPercentPerHour, unknown.weeklyPercentPerHour)
        XCTAssertNil(prices.resolvedPrice(forModel: "MODEL_PLACEHOLDER_M533"))
    }

    func testAntigravityQuotaReferenceUsesModelThenPoolWithoutCombiningBalances() throws {
        let table = RunwayPriceTable.makeForTesting()
        let data = try referenceManifest(sequence: table.sequence + 1, fallback: 2, gemini: 4, neon: 8)
        XCTAssertTrue(table.loadForTesting(json: data))
        let prices = table.snapshot()
        let reference = try XCTUnwrap(prices.antigravityQuota)
        let events = [quotaEvents("gemini-4-neon"), quotaEvents("gemini-unpublished"), quotaEvents("claude-sonnet-5-5-low")]
            .flatMap { $0 }
        let rates = try XCTUnwrap(reference.rate(events: events, periodsPerHour: 2, prices: prices, now: Date()))
        // Neon uses its model override, an unpriced Gemini uses the pool, and Sonnet uses the default.
        XCTAssertEqual(try XCTUnwrap(rates.byPool[.gemini]).weeklyPercentPerHour, 72, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(rates.byPool[.claudeGPT]).fiveHourMinutesPerHour, 48, accuracy: 0.000001)
        XCTAssertEqual(try referenceRate("gemini-4-neon-xhigh", prices: prices).weeklyPercentPerHour, 48, accuracy: 0.000001)
        // The December 3 usage fixture falls within the OpenCode Console discount.
        XCTAssertEqual(try referenceRate("opencode/deepseek-v4.1-flash", prices: prices).weeklyPercentPerHour, 0.24, accuracy: 0.000001)
    }

    func testAntigravityQuotaReferenceManifestRefreshKeepsLastGoodTable() throws {
        let table = RunwayPriceTable.makeForTesting()
        let start = table.sequence
        let originalPriceRevision = table.semanticRevision
        let valid = try referenceManifest(sequence: start + 1, fallback: 2, gemini: 4, neon: 8)
        XCTAssertTrue(table.loadForTesting(json: valid))
        let invalid = try referenceManifest(sequence: start + 2, fallback: 0, gemini: 4, neon: 8)
        XCTAssertFalse(table.loadForTesting(json: invalid))
        let missingModel = try referenceManifest(sequence: start + 2, fallback: 3, gemini: 4, neon: 8,
                                                 referenceModel: "missing-model")
        XCTAssertFalse(table.loadForTesting(json: missingModel))
        XCTAssertEqual(table.sequence, start + 1)
        XCTAssertEqual(table.snapshot().antigravityQuota?.fallback.weeklyPointsPerDollar, 2)
        XCTAssertEqual(table.semanticRevision, originalPriceRevision)
    }

    func testAntigravityQuotaReferencesSurvivePriceOnlyRefreshAndRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = RunwayManifestTestTransport()
        let table = transport.makeTable(cacheDirectory: directory)
        let sequence = table.sequence + 1
        table.refreshInBackground()
        try transport.complete(status: 200, data: referenceManifest(sequence: sequence, fallback: 2, gemini: 4, neon: 8))
        transport.advance(seconds: 901)
        table.refreshInBackground()
        let pricesOnly = Data("""
            {"version":2,"sequence":\(sequence + 1),"models":{
             "example":{"inputPerMTok":1,"cachedInputPerMTok":0,"outputPerMTok":1}}}
            """.utf8)
        try transport.complete(status: 200, data: pricesOnly)
        try pricesOnly.write(to: directory.appendingPathComponent(RunwayPriceTable.cacheFileName))

        for candidate in [table, RunwayPriceTable(cacheDirectory: directory)] {
            XCTAssertEqual(candidate.sequence, sequence + 1)
            let prices = candidate.snapshot()
            XCTAssertNil(prices.resolvedPrice(forModel: "gemini-4-neon"))
            XCTAssertEqual(try referenceRate("gemini-unpublished", prices: prices).weeklyPercentPerHour, 12)
        }
    }

    func testAntigravityQuotaPaceRequiresARecentAccountReading() throws {
        let now = Date(timeIntervalSince1970: 1_796_249_888)
        let snapshot = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(), observedAt: now)
        let pace = AntigravityObservedPace.Rate(tokensPerHour: 1200, dollarsPerHour: 0.5,
                                               estimatedQuota: .init(weeklyPercentPerHour: 1, fiveHourMinutesPerHour: 2))
        let state = AntigravityQuotaStore.State.ready(snapshot)
        for presentation in [RunwayPresentation.weekly, .fiveHour] {
            for unconfirmed in [AntigravityQuotaStore.State.unavailable(.accountUnavailable), .loading, .unavailable(.signedOut)] {
                let result = AntigravityHUDSessions.displayedRate(pace, presentation: presentation,
                                                                 allowsQuota: unconfirmed.allowsRunwayQuotaEstimates(at: now))
                XCTAssertEqual(result.0, .tokensPerHour)
                XCTAssertEqual(result.1, 1200)
            }
        }
        let subscribed = AntigravityHUDSessions.displayedRate(pace, presentation: .weekly,
                                                             allowsQuota: state.allowsRunwayQuotaEstimates(at: now))
        XCTAssertEqual(subscribed.0, .weeklyPercentPerHour)
        XCTAssertEqual(subscribed.1, 1)
        XCTAssertFalse(state.allowsRunwayQuotaEstimates(at: now.addingTimeInterval(300)))
        XCTAssertTrue(state.afterFailure(.timedOut, at: now.addingTimeInterval(120))
            .allowsRunwayQuotaEstimates(at: now.addingTimeInterval(121)))
        XCTAssertEqual(RunwayRateTextTestHook.text(1e25, unit: .quotaMinutesPerHour), "n/a")
    }

    private func referenceManifest(sequence: Int, fallback: Double, gemini: Double, neon: Double,
                                   referenceModel: String = "claude-sonnet-5-5") throws -> Data {
        func row(_ factor: Double, _ model: String) -> [String: Any] {
            ["weeklyPointsPerDollar": factor, "fiveHourPointsPerDollar": 2 * factor, "fallbackPriceModel": model]
        }
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(RunwayPriceTable.bundledJSON.utf8)) as? [String: Any])
        object["sequence"] = sequence
        object["antigravityQuota"] = [
            "fallback": row(fallback, referenceModel),
            "pools": ["gemini": row(gemini, "gemini-4-neon")],
            "models": ["gemini-4-neon": row(neon, "gemini-4-neon"),
                       "gemini-4-neon-xhigh": row(neon * 2, "gemini-4-neon")]
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func quotaEvents(_ model: String, input: Int = 1_000_000, cached: Int = 0, output: Int = 0)
        -> [TelemetryUsageEvent] {
        AntigravityTelemetryAccumulator.accumulate(lines: [
            """
            {"type":"PLANNER_RESPONSE","model":"\(model)","created_at":"2026-12-03T20:01:00Z",
             "input_tokens":\(input),"cache_read_tokens":\(cached),"output_tokens":\(output)}
            """
        ]).usageEvents
    }

    private func referenceRate(_ model: String, prices: RunwayPriceSnapshot,
                               input: Int = 1_000_000, cached: Int = 0, output: Int = 0)
        throws -> AntigravityQuotaReferenceTable.Rate {
        let reference = try XCTUnwrap(prices.antigravityQuota)
        let breakdown = try XCTUnwrap(reference.rate(events: quotaEvents(model, input: input, cached: cached, output: output),
                                                     periodsPerHour: 1, prices: prices, now: Date()))
        return try XCTUnwrap(breakdown.byPool[.init(model: model)])
    }

    private func localized(_ resource: LocalizedStringResource) -> String {
        String(localized: resource)
    }

    private func claudeQuota(transientReason: String?, stale: Bool = false) -> QuotaData {
        // provider/percent/reset fields have no memberwise defaults.
        var q = QuotaData(provider: .claude,
                          fiveHourRemainingPercent: 73,
                          fiveHourResetText: "",
                          weekRemainingPercent: 91,
                          weekResetText: "")
        q.transientReason = transientReason
        q.dataIsStale = stale
        return q
    }

    func testCaption_rateLimited_saysRateLimited() {
        let q = claudeQuota(transientReason: "Rate limited — retrying shortly")
        XCTAssertEqual(localized(q.reconnectingCaption), "rate limited — retrying…")
        XCTAssertFalse(q.reconnectingCaptionUsesProviderName)
        XCTAssertTrue(q.isRateLimited)
    }

    func testCaption_transientUnavailable_saysRetrying() {
        let q = claudeQuota(transientReason: "Temporarily unavailable — retrying")
        XCTAssertEqual(localized(q.reconnectingCaption), "retrying…")
        XCTAssertFalse(q.reconnectingCaptionUsesProviderName)
        XCTAssertFalse(q.isRateLimited)
    }

    func testCaption_noReason_fallsBackToReconnecting() {
        XCTAssertEqual(localized(claudeQuota(transientReason: nil).reconnectingCaption), "reconnecting…")
        XCTAssertEqual(localized(claudeQuota(transientReason: "").reconnectingCaption), "reconnecting…")
        XCTAssertTrue(claudeQuota(transientReason: nil).reconnectingCaptionUsesProviderName)
    }

    func testCaption_unrecognizedReason_fallsBackToReconnecting() {
        // Unknown manager captions must never leak raw sentence-case prose
        // into the compact QM cell.
        let q = claudeQuota(transientReason: "Some future caption we have not mapped")
        XCTAssertEqual(localized(q.reconnectingCaption), "reconnecting…")
        XCTAssertTrue(q.reconnectingCaptionUsesProviderName)
    }

    func testAntigravityQuotaKeepsRawFractionAndRealWeeklyReset() throws {
        let now = Date(timeIntervalSince1970: 1_796_249_888)
        let snapshot = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(), observedAt: now)
        XCTAssertEqual(snapshot.groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
        XCTAssertEqual(snapshot.groups.map(\.compactLabel), ["Gemini", String(localized: "Other")])
        XCTAssertEqual(snapshot.groups[0].bucket(for: .fiveHour)?.id, "gemini-5h")
        XCTAssertEqual(snapshot.groups[0].bucket(for: .weekly)?.id, "gemini-weekly")
        XCTAssertNil(snapshot.groups[1].bucket(for: .fiveHour))

        let weekly = try XCTUnwrap(snapshot.groups[0].buckets.first)
        XCTAssertEqual(weekly.remainingFraction, 0.999305009841919)
        XCTAssertEqual(weekly.displayedFraction(showUsed: false), weekly.remainingFraction)
        XCTAssertEqual(weekly.displayedFraction(showUsed: true), 0.000694990158081, accuracy: 0.000000000000001)
        XCTAssertEqual(weekly.compactPercentLabel(showUsed: false), ">99%")
        XCTAssertEqual(weekly.compactPercentLabel(showUsed: true), "<1%")
        XCTAssertFalse(weekly.isFull)
        XCTAssertFalse(weekly.isExhausted)
        XCTAssertEqual(weekly.futureReset(at: now), ISO8601DateFormatter().date(from: "2026-12-09T00:23:47Z"))

        let rolling = snapshot.groups[0].buckets[1]
        XCTAssertEqual(rolling.compactPercentLabel(showUsed: false), "100%")
        XCTAssertEqual(rolling.compactPercentLabel(showUsed: true), "0%")
        XCTAssertTrue(rolling.isFull)
        XCTAssertNotNil(rolling.resetAt)
        XCTAssertFalse(rolling.showsReset)
        XCTAssertNil(rolling.futureReset(at: now))

        let epoch = try XCTUnwrap(snapshot.groups[1].buckets.first)
        XCTAssertTrue(epoch.showsReset)
        XCTAssertNil(epoch.resetAt)
        XCTAssertNil(epoch.futureReset(at: now))
    }

    func testAntigravityQuotaSeparatesTinyPositiveBalanceFromExhaustion() throws {
        let now = Date(timeIntervalSince1970: 1_796_249_888)
        let tiny = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(fraction: 0.00001), observedAt: now)
        let empty = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(fraction: 0), observedAt: now)
        XCTAssertEqual(tiny.groups[0].buckets[0].displayedFraction(showUsed: false), 0.00001)
        XCTAssertFalse(tiny.groups[0].buckets[0].isExhausted)
        XCTAssertTrue(empty.groups[0].buckets[0].isExhausted)
        XCTAssertEqual(tiny.groups[0].buckets[0].compactPercentLabel(showUsed: false), "<1%")
        XCTAssertEqual(empty.groups[0].buckets[0].compactPercentLabel(showUsed: false), "0%")
    }

    func testAntigravityRetryKeepsOriginalReadingForAtMostFiveMinutes() throws {
        let observed = Date(timeIntervalSince1970: 1_796_249_888)
        let snapshot = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(), observedAt: observed)
        let firstFailure = AntigravityQuotaStore.State.ready(snapshot)
            .afterFailure(.timedOut, at: observed.addingTimeInterval(120))
        guard case .retrying(let retained, .timedOut) = firstFailure else {
            return XCTFail("Timeout should retain a recent reading")
        }
        XCTAssertEqual(retained, snapshot)

        let secondFailure = firstFailure.afterFailure(.transientRequestFailed, at: observed.addingTimeInterval(240))
        XCTAssertEqual(secondFailure.visibleSnapshot(at: observed.addingTimeInterval(299)), snapshot)
        XCTAssertNil(secondFailure.visibleSnapshot(at: observed.addingTimeInterval(300)))
        guard case .unavailable(.timedOut) = secondFailure.afterFailure(.timedOut, at: observed.addingTimeInterval(300)) else {
            return XCTFail("Repeated failures must not extend the original reading's lifetime")
        }
    }

    func testAntigravityDropsCachedQuotaWhenTheAccountOrResponseIsUncertain() throws {
        let observed = Date(timeIntervalSince1970: 1_796_249_888)
        let snapshot = try AntigravityQuotaSnapshot.decode(antigravityQuotaPayload(), observedAt: observed)
        let current = AntigravityQuotaStore.State.ready(snapshot)
        let now = observed.addingTimeInterval(30)
        for failure in [AntigravityQuotaProbe.classifyFailure("unauthenticated: use /login"),
                        AntigravityQuotaProbe.classifyFailure("API key mode"),
                        AntigravityQuotaProbe.classifyFailure("unrecognized failure"),
                        .cliUnavailable, .unsupportedCLI, .invalidResponse] {
            let cleared = current.afterFailure(failure, at: now)
            XCTAssertNil(cleared.visibleSnapshot(at: now))
            XCTAssertNil(cleared.afterFailure(.timedOut, at: now).visibleSnapshot(at: now))
        }
        let newSession = AntigravityQuotaStore.State.loading
        XCTAssertNil(newSession.afterFailure(.timedOut, at: now).visibleSnapshot(at: now))
        let temporary = AntigravityQuotaProbe.classifyFailure("connection reset by peer")
        XCTAssertEqual(current.afterFailure(temporary, at: now).visibleSnapshot(at: now), snapshot)
    }

    func testAntigravityQuotaRejectsDuplicateWindowsInOneGroup() throws {
        let payload = try XCTUnwrap(String(data: antigravityQuotaPayload(), encoding: .utf8))
        let duplicate = payload.replacingOccurrences(of: "\"window\": \"5h\"", with: "\"window\": \"weekly\"")
        XCTAssertNotEqual(payload, duplicate)
        XCTAssertThrowsError(try AntigravityQuotaSnapshot.decode(Data(duplicate.utf8), observedAt: Date()))
    }

    func testAntigravityQuotaRequiresDedicatedUsageCommand() {
        XCTAssertTrue(AntigravityQuotaProbe.advertisesDedicatedQuota(in: """
        Usage of agy:
        Available subcommands:
          usage           Show account quota usage
        """))
        XCTAssertFalse(AntigravityQuotaProbe.advertisesDedicatedQuota(in: """
        Usage of agy:
          --print         Run a single prompt, such as /usage
        """))
    }

    func testAntigravityQuotaRejectsInvalidFractionsAndNonQuotaTurn() throws {
        let now = Date()
        for invalid in [antigravityQuotaPayload(fraction: -0.01),
                        antigravityQuotaPayload(fraction: 1.01),
                        antigravityQuotaPayload(status: "ERROR"),
                        antigravityQuotaPayload(turns: 1),
                        antigravityQuotaPayload(conversationID: "mock-session")] {
            XCTAssertThrowsError(try AntigravityQuotaSnapshot.decode(invalid, observedAt: now))
        }
    }

    private func antigravityQuotaPayload(fraction: Double = 0.999305009841919,
                                         status: String = "SUCCESS",
                                         turns: Int = 0,
                                         conversationID: String = "") -> Data {
        Data("""
        {
          "status": "\(status)", "num_turns": \(turns), "usage": {"total_tokens": 0}, "conversation_id": "\(conversationID)",
          "command": {"name": "usage", "data": {"groups": [
            {"name": "Gemini Models", "buckets": [
              {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": \(fraction), "reset_time": "2026-12-09T00:23:47Z"},
              {"id": "gemini-5h", "window": "5h", "remaining_fraction": 1, "reset_time": "2026-12-03T03:02:51Z"}
            ]},
            {"name": "Claude and GPT models", "buckets": [
              {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"}
            ]}
          ]}}
        }
        """.utf8)
    }

    func testQuotaMeterProviderVisibilityDefaultsToAllShown() {
        for provider in QuotaMeterProvider.allCases {
            XCTAssertTrue(QuotaMeterProviderVisibility.isVisible(provider, hiddenProvidersRaw: ""))
            XCTAssertTrue(QuotaMeterProviderVisibility.isVisible(provider, hiddenProvidersRaw: "[]"))
        }
    }

    func testQuotaMeterProviderVisibilityTogglesIndependently() {
        let claudeHidden = QuotaMeterProviderVisibility.setting(
            .claude,
            visible: false,
            hiddenProvidersRaw: QuotaMeterProviderVisibility.defaultRawValue
        )
        XCTAssertFalse(QuotaMeterProviderVisibility.isVisible(.claude, hiddenProvidersRaw: claudeHidden))
        XCTAssertTrue(QuotaMeterProviderVisibility.isVisible(.codex, hiddenProvidersRaw: claudeHidden))

        let bothHidden = QuotaMeterProviderVisibility.setting(.codex, visible: false, hiddenProvidersRaw: claudeHidden)
        XCTAssertFalse(QuotaMeterProviderVisibility.isVisible(.claude, hiddenProvidersRaw: bothHidden))
        XCTAssertFalse(QuotaMeterProviderVisibility.isVisible(.codex, hiddenProvidersRaw: bothHidden))
    }

    func testQuotaMeterProviderVisibilityPreservesUnknownFutureIDs() {
        let raw = "[\"future-provider\",\"claude\"]"
        let updated = QuotaMeterProviderVisibility.setting(.claude, visible: true, hiddenProvidersRaw: raw)
        XCTAssertEqual(QuotaMeterProviderVisibility.hiddenIDs(from: updated), ["future-provider"])
    }
}
