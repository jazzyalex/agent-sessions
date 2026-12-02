import XCTest
import Dispatch
@testable import AgentSessions

/// Covers the calibration acceptance rules and the activity ledger. These are the
/// guards that make `Wk` an honest estimate rather than a plausible-looking number.
final class WeeklyQuotaCalibrationTests: XCTestCase {

    // These fixtures use the GPT-5.6 Sol promotional output rate of $20/MTok.
    private let t0 = Date(timeIntervalSince1970: 1_789_473_600) // 2026-09-15 12:00 UTC

    private func scope(priceRevision: Int = 1,
                       account: String? = "acct-1",
                       source: String = "oauth",
                       shape: String = "5h+weekly") -> WeeklyQuotaCalibrationScope {
        WeeklyQuotaCalibrationScope(
            provider: "codex",
            accountHash: WeeklyQuotaCalibrationScope.hashAccount(account),
            sourceFamily: source,
            limitShape: shape,
            priceRevision: priceRevision
        )
    }

    /// Bank `dollarsWorth` of priced output tokens across the interval, one bucket
    /// per minute so poll continuity holds.
    private func fillLedger(_ ledger: WeeklyQuotaActivityLedger,
                            from: Date,
                            minutes: Int,
                            outputTokensPerMinute: Double,
                            model: String? = "gpt-5.6") {
        let prices = RunwayPriceTable.makeForTesting()
        var cumulative = 0.0
        for i in 0...minutes {
            let at = from.addingTimeInterval(Double(i) * 60)
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(logPath: "/s1", capturedAt: at, input: 0,
                                            cachedInput: 0, output: cumulative,
                                            cacheCreation: 0, modelSlug: model)
            ], priceTable: prices, now: at)
            cumulative += outputTokensPerMinute
        }
    }

    // MARK: - Ledger

    func testLiveCalibrationRequiresOnePriceRevisionAcrossItsInterval() throws {
        let transport = RunwayManifestTestTransport()
        let prices = transport.makeTable()
        let ledger = WeeklyQuotaActivityLedger(provider: "codex")
        var tracker = WeeklyQuotaCalibrationTracker()
        let reset = t0.addingTimeInterval(604_800)
        let oldScope = scope(priceRevision: prices.rateRevision(forProvider: "codex"))

        func record(_ output: Double, at time: Date) {
            ledger.recordIncremental(events: [WeeklyQuotaTokenEvent(
                logPath: "/live", capturedAt: time, input: 0, cachedInput: 0,
                output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: time)
        }

        record(0, at: t0)
        tracker.update(remainingPercent: 85, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: oldScope, ledger: ledger, now: t0)
        record(50_000, at: t0.addingTimeInterval(60))
        XCTAssertTrue(prices.loadForTesting(json: try transport.manifest(
            sequence: prices.sequence + 1, excluding: "gpt-6.2-sol")))
        let switchedAt = t0.addingTimeInterval(120)
        record(50_000, at: switchedAt)

        XCTAssertNil(tracker.update(remainingPercent: 84, hasExactPercent: false, resetAt: reset,
                                    observedAt: switchedAt, scope: oldScope, ledger: ledger, now: switchedAt))
        let newScope = scope(priceRevision: prices.rateRevision(forProvider: "codex"))
        XCTAssertNotEqual(oldScope.priceRevision, newScope.priceRevision)
        XCTAssertTrue(try XCTUnwrap(ledger.activity(from: t0, to: switchedAt,
                                                   matchingPriceRevision: newScope.priceRevision))
            .hadIncompleteCoverage)
        tracker.update(remainingPercent: 84, hasExactPercent: false, resetAt: reset,
                       observedAt: switchedAt, scope: newScope, ledger: ledger, now: switchedAt)
        let later = switchedAt.addingTimeInterval(60)
        record(50_000, at: later)
        let result = try XCTUnwrap(tracker.update(
            remainingPercent: 83, hasExactPercent: false, resetAt: reset,
            observedAt: later, scope: newScope, ledger: ledger, now: later))
        XCTAssertEqual(result.percentPointsPerDollar, 1, accuracy: 0.0001)
    }

    /// The reason the ledger exists: a session that burns and then ENDS must stay
    /// in the denominator, or the calibration is inflated and every surviving row
    /// is overstated.
    func testLedgerKeepsActivityFromSessionsThatEnded() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        // Two cycles of a session that then disappears entirely.
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/gone", capturedAt: t0, input: 0, cachedInput: 0,
                                        output: 0, cacheCreation: 0, modelSlug: "gpt-5.6")
        ], priceTable: prices, now: t0)
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/gone", capturedAt: t0.addingTimeInterval(60),
                                        input: 0, cachedInput: 0, output: 1_000_000,
                                        cacheCreation: 0, modelSlug: "gpt-5.6")
        ], priceTable: prices, now: t0.addingTimeInterval(60))
        // Session is gone from here on; later cycles see nothing.
        ledger.record(observations: [], priceTable: prices, now: t0.addingTimeInterval(120))

        let activity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(120))
        // 1M output tokens of gpt-5.6 at $20/MTok.
        XCTAssertEqual(activity?.dollars ?? 0, 20.0, accuracy: 0.001)
    }

    func testLedgerFirstSightingBanksNothing() {
        let ledger = WeeklyQuotaActivityLedger()
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/s", capturedAt: t0, input: 0, cachedInput: 0,
                                        output: 5_000_000, cacheCreation: 0, modelSlug: "gpt-5.6")
        ], priceTable: RunwayPriceTable.makeForTesting(), now: t0)
        XCTAssertEqual(ledger.activity(from: t0.addingTimeInterval(-1), to: t0)?.dollars ?? -1, 0)
    }

    func testLedgerFlagsUnpricedActivity() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        for (i, total) in [0.0, 1_000_000.0].enumerated() {
            let at = t0.addingTimeInterval(Double(i) * 60)
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(logPath: "/s", capturedAt: at, input: 0, cachedInput: 0,
                                            output: total, cacheCreation: 0,
                                            modelSlug: "no-such-model-xyz")
            ], priceTable: prices, now: at)
        }
        let activity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(60))
        XCTAssertTrue(activity?.hadUnpriced ?? false)
        XCTAssertEqual(activity?.dollars ?? -1, 0)
    }

    func testLedgerRejectsCacheWritesWithoutPublishedRate() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        for (index, writes) in [0.0, 1_000_000.0].enumerated() {
            let at = t0.addingTimeInterval(Double(index) * 60)
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(
                    logPath: "/write", capturedAt: at, input: 0, cachedInput: 0,
                    output: 0, cacheCreation: writes, modelSlug: "gpt-5.5")
            ], priceTable: prices, now: at)
        }
        let activity = ledger.activity(from: t0.addingTimeInterval(-1),
                                       to: t0.addingTimeInterval(60))
        XCTAssertTrue(activity?.hadUnpriced ?? false)
        XCTAssertEqual(activity?.dollars ?? -1, 0)
    }

    func testIncrementalLedgerRejectsCacheWritesWithoutPublishedRate() {
        let ledger = WeeklyQuotaActivityLedger()
        let event = WeeklyQuotaTokenEvent(
            logPath: "/write", eventID: "unpriced-write",
            capturedAt: t0, input: 0, cachedInput: 0, output: 0,
            cacheCreation: 1_000_000, modelSlug: "gpt-5.5")
        ledger.recordIncremental(events: [event],
                                 priceTable: RunwayPriceTable.makeForTesting(),
                                 now: t0)
        let activity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)
        XCTAssertTrue(activity?.hadUnpriced ?? false)
        XCTAssertEqual(activity?.dollars ?? -1, 0)
    }

    func testLedgerIncrementalPathDedupesRepeatedEvents() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let event = WeeklyQuotaTokenEvent(logPath: "/c", capturedAt: t0, input: 0, cachedInput: 0,
                                          output: 1_000_000, cacheCreation: 0,
                                          modelSlug: "claude-sonnet-5")
        // The parser re-reads an overlapping tail every cycle; the same event must
        // only ever be banked once.
        ledger.recordIncremental(events: [event], priceTable: prices, now: t0)
        ledger.recordIncremental(events: [event], priceTable: prices, now: t0.addingTimeInterval(60))
        let once = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)?.dollars ?? 0
        let twice = ledger.activity(from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(60))?.dollars ?? 0
        XCTAssertGreaterThan(once, 0)
        XCTAssertEqual(once, twice, accuracy: 0.0001)
    }

    /// The live calibration ledgers measure provider quota spend. A Claude Code or
    /// Codex record on a third-party model (`glm-4.7`, which the v2 table prices for
    /// Session Info) is not that spend, so each provider's ledger sees only its own
    /// rows and poisons the interval instead of banking dollars.
    func testProviderLedgersLeaveThirdPartyModelsUnpriced() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        XCTAssertNotNil(prices.price(forModel: "glm-4.7"), "precondition: the v2 table has a glm-4.7 row")
        for provider in ["claude", "codex"] {
            let ledger = store.ledger(provider: provider)
            let event = WeeklyQuotaTokenEvent(logPath: "/\(provider)", eventID: "glm",
                                              capturedAt: t0, input: 0, cachedInput: 0,
                                              output: 1_000_000, cacheCreation: 0,
                                              modelSlug: "glm-4.7")
            ledger.recordIncremental(events: [event], priceTable: prices, now: t0)
            let activity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)
            XCTAssertTrue(activity?.hadUnpriced ?? false, provider)
            XCTAssertEqual(activity?.dollars ?? -1, 0, provider)
        }
    }

    /// Each provider ledger still prices its own rows, and only its own.
    func testProviderLedgersPriceOnlyTheirOwnRows() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        for (provider, own, foreign) in [("claude", "claude-sonnet-5", "gpt-5.6"),
                                         ("codex", "gpt-5.6", "claude-sonnet-5")] {
            let ledger = store.ledger(provider: provider)
            ledger.recordIncremental(events: [
                WeeklyQuotaTokenEvent(logPath: "/own", eventID: "own", capturedAt: t0,
                                      input: 0, cachedInput: 0, output: 1_000_000,
                                      cacheCreation: 0, modelSlug: own)
            ], priceTable: prices, now: t0)
            let ownActivity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)
            XCTAssertFalse(ownActivity?.hadUnpriced ?? true, provider)
            XCTAssertGreaterThan(ownActivity?.dollars ?? 0, 0, provider)
            ledger.recordIncremental(events: [
                WeeklyQuotaTokenEvent(logPath: "/foreign", eventID: "foreign",
                                      capturedAt: t0.addingTimeInterval(60),
                                      input: 0, cachedInput: 0, output: 1_000_000,
                                      cacheCreation: 0, modelSlug: foreign)
            ], priceTable: prices, now: t0.addingTimeInterval(60))
            let both = ledger.activity(from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(60))
            XCTAssertTrue(both?.hadUnpriced ?? false, "\(provider) must not price \(foreign)")
        }
    }

    func testLedgerDoesNotRebillEventsAfterNativeArchiveMove() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let event = WeeklyQuotaTokenEvent(
            logPath: "/codex/sessions/rollout-1.jsonl", eventID: "turn-1",
            capturedAt: t0, input: 0, cachedInput: 0, output: 1_000_000,
            cacheCreation: 0, modelSlug: "gpt-5.6")
        ledger.recordIncremental(events: [event], priceTable: prices, now: t0)
        let archived = WeeklyQuotaTokenEvent(
            logPath: "/codex/archived_sessions/rollout-1.jsonl", eventID: "turn-1",
            capturedAt: t0, input: 0, cachedInput: 0, output: 1_000_000,
            cacheCreation: 0, modelSlug: "gpt-5.6")
        ledger.recordIncremental(events: [archived], priceTable: prices,
                                 now: t0.addingTimeInterval(60))
        let once = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)?.dollars ?? 0
        let afterMove = ledger.activity(
            from: t0.addingTimeInterval(-1), to: t0.addingTimeInterval(60))?.dollars ?? 0
        XCTAssertEqual(afterMove, once, accuracy: 0.0001)
    }

    func testIncrementalLedgerKeepsEventTimeAndMarksLateDiscovery() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        ledger.recordIncremental(events: [], priceTable: prices, now: t0)

        let onTime = WeeklyQuotaTokenEvent(
            logPath: "/c", eventID: "on-time", capturedAt: t0.addingTimeInterval(30),
            input: 0, cachedInput: 0, output: 1_000_000, cacheCreation: 0,
            modelSlug: "gpt-5.6")
        ledger.recordIncremental(events: [onTime], priceTable: prices,
                                 now: t0.addingTimeInterval(60))

        let late = WeeklyQuotaTokenEvent(
            logPath: "/c", eventID: "late", capturedAt: t0.addingTimeInterval(20),
            input: 0, cachedInput: 0, output: 1_000_000, cacheCreation: 0,
            modelSlug: "gpt-5.6")
        ledger.recordIncremental(events: [late], priceTable: prices,
                                 now: t0.addingTimeInterval(120))

        let historical = ledger.activity(from: t0, to: t0.addingTimeInterval(60))
        XCTAssertEqual(historical?.dollars ?? 0, 40, accuracy: 0.001)
        XCTAssertTrue(historical?.hadIncompleteCoverage ?? false,
                      "late discovery invalidates the interval where the event occurred")

        let later = ledger.activity(from: t0.addingTimeInterval(60),
                                    to: t0.addingTimeInterval(120))
        XCTAssertEqual(later?.dollars ?? -1, 0, accuracy: 0.001,
                       "historical work must not be charged to its discovery poll")
        XCTAssertFalse(later?.hadIncompleteCoverage ?? true)
    }

    func testIncrementalLedgerKeepsDistinctSameTimestampEvents() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let at = t0.addingTimeInterval(30)
        let events = ["request-a", "request-b"].map {
            WeeklyQuotaTokenEvent(logPath: "/c", eventID: $0, capturedAt: at,
                                  input: 0, cachedInput: 0, output: 1_000_000,
                                  cacheCreation: 0, modelSlug: "gpt-5.6")
        }
        ledger.recordIncremental(events: events, priceTable: prices,
                                 now: t0.addingTimeInterval(60))
        XCTAssertEqual(ledger.activity(from: t0, to: t0.addingTimeInterval(60))?.dollars ?? 0,
                       40, accuracy: 0.001)
    }

    func testIncrementalLedgerMarksIncompleteScannerCoverage() {
        let ledger = WeeklyQuotaActivityLedger()
        ledger.recordIncremental(
            events: [],
            priceTable: RunwayPriceTable.makeForTesting(),
            now: t0,
            coverageComplete: false
        )

        let activity = ledger.activity(from: t0.addingTimeInterval(-1), to: t0)
        XCTAssertTrue(activity?.hadIncompleteCoverage ?? false)
    }

    func testOutOfOrderPollCompletionDoesNotRegressLateDiscoveryBoundary() {
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        ledger.recordIncremental(events: [], priceTable: prices,
                                 now: t0.addingTimeInterval(60))
        ledger.recordIncremental(events: [], priceTable: prices,
                                 now: t0.addingTimeInterval(30))

        let late = WeeklyQuotaTokenEvent(
            logPath: "/c", eventID: "late-after-overlap",
            capturedAt: t0.addingTimeInterval(45),
            input: 0, cachedInput: 0, output: 1_000_000,
            cacheCreation: 0, modelSlug: "gpt-5.6")
        ledger.recordIncremental(events: [late], priceTable: prices,
                                 now: t0.addingTimeInterval(120))

        XCTAssertTrue(ledger.activity(from: t0, to: t0.addingTimeInterval(60))?
            .hadIncompleteCoverage ?? false)
    }

    func testIncrementalLedgerRejectsUnknownLargeContextBoundary() {
        let ledger = WeeklyQuotaActivityLedger()
        let event = WeeklyQuotaTokenEvent(
            logPath: "/c", eventID: "unknown-context",
            capturedAt: t0.addingTimeInterval(30),
            input: 300_001, cachedInput: 0, output: 100,
            cacheCreation: 0, modelSlug: "gpt-5.6-sol",
            contextInputTokens: nil)
        ledger.recordIncremental(events: [event],
                                 priceTable: RunwayPriceTable.makeForTesting(),
                                 now: t0.addingTimeInterval(60))

        XCTAssertTrue(ledger.activity(from: t0, to: t0.addingTimeInterval(60))?
            .hadUnpriced ?? false)
    }

    // MARK: - Tracker acceptance

    /// Acceptance test 3: one valid matched interval produces a calibration.
    func testAcceptsOneValidInterval() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)

        XCTAssertNil(tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                                    observedAt: t0, scope: scope(), ledger: ledger, now: t0))
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        // 1M output tokens over the interval = $20; a 1pp drop → 0.05 pp/$.
        let accepted = tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                      observedAt: end, scope: scope(), ledger: ledger, now: end)
        XCTAssertNotNil(accepted)
        XCTAssertEqual(tracker.percentPointsPerDollar(now: end) ?? 0, 0.05, accuracy: 0.005)
    }

    func testConsecutiveTicksBecomeOneRatioOfSumsCandidate() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)

        var cumulativeOutput = 0.0
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/pooled", capturedAt: t0, input: 0,
                                        cachedInput: 0, output: 0, cacheCreation: 0,
                                        modelSlug: "gpt-5.6")
        ], priceTable: prices, now: t0)
        for tick in 1...4 {
            let at = t0.addingTimeInterval(Double(tick) * 10 * 60)
            cumulativeOutput += Double(tick) * 100_000
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(logPath: "/pooled", capturedAt: at, input: 0,
                                            cachedInput: 0, output: cumulativeOutput,
                                            cacheCreation: 0, modelSlug: "gpt-5.6")
            ], priceTable: prices, now: at)
            XCTAssertNotNil(tracker.update(
                remainingPercent: 80 - Double(tick), hasExactPercent: false,
                resetAt: reset, observedAt: at, scope: scope(), ledger: ledger, now: at))
        }

        // $20 total output spend for a 4pp drop. A median of the per-tick
        // ratios would differ because each interval deliberately costs more.
        XCTAssertEqual(tracker.percentPointsPerDollar(now: t0.addingTimeInterval(40 * 60)) ?? 0,
                       4.0 / 20.0, accuracy: 0.0001)
        XCTAssertEqual(tracker.conditioningPercentPoints(now: t0.addingTimeInterval(40 * 60)), 4)
    }

    /// Acceptance test 1's real enabler: a >30-minute interval must still be
    /// accepted. Under the old burn-rate cap this was rejected, which is why
    /// Codex could never calibrate on an ordinary day.
    func testAcceptsIntervalLongerThanThirtyMinutes() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 90, outputTokensPerMinute: 20_000)
        let end = t0.addingTimeInterval(90 * 60)
        XCTAssertNotNil(tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                       observedAt: end, scope: scope(), ledger: ledger, now: end))
    }

    /// Acceptance test 7: a quota drop with no local activity is somebody else's
    /// usage and must never become a calibration.
    func testRejectsDropWithNoLocalActivity() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 0)
        let end = t0.addingTimeInterval(10 * 60)
        XCTAssertNil(tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                    observedAt: end, scope: scope(), ledger: ledger, now: end))
        XCTAssertNil(tracker.percentPointsPerDollar(now: end))
    }

    /// Acceptance test 8: unpriced material activity rejects the whole interval
    /// rather than being quietly excluded from the denominator.
    func testRejectsIntervalContainingUnpricedActivity() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000,
                   model: "no-such-model-xyz")
        let end = t0.addingTimeInterval(10 * 60)
        XCTAssertNil(tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                    observedAt: end, scope: scope(), ledger: ledger, now: end))
    }

    /// Acceptance test 10: a sleep-sized gap re-anchors and learns nothing.
    func testRejectsIntervalWithSleepSizedPollGap() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        // Two observations 40 minutes apart: real activity, but we were not watching
        // in between, so the denominator cannot be trusted.
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/s", capturedAt: t0, input: 0, cachedInput: 0,
                                        output: 0, cacheCreation: 0, modelSlug: "gpt-5.6")
        ], priceTable: prices, now: t0.addingTimeInterval(30))
        let end = t0.addingTimeInterval(40 * 60)
        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/s", capturedAt: end, input: 0, cachedInput: 0,
                                        output: 1_000_000, cacheCreation: 0, modelSlug: "gpt-5.6")
        ], priceTable: prices, now: end)
        XCTAssertNil(tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                    observedAt: end, scope: scope(), ledger: ledger, now: end))
    }

    /// A sub-quantum drop is rounding noise on an integer-percent provider.
    func testRejectsDropBelowProviderQuantum() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        XCTAssertNil(tracker.update(remainingPercent: 79.5, hasExactPercent: false, resetAt: reset,
                                    observedAt: end, scope: scope(), ledger: ledger, now: end))
        // The same drop IS acceptable when the provider reports fractional percent.
        var exact = WeeklyQuotaCalibrationTracker()
        exact.update(remainingPercent: 80, hasExactPercent: true, resetAt: reset,
                     observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        XCTAssertNotNil(exact.update(remainingPercent: 79.5, hasExactPercent: true, resetAt: reset,
                                     observedAt: end, scope: scope(), ledger: ledger, now: end))
    }

    /// Acceptance test 9: a price revision (or account/source/shape change)
    /// invalidates — the learned pp-per-dollar no longer means the same thing.
    func testScopeChangeInvalidates() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        XCTAssertNotNil(tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                                       observedAt: end, scope: scope(), ledger: ledger, now: end))
        XCTAssertNotNil(tracker.percentPointsPerDollar(now: end))

        tracker.update(remainingPercent: 78, hasExactPercent: false, resetAt: reset,
                       observedAt: end.addingTimeInterval(60), scope: scope(priceRevision: 2),
                       ledger: ledger, now: end.addingTimeInterval(60))
        XCTAssertNil(tracker.percentPointsPerDollar(now: end.addingTimeInterval(60)),
                     "a re-priced table must invalidate the learned conversion")
    }

    func testAuthoritativeCodexTransportFallbackPreservesCalibration() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(source: "oauth"), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                       observedAt: end, scope: scope(source: "oauth"), ledger: ledger, now: end)
        let learned = tracker.percentPointsPerDollar(now: end)

        tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                       observedAt: end.addingTimeInterval(60), scope: scope(source: "cli_rpc"),
                       ledger: ledger, now: end.addingTimeInterval(60))

        XCTAssertEqual(tracker.percentPointsPerDollar(now: end.addingTimeInterval(60)), learned)
        XCTAssertEqual(tracker.currentScope?.sourceFamily, "cli_rpc")
    }

    /// A weekly reset re-anchors the counter but must NOT erase a valid conversion.
    func testWeeklyResetKeepsLearnedConversion() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                       observedAt: end, scope: scope(), ledger: ledger, now: end)
        let learned = tracker.percentPointsPerDollar(now: end)

        let newReset = reset.addingTimeInterval(7 * 24 * 3600)
        tracker.update(remainingPercent: 100, hasExactPercent: false, resetAt: newReset,
                       observedAt: end.addingTimeInterval(60), scope: scope(),
                       ledger: ledger, now: end.addingTimeInterval(60))
        XCTAssertEqual(tracker.percentPointsPerDollar(now: end.addingTimeInterval(60)), learned)
    }

    // MARK: - Persistence

    private func persistedCalibration(
        scope calibrationScope: WeeklyQuotaCalibrationScope,
        hasExactPercent: Bool,
        model: String
    ) throws -> (data: Data, ratio: Double) {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: hasExactPercent,
                       resetAt: reset, observedAt: t0, scope: calibrationScope,
                       ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000,
                   model: model)
        let end = t0.addingTimeInterval(10 * 60)
        tracker.update(remainingPercent: 79, hasExactPercent: hasExactPercent,
                       resetAt: reset, observedAt: end, scope: calibrationScope,
                       ledger: ledger, now: end)
        return (try XCTUnwrap(tracker.persistedData()),
                try XCTUnwrap(tracker.percentPointsPerDollar(now: end)))
    }

    /// Acceptance tests 11 and 12: a scoped calibration survives a restart; an
    /// unscoped one (Claude) never does.
    func testOnlyScopedCalibrationSurvivesRestart() throws {
        let persisted = try persistedCalibration(
            scope: scope(), hasExactPercent: false, model: "gpt-5.6")
        let end = t0.addingTimeInterval(10 * 60)
        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        XCTAssertEqual((payload["activityAccountingRevision"] as? NSNumber)?.intValue, 8)
        var restored = WeeklyQuotaCalibrationTracker()
        restored.restore(from: persisted.data, scope: scope(), now: end)
        XCTAssertEqual(try XCTUnwrap(restored.percentPointsPerDollar(now: end)),
                       persisted.ratio, accuracy: 0.000_001)

        // A different account must not adopt it.
        var otherAccount = WeeklyQuotaCalibrationTracker()
        otherAccount.restore(from: persisted.data, scope: scope(account: "acct-2"), now: end)
        XCTAssertNil(otherAccount.percentPointsPerDollar(now: end))
    }

    func testLegacyCodexCalibrationIsRejectedAfterAccountingRevision() throws {
        let persisted = try persistedCalibration(
            scope: scope(), hasExactPercent: false, model: "gpt-5.6")
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        payload.removeValue(forKey: "activityAccountingRevision")
        let legacy = try JSONSerialization.data(withJSONObject: payload)

        var restored = WeeklyQuotaCalibrationTracker()
        restored.restore(from: legacy, scope: scope(), now: t0.addingTimeInterval(10 * 60))
        XCTAssertNil(restored.percentPointsPerDollar(now: t0.addingTimeInterval(10 * 60)))
    }

    func testRevisionSixCodexCalibrationIsRejectedAfterAccountAndCacheWriteCorrection() throws {
        let persisted = try persistedCalibration(
            scope: scope(), hasExactPercent: false, model: "gpt-5.6")
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        payload["activityAccountingRevision"] = 6
        let revisionSix = try JSONSerialization.data(withJSONObject: payload)

        var restored = WeeklyQuotaCalibrationTracker()
        restored.restore(
            from: revisionSix,
            scope: scope(),
            now: t0.addingTimeInterval(10 * 60)
        )
        XCTAssertNil(restored.percentPointsPerDollar(now: t0.addingTimeInterval(10 * 60)))
    }

    func testRevisionTwoCodexCalibrationIsRejectedAfterDecoderCorrection() throws {
        let persisted = try persistedCalibration(
            scope: scope(), hasExactPercent: false, model: "gpt-5.6")
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        payload["activityAccountingRevision"] = 2
        let revisionTwo = try JSONSerialization.data(withJSONObject: payload)

        var restored = WeeklyQuotaCalibrationTracker()
        restored.restore(
            from: revisionTwo,
            scope: scope(),
            now: t0.addingTimeInterval(10 * 60)
        )
        XCTAssertNil(restored.percentPointsPerDollar(now: t0.addingTimeInterval(10 * 60)))
    }

    func testRevisionThreeCodexCalibrationIsRejectedAfterModelChronologyCorrection() throws {
        let persisted = try persistedCalibration(
            scope: scope(), hasExactPercent: false, model: "gpt-5.6")
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        payload["activityAccountingRevision"] = 3
        let revisionThree = try JSONSerialization.data(withJSONObject: payload)

        var restored = WeeklyQuotaCalibrationTracker()
        restored.restore(
            from: revisionThree,
            scope: scope(),
            now: t0.addingTimeInterval(10 * 60)
        )
        XCTAssertNil(restored.percentPointsPerDollar(now: t0.addingTimeInterval(10 * 60)))
    }

    func testLegacyClaudeCalibrationRemainsRevisionOneCompatible() throws {
        let claudeScope = WeeklyQuotaCalibrationScope(
            provider: "claude",
            accountHash: WeeklyQuotaCalibrationScope.hashAccount("claude-account"),
            sourceFamily: "oauth",
            limitShape: "5h+weekly",
            priceRevision: 1)
        let persisted = try persistedCalibration(
            scope: claudeScope, hasExactPercent: true, model: "claude-sonnet-5")
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: persisted.data) as? [String: Any])
        XCTAssertEqual((payload["activityAccountingRevision"] as? NSNumber)?.intValue, 1)
        payload.removeValue(forKey: "activityAccountingRevision")
        let legacy = try JSONSerialization.data(withJSONObject: payload)

        var restored = WeeklyQuotaCalibrationTracker()
        let end = t0.addingTimeInterval(10 * 60)
        restored.restore(from: legacy, scope: claudeScope, now: end)
        XCTAssertEqual(try XCTUnwrap(restored.percentPointsPerDollar(now: end)),
                       persisted.ratio, accuracy: 0.000_001)
    }

    func testUnscopedCalibrationIsNeverPersisted() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        let unscoped = WeeklyQuotaCalibrationScope(provider: "claude", accountHash: nil,
                                                   sourceFamily: "oauth", limitShape: "weekly",
                                                   priceRevision: 1)
        tracker.update(remainingPercent: 80, hasExactPercent: true, resetAt: reset,
                       observedAt: t0, scope: unscoped, ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        tracker.update(remainingPercent: 79, hasExactPercent: true, resetAt: reset,
                       observedAt: end, scope: unscoped, ledger: ledger, now: end)
        XCTAssertNotNil(tracker.percentPointsPerDollar(now: end), "it still works in memory")
        XCTAssertNil(tracker.persistedData(), "but it must never reach disk")
    }

    func testBootstrapSourceFamilyMismatchIsNotServed() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-3600),
            resetsAt: reset, scannedAt: t0)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = "weekly"
        bootstrap.sourceFamily = "oauth"
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)

        let rpcScope = scope(priceRevision: prices.rateRevision(forProvider: "codex"), source: "cli-rpc", shape: "weekly")
        store.observeQuota(provider: "codex", remainingPercent: 80,
                           hasExactPercent: false, resetAt: reset,
                           observedAt: t0, scope: rpcScope, now: t0)

        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                     "a ratio measured by OAuth cannot cross into the CLI-RPC evidence family")
        XCTAssertNil(store.attributionContext(provider: "codex", now: t0))
    }

    func testAccountlessRunwayBootstrapCannotAttributeHistoricalSession() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let suiteName = "test-accountless-runway-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-3600), resetsAt: reset, scannedAt: t0)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = "weekly"
        bootstrap.sourceFamily = "oauth"
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scope(priceRevision: prices.rateRevision(forProvider: "codex")).accountHash
        bootstrap.accountAttributionSafe = false
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0,
                           scope: scope(priceRevision: prices.rateRevision(forProvider: "codex"), source: "oauth", shape: "weekly"),
                           now: t0, defaults: defaults)

        XCTAssertNotNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                        "the live runway may use the current account quota with ordinary local activity")
        XCTAssertEqual(store.runwayCalibration(provider: "codex", now: t0).state,
                       .localEstimate,
                       "historical activity may provide a provisional local rate")
        XCTAssertNil(store.attributionContext(provider: "codex", now: t0),
                     "account-less history cannot be attributed to the current account")
    }

    func testAcceptedLiveIntervalSupersedesUnverifiedBootstrapBeforeTenPoints() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        let ledger = store.ledger(provider: "codex")
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/live", capturedAt: t0, input: 0, cachedInput: 0,
            output: 0, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: t0)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0)
        let later = t0.addingTimeInterval(10 * 60)
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/live", capturedAt: later, input: 0, cachedInput: 0,
            output: 150_000, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: later)
        store.observeQuota(provider: "codex", remainingPercent: 77, hasExactPercent: false,
                           resetAt: reset, observedAt: later, scope: scoped, now: later)

        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 70, dollars: 0.1, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: reset, scannedAt: later)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = scoped.limitShape
        bootstrap.sourceFamily = scoped.sourceFamily
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scoped.accountHash
        bootstrap.accountAttributionSafe = false
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)

        let result = store.runwayCalibration(provider: "codex", now: later)
        XCTAssertEqual(result.state, .localEstimate)
        XCTAssertEqual(result.provenance?.origin, .live,
                       "unverified full-week history cannot veto a current live interval")
        XCTAssertEqual(result.ratio ?? 0, 3.0 / 3.0, accuracy: 0.0001)
        XCTAssertFalse(store.calibrationAbandoned(provider: "codex", now: later),
                       "the waiting budget must honor a displayable live recovery")
        XCTAssertNil(store.attributionContext(provider: "codex", now: later),
                       "a live conversion must not license historical account-less attribution")
    }

    func testShortLiveIntervalWithoutBootstrapRemainsProvisional() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        let ledger = store.ledger(provider: "codex")
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/live", capturedAt: t0, input: 0, cachedInput: 0,
            output: 0, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: t0)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0)
        for step in 1...3 {
            let at = t0.addingTimeInterval(Double(step) * 10 * 60)
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/live", capturedAt: at, input: 0, cachedInput: 0,
                output: Double(step) * 150_000, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: at)
            store.observeQuota(provider: "codex", remainingPercent: 80 - Double(step),
                               hasExactPercent: false, resetAt: reset,
                               observedAt: at, scope: scoped, now: at)
            if step == 1 {
                XCTAssertEqual(store.runwayCalibration(provider: "codex", now: at).state,
                               .measuring, "one integer tick is too noisy to display")
            }
        }
        let later = t0.addingTimeInterval(30 * 60)
        let result = store.runwayCalibration(provider: "codex", now: later)
        XCTAssertEqual(result.state, .localEstimate)
        XCTAssertEqual(result.provenance?.origin, .live)
        XCTAssertFalse(store.calibrationAbandoned(provider: "codex", now: later))
    }

    func testThreeDisjointOnePointIntervalsFormRunwayEstimate() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let prices = RunwayPriceTable.makeForTesting()
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        let reset = t0.addingTimeInterval(604_800)
        for span in 0..<3 {
            let start = t0.addingTimeInterval(Double(span) * 7 * 3600)
            let end = start.addingTimeInterval(10 * 60)
            let reportedReset = reset.addingTimeInterval(Double(span) * 0.2)
            let priorOutput = Double(span) * 150_000
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/disjoint", capturedAt: start, input: 0, cachedInput: 0,
                output: priorOutput, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: start)
            tracker.update(remainingPercent: 80 - Double(span), hasExactPercent: false,
                           resetAt: reportedReset, observedAt: start, scope: scoped,
                           ledger: ledger, now: start)
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/disjoint", capturedAt: end, input: 0, cachedInput: 0,
                output: priorOutput + 150_000, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: end)
            tracker.update(remainingPercent: 79 - Double(span), hasExactPercent: false,
                           resetAt: reportedReset, observedAt: end, scope: scoped,
                           ledger: ledger, now: end)
            if span < 2 {
                XCTAssertNil(tracker.latestRunwayCalibration(now: end))
            } else {
                XCTAssertEqual(tracker.latestRunwayCalibration(now: end)?.dropPercentPoints, 3)
                XCTAssertEqual(tracker.latestRunwayCalibration(now: end)?.percentPointsPerDollar ?? 0,
                               1.0 / 3.0, accuracy: 0.0001)
            }
        }
        let nextStart = t0.addingTimeInterval(21 * 3600)
        let nextEnd = nextStart.addingTimeInterval(10 * 60)
        let nextReset = reset.addingTimeInterval(604_800)
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/disjoint", capturedAt: nextStart, input: 0, cachedInput: 0,
            output: 450_000, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: nextStart)
        tracker.update(remainingPercent: 99, hasExactPercent: false,
                       resetAt: nextReset, observedAt: nextStart, scope: scoped,
                       ledger: ledger, now: nextStart)
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/disjoint", capturedAt: nextEnd, input: 0, cachedInput: 0,
            output: 600_000, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: nextEnd)
        tracker.update(remainingPercent: 98, hasExactPercent: false,
                       resetAt: nextReset, observedAt: nextEnd, scope: scoped,
                       ledger: ledger, now: nextEnd)
        XCTAssertEqual(tracker.latestRunwayCalibration(now: nextEnd)?.dropPercentPoints, 3,
                       "a new one-point week must not erase the prior qualified aggregate")
    }

    func testBootstrapSuppliesProvisionalRunwayRateBeforeObservedInterval() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let suiteName = "test-bootstrap-no-live-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: reset, scannedAt: t0)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = scoped.limitShape
        bootstrap.sourceFamily = scoped.sourceFamily
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scoped.accountHash
        bootstrap.accountAttributionSafe = true
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0,
                           defaults: defaults)

        let result = store.runwayCalibration(provider: "codex", now: t0)
        XCTAssertEqual(result.state, .localEstimate)
        XCTAssertEqual(result.ratio ?? 0, 20.5 / 100, accuracy: 0.0001)
        XCTAssertEqual(result.provenance?.origin, .bootstrap)
    }

    func testObservedLiveIntervalOutranksHistoricalBootstrap() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        let ledger = store.ledger(provider: "codex")
        var output = 0.0
        ledger.record(observations: [WeeklyQuotaTokenObservation(
            logPath: "/qualified", capturedAt: t0, input: 0, cachedInput: 0,
            output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: t0)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0)
        for step in 1...4 {
            let at = t0.addingTimeInterval(Double(step) * 10 * 60)
            output += 150_000 // $3 per tick at $20/MTok output.
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/qualified", capturedAt: at, input: 0, cachedInput: 0,
                output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: at)
            store.observeQuota(provider: "codex", remainingPercent: 80 - Double(step),
                               hasExactPercent: false, resetAt: reset, observedAt: at,
                               scope: scoped, now: at)
        }
        let now = t0.addingTimeInterval(40 * 60)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 70, dollars: 35, unpricedVolumeShare: 0,
            windowStart: reset.addingTimeInterval(-604_800), resetsAt: reset,
            scannedAt: now)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = scoped.limitShape
        bootstrap.sourceFamily = scoped.sourceFamily
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scoped.accountHash
        bootstrap.accountAttributionSafe = true
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)

        XCTAssertNotNil(store.percentPointsPerDollar(provider: "codex", now: now),
                        "the short live span must not overwrite the stored calibration")
        XCTAssertEqual(store.runwayCalibration(provider: "codex", now: now).state,
                       .localEstimate)

        // Once the qualified live span reaches the existing 10pp selection
        // threshold, the contradicted bootstrap is no longer the selected source.
        for step in 5...10 {
            let at = t0.addingTimeInterval(Double(step) * 10 * 60)
            output += 150_000
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/qualified", capturedAt: at, input: 0, cachedInput: 0,
                output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: at)
            store.observeQuota(provider: "codex", remainingPercent: 80 - Double(step),
                               hasExactPercent: false, resetAt: reset, observedAt: at,
                               scope: scoped, now: at)
        }
        let recovered = store.runwayCalibration(provider: "codex",
                                                now: t0.addingTimeInterval(100 * 60))
        XCTAssertEqual(recovered.state, .localEstimate)
        XCTAssertEqual(recovered.provenance?.origin, .live)
    }

    func testHistoricalBootstrapSizeDoesNotOverrideObservedInterval() {
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")

        func state(bootstrapDollars: Double) -> WeeklyRunwayCalibrationState {
            let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
            let ledger = store.ledger(provider: "codex")
            var output = 0.0
            ledger.record(observations: [WeeklyQuotaTokenObservation(
                logPath: "/qualified", capturedAt: t0, input: 0, cachedInput: 0,
                output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
                priceTable: prices, now: t0)
            store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                               resetAt: reset, observedAt: t0, scope: scoped, now: t0)
            for step in 1...4 {
                let at = t0.addingTimeInterval(Double(step) * 10 * 60)
                output += 150_000 // Four points over $12.
                ledger.record(observations: [WeeklyQuotaTokenObservation(
                    logPath: "/qualified", capturedAt: at, input: 0, cachedInput: 0,
                    output: output, cacheCreation: 0, modelSlug: "gpt-5.6")],
                    priceTable: prices, now: at)
                store.observeQuota(provider: "codex", remainingPercent: 80 - Double(step),
                                   hasExactPercent: false, resetAt: reset, observedAt: at,
                                   scope: scoped, now: at)
            }
            let at = t0.addingTimeInterval(40 * 60)
            var bootstrap = WeeklyQuotaBootstrapResult(
                usedPercentPoints: 70, dollars: bootstrapDollars, unpricedVolumeShare: 0,
                windowStart: reset.addingTimeInterval(-604_800), resetsAt: reset,
                scannedAt: at)
            bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
            bootstrap.limitShape = scoped.limitShape
            bootstrap.sourceFamily = scoped.sourceFamily
            bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
            bootstrap.accountHash = scoped.accountHash
            bootstrap.accountAttributionSafe = true
            store.setBootstrapForTesting(provider: "codex", result: bootstrap)
            return store.runwayCalibration(provider: "codex", now: at).state
        }

        XCTAssertEqual(state(bootstrapDollars: 140), .localEstimate)
        XCTAssertEqual(state(bootstrapDollars: 1_410), .localEstimate,
                       "historical denominator size cannot override an observed interval")
    }

    func testCarriedBootstrapProvenanceIsSeparateFromLatestQuotaObservation() throws {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let oldReset = t0.addingTimeInterval(604_800)
        let observedAt = oldReset.addingTimeInterval(60)
        let currentReset = oldReset.addingTimeInterval(604_800)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 30, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-604_800),
            resetsAt: oldReset, scannedAt: t0)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = "weekly"
        bootstrap.sourceFamily = "oauth"
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scope(priceRevision: prices.rateRevision(forProvider: "codex")).accountHash
        bootstrap.accountAttributionSafe = true
        store.setBestBootstrapForTesting(provider: "codex", result: bootstrap)

        let currentScope = scope(priceRevision: prices.rateRevision(forProvider: "codex"), source: "oauth", shape: "weekly")
        store.observeQuota(provider: "codex", remainingPercent: 90,
                           hasExactPercent: false, resetAt: currentReset,
                           observedAt: observedAt, scope: currentScope, now: observedAt)

        let context = try XCTUnwrap(store.attributionContext(provider: "codex", now: observedAt))
        XCTAssertEqual(context.calibrationProvenance.origin, .carriedBootstrap)
        XCTAssertEqual(context.calibrationProvenance.scannedAt, t0)
        XCTAssertEqual(context.calibrationProvenance.originResetAt, oldReset)
        XCTAssertEqual(context.calibrationProvenance.sourceFamily, "oauth")
        XCTAssertEqual(context.latestSnapshot?.observedAt, observedAt)
        XCTAssertEqual(context.latestSnapshot?.resetAt, currentReset)
    }

    func testAccountlessLedgerFresheningCannotChangeHistoricalAttribution() throws {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let suiteName = "test-attribution-freshening-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prices = RunwayPriceTable.makeForTesting()
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"), shape: "weekly")
        let reset = t0.addingTimeInterval(604_800)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-3600), resetsAt: reset, scannedAt: t0)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = scoped.limitShape
        bootstrap.sourceFamily = scoped.sourceFamily
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        bootstrap.accountHash = scoped.accountHash
        bootstrap.accountAttributionSafe = true
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)
        let ledger = store.ledger(provider: "codex")
        ledger.recordIncremental(events: [], priceTable: prices, now: t0)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0,
                           defaults: defaults)
        store.recordUsedPercentForTesting(provider: "codex", usedPercentPoints: 20,
                                          resetsAt: reset)
        let later = t0.addingTimeInterval(60)
        ledger.recordIncremental(events: [WeeklyQuotaTokenEvent(
            logPath: "/accountless.jsonl", eventID: "new-turn", capturedAt: later,
            input: 0, cachedInput: 0, output: 1_000_000,
            cacheCreation: 0, modelSlug: "gpt-5.6")],
            priceTable: prices, now: later)
        let context = try XCTUnwrap(store.attributionContext(provider: "codex", now: later))
        XCTAssertEqual(context.percentPointsPerDollar, 20.5 / 100, accuracy: 0.0001)
        XCTAssertEqual(store.percentPointsPerDollar(provider: "codex", now: later) ?? 0,
                       20.5 / 120, accuracy: 0.0001,
                       "Runway diagnostics may freshen while attribution stays immutable")
    }

    /// The waiting clock must be bounded, and the budget runs from APP LAUNCH.
    /// Uses a private store: `.shared` carries a launch timestamp from whenever
    /// the first test touched it, which made an earlier version of this test pass
    /// alone and fail in the suite.
    func testWaitingBudgetGivesUpAfterOneMinute() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        XCTAssertFalse(store.calibrationAbandoned(provider: "codex", now: t0.addingTimeInterval(5)))
        XCTAssertTrue(store.calibrationAbandoned(
            provider: "codex",
            now: t0.addingTimeInterval(WeeklyQuotaCalibrationStore.waitingBudget + 5)))
    }

    /// An unscoped bootstrap does not answer the Runway question, even though
    /// its raw conversion remains available to other store consumers.
    func testUnverifiedBootstrapDoesNotExtendWaitingBudget() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.setBootstrapForTesting(provider: "codex", result: WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: t0.addingTimeInterval(604_800), scannedAt: t0))
        XCTAssertTrue(store.calibrationAbandoned(
            provider: "codex",
            now: t0.addingTimeInterval(WeeklyQuotaCalibrationStore.waitingBudget + 600)))
        // 20.5/100, not 20/100: the reported integer is a floor, so the served
        // ratio takes the quantization midpoint on every path.
        XCTAssertEqual(store.percentPointsPerDollar(provider: "codex", now: t0) ?? 0,
                       20.5 / 100, accuracy: 0.0001)
        XCTAssertEqual(store.runwayCalibration(provider: "codex", now: t0).state,
                       .measuring)
    }

    /// A frozen bootstrap drifts high: the numerator is integer-quantized and sits
    /// still for hours while real spending accrues. Measured on a live account
    /// this was a 43% overestimate, so the denominator must track the ledger.
    func testBootstrapDenominatorTracksOngoingSpend() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let scannedAt = t0
        store.setBootstrapForTesting(provider: "codex", result: WeeklyQuotaBootstrapResult(
            usedPercentPoints: 2, dollars: 20, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-3600), resetsAt: t0.addingTimeInterval(604_800),
            scannedAt: scannedAt))
        // Same window, same integer percent, but $10 more has been spent since.
        let ledger = store.ledger(provider: "codex")
        let prices = RunwayPriceTable.makeForTesting()
        for (i, cumulative) in [0.0, 500_000.0].enumerated() {
            let at = scannedAt.addingTimeInterval(Double(i) * 60)
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(logPath: "/s", capturedAt: at, input: 0, cachedInput: 0,
                                            output: cumulative, cacheCreation: 0, modelSlug: "gpt-5.6")
            ], priceTable: prices, now: at)
        }
        store.recordUsedPercentForTesting(provider: "codex", usedPercentPoints: 2,
                                          resetsAt: t0.addingTimeInterval(604_800))

        let now = scannedAt.addingTimeInterval(120)
        let served = store.percentPointsPerDollar(provider: "codex", now: now) ?? 0
        // 500k output tokens of gpt-5.6 at $20/MTok = $10, so the denominator is
        // $30 rather than the scanned $20. Numerator is the quantization midpoint.
        XCTAssertEqual(served, 2.5 / 30.0, accuracy: 0.001)
        XCTAssertLessThan(served, 2.5 / 20.0, "a frozen denominator overestimates the burn")
    }

    /// A ratio from a completed 72pp week is stable to a few percent; one from a
    /// 2pp sliver swings by more than 2x inside a single integer quantum. Trust
    /// the larger numerator, whichever window it came from.
    func testPrefersTheBetterConditionedMeasurement() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let lastWeek = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 72, dollars: 1073, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-604_800), resetsAt: t0, scannedAt: t0)
        let thisWeek = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 2, dollars: 28, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: t0.addingTimeInterval(604_800), scannedAt: t0)
        store.setBestBootstrapForTesting(provider: "claude", result: lastWeek)
        store.setBootstrapForTesting(provider: "claude", result: thisWeek)

        // The 2pp sliver must not displace the 72pp week.
        let served = store.percentPointsPerDollar(provider: "claude", now: t0) ?? 0
        XCTAssertEqual(served, 72.0 / 1073.0, accuracy: 0.002)
    }

    /// Four clean live integer ticks are still only 4pp of evidence. They must
    /// not displace a 33pp historical measurement merely because their median is
    /// available; that was the source of the inflated rate shown in the field.
    func testSmallLiveSpanDoesNotDisplaceWellConditionedBootstrap() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let ledger = store.ledger(provider: "codex")
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        let liveScope = scope(priceRevision: prices.rateRevision(forProvider: "codex"), account: nil)
        var cumulativeOutput = 0.0

        ledger.record(observations: [
            WeeklyQuotaTokenObservation(logPath: "/live", capturedAt: t0, input: 0,
                                        cachedInput: 0, output: 0, cacheCreation: 0,
                                        modelSlug: "gpt-5.6")
        ], priceTable: prices, now: t0)
        store.observeQuota(provider: "codex", remainingPercent: 80, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: liveScope, now: t0)

        for step in 1...4 {
            let at = t0.addingTimeInterval(Double(step) * 10 * 60)
            // $3.33 per point gives a live result near 0.30pp/$, deliberately
            // far enough from the historical 0.214pp/$ to expose selection.
            cumulativeOutput += 166_667
            ledger.record(observations: [
                WeeklyQuotaTokenObservation(logPath: "/live", capturedAt: at, input: 0,
                                            cachedInput: 0, output: cumulativeOutput,
                                            cacheCreation: 0, modelSlug: "gpt-5.6")
            ], priceTable: prices, now: at)
            store.observeQuota(provider: "codex", remainingPercent: 80 - Double(step),
                               hasExactPercent: false, resetAt: reset, observedAt: at,
                               scope: liveScope, now: at)
        }

        let now = t0.addingTimeInterval(40 * 60)
        var bootstrap = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 33, dollars: 156.648, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-604_800), resetsAt: reset, scannedAt: now)
        bootstrap.priceRevision = prices.rateRevision(forProvider: "codex")
        bootstrap.limitShape = liveScope.limitShape
        bootstrap.sourceFamily = liveScope.sourceFamily
        bootstrap.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        store.setBootstrapForTesting(provider: "codex", result: bootstrap)

        XCTAssertEqual(store.percentPointsPerDollar(provider: "codex", now: now) ?? 0,
                       33.5 / 156.648, accuracy: 0.0001)
    }

    func testContainedIntervalContradictionWithholdsBothCandidates() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let prices = RunwayPriceTable.makeForTesting()
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(priceRevision: prices.rateRevision(forProvider: "codex"))

        store.observeQuota(provider: "codex", remainingPercent: 80,
                           hasExactPercent: false, resetAt: reset,
                           observedAt: t0, scope: scoped, now: t0)
        fillLedger(store.ledger(provider: "codex"), from: t0, minutes: 10,
                   outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(600)
        store.observeQuota(provider: "codex", remainingPercent: 79,
                           hasExactPercent: false, resetAt: reset,
                           observedAt: end, scope: scoped, now: end)

        var impossible = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 5, dollars: 10, unpricedVolumeShare: 0,
            windowStart: reset.addingTimeInterval(-604_800),
            resetsAt: reset, scannedAt: end)
        impossible.priceRevision = prices.rateRevision(forProvider: "codex")
        impossible.limitShape = scoped.limitShape
        impossible.sourceFamily = scoped.sourceFamily
        impossible.activityAccountingRevision = WeeklyQuotaBootstrapResult.codexActivityAccountingRevision
        impossible.accountHash = scoped.accountHash
        store.setBootstrapForTesting(provider: "codex", result: impossible)

        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: end),
                     "a $10 full window cannot contain a proven $20 interval")
    }

    /// A weekly reset leaves the new window with nothing to divide by; the plan's
    /// conversion has not changed, so the prior measurement must carry over.
    func testCalibrationSurvivesAWeeklyReset() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.setBestBootstrapForTesting(provider: "claude", result: WeeklyQuotaBootstrapResult(
            usedPercentPoints: 72, dollars: 1073, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-604_800), resetsAt: t0, scannedAt: t0))
        // Fresh window: no current bootstrap at all.
        XCTAssertNotNil(store.percentPointsPerDollar(provider: "claude", now: t0))
        XCTAssertFalse(store.calibrationAbandoned(
            provider: "claude",
            now: t0.addingTimeInterval(WeeklyQuotaCalibrationStore.waitingBudget + 60)))
    }

    /// The reported integer is a floor, so the midpoint is the unbiased estimate.
    func testUsesQuantizationMidpointForTheNumerator() {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.setBootstrapForTesting(provider: "codex", result: WeeklyQuotaBootstrapResult(
            usedPercentPoints: 2, dollars: 20, unpricedVolumeShare: 0,
            windowStart: t0.addingTimeInterval(-3600), resetsAt: t0.addingTimeInterval(604_800),
            scannedAt: t0))
        store.recordUsedPercentForTesting(provider: "codex", usedPercentPoints: 2,
                                          resetsAt: t0.addingTimeInterval(604_800))
        // A bucket strictly after `scannedAt`, carrying no new spend: the
        // denominator stays $20 so this isolates the numerator.
        let ledger = store.ledger(provider: "codex")
        ledger.record(observations: [], priceTable: RunwayPriceTable.makeForTesting(),
                      now: t0.addingTimeInterval(10))
        let served = store.percentPointsPerDollar(provider: "codex", now: t0.addingTimeInterval(30)) ?? 0
        XCTAssertEqual(served, 2.5 / 20.0, accuracy: 0.0001, "reported 2 means [2,3), so use 2.5")
    }

    /// A stored ratio older than the ledger's retention can no longer be freshened
    /// by it, so it must trigger a rescan on age alone. Observed live: a ratio
    /// scanned the previous day was still being served while real spend against
    /// the same integer percent had grown 14%, and the growth trigger could not
    /// fire because the reported percent had not moved.
    func testStaleScanTriggersRescanEvenWithoutGrowth() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkstale-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let resetsAt = t0.addingTimeInterval(604_800)
        let key = "quotaMeter.weeklyBootstrap.codex.unscoped.\(Int(resetsAt.timeIntervalSince1970))"
        suite.set(try JSONEncoder().encode(WeeklyQuotaBootstrapResult(
            usedPercentPoints: 3, dollars: 10.84, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: resetsAt,
            scannedAt: t0.addingTimeInterval(-24 * 3600))), forKey: key)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 3, now: t0, defaults: suite)
        XCTAssertTrue(store.scanWasDispatchedForTesting(provider: "codex"),
                      "a day-old scan must refresh on age, not only on growth")
    }

    /// A scan from before this process started cannot be freshened from one later
    /// heartbeat, even when the gap is shorter than the ordinary poll-gap cap.
    func testFreshScanBeforeLedgerStartIsRescanned() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkfresh-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let resetsAt = t0.addingTimeInterval(604_800)
        let key = "quotaMeter.weeklyBootstrap.codex.unscoped.\(Int(resetsAt.timeIntervalSince1970))"
        suite.set(try JSONEncoder().encode(WeeklyQuotaBootstrapResult(
            usedPercentPoints: 3, dollars: 10.84, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: resetsAt,
            scannedAt: t0.addingTimeInterval(-600),
            activityAccountingRevision: WeeklyQuotaBootstrapResult.codexActivityAccountingRevision)), forKey: key)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        // This is the first in-memory heartbeat. It cannot prove the preceding ten
        // minutes were observed, because the ledger did not exist then.
        store.ledger(provider: "codex").record(
            observations: [], priceTable: RunwayPriceTable.makeForTesting(), now: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 3, now: t0, defaults: suite)
        XCTAssertTrue(store.scanWasDispatchedForTesting(provider: "codex"),
                      "a pre-launch denominator must be rescanned, not silently freshened")
    }

    /// Promotion must happen on RESTORE as well as after a scan: a launch that
    /// restores from cache never scans, and without promotion the carry-over slot
    /// stays empty until one happens to run.
    func testRestoredBootstrapPopulatesTheCarryOverSlot() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkpromo-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let resetsAt = t0.addingTimeInterval(604_800)
        let anchorKey = "quotaMeter.weeklyBootstrap.codex.unscoped.\(Int(resetsAt.timeIntervalSince1970))"
        suite.set(try JSONEncoder().encode(WeeklyQuotaBootstrapResult(
            usedPercentPoints: 40, dollars: 500, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: resetsAt, scannedAt: t0,
            activityAccountingRevision: WeeklyQuotaBootstrapResult.codexActivityAccountingRevision)), forKey: anchorKey)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 40, now: t0, defaults: suite)
        XCTAssertNotNil(suite.data(forKey: "quotaMeter.weeklyBootstrapBest.codex.unscoped"),
                        "a restored bootstrap must populate the cross-reset carry-over")
    }

    /// Claude exposes no durable account identity, so an unscoped carry-over must
    /// not survive a restart and silently become another account's conversion.
    func testUnscopedClaudeBestCalibrationDoesNotSurviveRestart() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkbest-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let oldWindowReset = t0
        let newWindowReset = t0.addingTimeInterval(604_800)

        // Simulate the legacy unscoped best record left by an earlier account.
        suite.set(try JSONEncoder().encode(WeeklyQuotaBootstrapResult(
            usedPercentPoints: 72, dollars: 1073, unpricedVolumeShare: 0,
            windowStart: oldWindowReset.addingTimeInterval(-604_800), resetsAt: oldWindowReset,
            scannedAt: oldWindowReset)), forKey: "quotaMeter.weeklyBootstrapBest.claude.unscoped")

        // Session 2: fresh process, brand-new window, nothing consumed yet.
        let second = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: newWindowReset)
        second.ensureBootstrap(provider: "claude",
                               root: URL(fileURLWithPath: "/nonexistent"),
                               resetsAt: newWindowReset,
                               windowMinutes: 10080,
                               usedPercentPoints: 0,
                               now: newWindowReset,
                               defaults: suite)
        XCTAssertNil(second.percentPointsPerDollar(provider: "claude", now: newWindowReset),
                     "an unscoped persisted ratio cannot identify the current Claude account")
    }

    /// Two private stores must not see each other's state — the property that
    /// makes `makeForTesting()` safe to use without any reset dance.
    func testPrivateStoresAreIsolated() {
        let a = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let b = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        a.setBootstrapForTesting(provider: "codex", result: WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: t0.addingTimeInterval(604_800), scannedAt: t0))
        XCTAssertNotNil(a.percentPointsPerDollar(provider: "codex", now: t0))
        XCTAssertNil(b.percentPointsPerDollar(provider: "codex", now: t0))
    }

    /// Persistence must round-trip through an injected defaults suite, never the
    /// app's real domain.
    func testBootstrapPersistsAndRestoresWithoutRescanning() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkcal-test-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let resetsAt = t0.addingTimeInterval(604_800)
        let accountHash = try XCTUnwrap(scope().accountHash)
        let stored = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: resetsAt, scannedAt: t0,
            activityAccountingRevision: WeeklyQuotaBootstrapResult.codexActivityAccountingRevision,
            accountHash: accountHash)
        let key = "quotaMeter.weeklyBootstrap.codex.\(accountHash).\(Int(resetsAt.timeIntervalSince1970))"
        suite.set(try JSONEncoder().encode(stored), forKey: key)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        // A sub-second difference in the reset instant must still match: the
        // provider reports it with a varying fractional part, and an exact Double
        // compare made every launch rescan hundreds of megabytes.
        store.ensureBootstrap(provider: "codex",
                              root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt.addingTimeInterval(0.24),
                              windowMinutes: 10080,
                              usedPercentPoints: 20,
                              accountHash: accountHash,
                              now: t0,
                              defaults: suite)
        // 20.5/100, not 20/100: the reported integer is a floor, so the served
        // ratio takes the quantization midpoint on every path.
        XCTAssertEqual(store.percentPointsPerDollar(provider: "codex", now: t0) ?? 0,
                       20.5 / 100, accuracy: 0.0001)
    }

    func testLegacyCodexBootstrapIsRejectedAfterAccountingRevision() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "wkcal-legacy-\(UUID().uuidString)"))
        defer { suite.removePersistentDomain(forName: suite.description) }
        let resetsAt = t0.addingTimeInterval(604_800)
        let legacy = WeeklyQuotaBootstrapResult(
            usedPercentPoints: 20, dollars: 100, unpricedVolumeShare: 0,
            windowStart: t0, resetsAt: resetsAt, scannedAt: t0)
        let key = "quotaMeter.weeklyBootstrap.codex.unscoped.\(Int(resetsAt.timeIntervalSince1970))"
        suite.set(try JSONEncoder().encode(legacy), forKey: key)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 20, now: t0, defaults: suite)
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0))
    }

    func testCalibrationExpiresAfterSevenDays() {
        var tracker = WeeklyQuotaCalibrationTracker()
        let ledger = WeeklyQuotaActivityLedger()
        let reset = t0.addingTimeInterval(4 * 24 * 3600)
        tracker.update(remainingPercent: 80, hasExactPercent: false, resetAt: reset,
                       observedAt: t0, scope: scope(), ledger: ledger, now: t0)
        fillLedger(ledger, from: t0, minutes: 10, outputTokensPerMinute: 100_000)
        let end = t0.addingTimeInterval(10 * 60)
        tracker.update(remainingPercent: 79, hasExactPercent: false, resetAt: reset,
                       observedAt: end, scope: scope(), ledger: ledger, now: end)
        XCTAssertNotNil(tracker.percentPointsPerDollar(now: end))
        XCTAssertNil(tracker.percentPointsPerDollar(now: end.addingTimeInterval(8 * 24 * 3600)))
    }

    func testAccountQuotaSnapshotsPersistOnlyWhenScopedAndOnlyOnMaterialChange() throws {
        let suiteName = "wk-snapshot-test-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(account: "account-a")

        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0, defaults: suite)
        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: t0.addingTimeInterval(5),
                           scope: scoped, now: t0.addingTimeInterval(5), defaults: suite)
        store.observeQuota(provider: "codex", remainingPercent: 89, hasExactPercent: false,
                           resetAt: reset, observedAt: t0.addingTimeInterval(10),
                           scope: scoped, now: t0.addingTimeInterval(10), defaults: suite)

        let snapshots = store.snapshotsForTesting(provider: "codex")
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.last?.usedPercent, 11)
        XCTAssertEqual(snapshots.last?.precision, .wholePercentagePoint)
        XCTAssertTrue(suite.dictionaryRepresentation().keys.contains { $0.hasPrefix("quotaMeter.weeklyQuotaSnapshots.codex.") })

        let unscoped = WeeklyQuotaCalibrationScope(provider: "claude", accountHash: nil,
                                                   sourceFamily: "oauth", limitShape: "weekly",
                                                   priceRevision: scoped.priceRevision)
        store.observeQuota(provider: "claude", remainingPercent: 80, hasExactPercent: true,
                           resetAt: reset, observedAt: t0, scope: unscoped, now: t0, defaults: suite)
        XCTAssertEqual(store.snapshotsForTesting(provider: "claude").count, 1)
        XCTAssertFalse(suite.dictionaryRepresentation().keys.contains { $0.hasPrefix("quotaMeter.weeklyQuotaSnapshots.claude.") })
    }

    func testAccountQuotaSnapshotsDoNotCrossAccountSwitch() throws {
        let suiteName = "wk-snapshot-switch-test-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let reset = t0.addingTimeInterval(604_800)
        let accountA = scope(account: "account-a")
        let accountB = scope(account: "account-b")

        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: accountA, now: t0, defaults: suite)
        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: t0.addingTimeInterval(5),
                           scope: accountB, now: t0.addingTimeInterval(5), defaults: suite)

        let snapshots = store.snapshotsForTesting(provider: "codex")
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.accountHash, accountB.accountHash)
    }

    func testQuotaSnapshotRefreshesTimestampAndPrecisionWithoutPollBloat() throws {
        let suiteName = "wk-snapshot-freshness-test-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        let reset = t0.addingTimeInterval(604_800)
        let scoped = scope(account: "account-a")

        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: t0, scope: scoped, now: t0, defaults: suite)
        let later = t0.addingTimeInterval(5)
        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: false,
                           resetAt: reset, observedAt: later, scope: scoped, now: later, defaults: suite)
        XCTAssertEqual(store.snapshotsForTesting(provider: "codex").count, 1)
        XCTAssertEqual(store.snapshotsForTesting(provider: "codex").last?.observedAt, later)

        let exact = later.addingTimeInterval(5)
        store.observeQuota(provider: "codex", remainingPercent: 90, hasExactPercent: true,
                           resetAt: reset, observedAt: exact, scope: scoped, now: exact, defaults: suite)
        let snapshots = store.snapshotsForTesting(provider: "codex")
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.last?.precision, .exact)
        XCTAssertEqual(snapshots.last?.observedAt, exact)

        store.observeQuota(provider: "codex", remainingPercent: 88, hasExactPercent: true,
                           resetAt: reset, observedAt: t0,
                           scope: scoped, now: exact, defaults: suite)
        XCTAssertEqual(store.snapshotsForTesting(provider: "codex").last?.remainingPercent, 90,
                       "an out-of-order poll must not replace the latest snapshot")
    }

    /// The revision formula changed with provider scoping. A calibration persisted
    /// under the old global revision is intentionally not restored (one-time
    /// reset); one persisted under the provider revision survives a relaunch.
    func testProviderRevisionResetsLegacyCalibrationOnceThenSurvivesRelaunch() throws {
        let prices = RunwayPriceTable.makeForTesting()
        // Deliberately the legacy global formula: this is what an older build stamped.
        let legacyRevision = prices.revision
        let providerRevision = prices.rateRevision(forProvider: "codex")
        XCTAssertNotEqual(legacyRevision, providerRevision)
        let end = t0.addingTimeInterval(10 * 60)

        // Launch N (old build): persisted under the global revision.
        let legacy = try persistedCalibration(scope: scope(priceRevision: legacyRevision),
                                              hasExactPercent: false, model: "gpt-5.6")
        // Launch N+1 (new build): a fresh tracker restores under the provider revision.
        var upgraded = WeeklyQuotaCalibrationTracker()
        upgraded.restore(from: legacy.data, scope: scope(priceRevision: providerRevision), now: end)
        XCTAssertNil(upgraded.percentPointsPerDollar(now: end), "one-time reset")

        // The new build persists under the provider revision; launch N+2 keeps it.
        let current = try persistedCalibration(scope: scope(priceRevision: providerRevision),
                                               hasExactPercent: false, model: "gpt-5.6")
        var relaunched = WeeklyQuotaCalibrationTracker()
        relaunched.restore(from: current.data,
                           scope: scope(priceRevision: RunwayPriceTable.makeForTesting()
                                            .rateRevision(forProvider: "codex")),
                           now: end)
        XCTAssertEqual(try XCTUnwrap(relaunched.percentPointsPerDollar(now: end)),
                       current.ratio, accuracy: 0.000_001)
    }
}

/// The `Wk` display contract. These are the rules that keep the row honest: an
/// estimate with no calibration must not look like a measured zero, and an
/// integer format must not round a real burn down to "0%/h".
final class WeeklyQuotaDisplayTests: XCTestCase {

    private func weekly(_ v: Double, _ c: RunwayAttributionConfidence = .mixed) -> String {
        RunwayRateTextTestHook.text(v, unit: .weeklyPercentPerHour, confidence: c)
    }

    /// Acceptance test 2: waiting is never "0%/h". (The cell renders a clock; this
    /// string is the accessibility fallback.)
    func testWaitingIsNotAMeasuredZero() {
        XCTAssertEqual(weekly(0, .waiting), "measuring")
        XCTAssertNotEqual(weekly(0, .waiting), "0%/h")
    }

    /// Acceptance test 16: below the floor it reads "quiet", never a rounded-down
    /// "0%/h" — a real burn must never be displayed as a measured zero.
    func testSubThresholdRatesReadFlatNotZero() {
        for value in [0.0, 0.01, 0.049] {
            XCTAssertEqual(weekly(value), "quiet", "\(value) must not render as a number")
        }
        XCTAssertEqual(weekly(0.05), "0.1%/h")
        XCTAssertEqual(weekly(-2.2), "quiet", "negative burn must never render as a rate")
        XCTAssertNotEqual(weekly(0.05), "0.0%/h")
    }

    /// One decimal below 10, integer at and above. Weekly rates cluster at 0-3%/h,
    /// so integer-only formatting made every session read "quiet" or "1%/h" and the
    /// column stopped ranking anything.
    func testNumericFormatKeepsResolutionAtWeeklyScale() {
        XCTAssertEqual(weekly(0.8), "0.8%/h")
        XCTAssertEqual(weekly(1.4), "1.4%/h")
        XCTAssertEqual(weekly(3.2), "3.2%/h")
        XCTAssertEqual(weekly(9.9), "9.9%/h")
        // No decimals once the number is big enough not to need them.
        XCTAssertEqual(weekly(10), "10%/h")
        XCTAssertEqual(weekly(12.4), "12%/h")
        XCTAssertEqual(weekly(100), "100%/h")
        // The tilde marks this as an extrapolated estimate; /h keeps it distinct
        // from the "Wk: 89%" remaining figure above it.
        XCTAssertFalse(weekly(1.4).hasPrefix("~"))
        XCTAssertFalse(weekly(1.4).hasPrefix("≈"))
        XCTAssertTrue(weekly(1.4).hasSuffix("%/h"))
    }

    /// Acceptance test 17: a contaminated calibration reads "n/a", not digit soup.
    func testUnestimableAndAbsurdRatesReadNA() {
        XCTAssertEqual(weekly(0, .unsupported), "n/a")
        XCTAssertEqual(weekly(5000), "n/a")
    }

    func testIdleAndCloudUnchanged() {
        XCTAssertEqual(weekly(0, .idle), "idle")
        XCTAssertEqual(weekly(42, .cloud), "Cloud")
    }

    /// Acceptance test 14: the other three units are untouched.
    func testOtherUnitsUnchanged() {
        XCTAssertEqual(RunwayRateTextTestHook.text(137, unit: .quotaMinutesPerHour), "137m/h")
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .quotaMinutesPerHour, confidence: .waiting), "0m/h")
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .tokensPerHour, confidence: .waiting), "0 tk/h")
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .dollarsPerHour, confidence: .waiting), "$0/h")
    }
}

/// Weekly rates use wall-clock consumption over a bounded five-minute window.
/// A short completed turn therefore decays instead of being extrapolated at its
/// peak for another 150 seconds.
final class WeeklyRunwaySmoothingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 5_000_000)
    private let identity = RunwaySessionIdentity(
        id: "s1", displayName: "S1", isGoal: false, logPaths: ["/s1"])

    func testCodexWaitsOneMinuteThenDecaysBurstAcrossFiveMinutes() {
        let samples = [
            CodexRunwayTokenActivitySample(logPath: "/s1", capturedAt: t0,
                                           totalTokens: 0, modelSlug: "gpt-5.6-sol"),
            CodexRunwayTokenActivitySample(logPath: "/s1", capturedAt: t0.addingTimeInterval(10),
                                           totalTokens: 600, output: 600,
                                           modelSlug: "gpt-5.6-sol")
        ]
        XCTAssertNil(CodexRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: samples, now: t0.addingTimeInterval(10)))
        XCTAssertEqual(CodexRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: samples, now: t0.addingTimeInterval(60))?.tokensPerSecond ?? 0,
                       9.259_259, accuracy: 0.0001)
        XCTAssertEqual(CodexRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: samples, now: t0.addingTimeInterval(300))?.tokensPerSecond ?? 0,
                       0.133_333, accuracy: 0.0001)
        XCTAssertNil(CodexRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: samples, now: t0.addingTimeInterval(301)))
    }

    func testClaudeWaitsOneMinuteThenDecaysBurstAcrossFiveMinutes() {
        let sample = ClaudeRunwayTokenActivitySample(
            logPath: "/s1", capturedAt: t0.addingTimeInterval(10), tokens: 600,
            turnStartedAt: t0, output: 600, modelSlug: "claude-sonnet-5")
        XCTAssertNil(ClaudeRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: [sample], now: t0.addingTimeInterval(10)))
        XCTAssertEqual(ClaudeRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: [sample], now: t0.addingTimeInterval(60))?.tokensPerSecond ?? 0,
                       9.259_259, accuracy: 0.0001)
        XCTAssertEqual(ClaudeRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: [sample], now: t0.addingTimeInterval(300))?.tokensPerSecond ?? 0,
                       0.133_333, accuracy: 0.0001)
        XCTAssertNil(ClaudeRunwayTokenActivityParser.weeklyActivity(
            identity: identity, samples: [sample], now: t0.addingTimeInterval(311)))
    }
}

/// "quiet" replaced "flat" in every unit: a live session spending nothing right
/// now, distinct from "—" (finished) and the measuring clock (no calibration).
final class RunwayQuietLabelTests: XCTestCase {
    func testAllUnitsUseQuietForALiveSessionSpendingNothing() {
        XCTAssertEqual(RunwayRateTextTestHook.text(0.2, unit: .quotaMinutesPerHour), "quiet")
        XCTAssertEqual(RunwayRateTextTestHook.text(0.5, unit: .tokensPerHour), "quiet")
        XCTAssertEqual(RunwayRateTextTestHook.text(0.001, unit: .dollarsPerHour), "quiet")
        XCTAssertEqual(RunwayRateTextTestHook.text(0.01, unit: .weeklyPercentPerHour), "quiet")
    }

    /// The word must not leak into the states that mean something else.
    func testQuietDoesNotDisplaceTheOtherStates() {
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .weeklyPercentPerHour, confidence: .idle), "idle")
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .weeklyPercentPerHour, confidence: .unsupported), "n/a")
        XCTAssertEqual(RunwayRateTextTestHook.text(0, unit: .weeklyPercentPerHour, confidence: .waiting), "measuring")
        XCTAssertEqual(RunwayRateTextTestHook.text(9, unit: .quotaMinutesPerHour), "9m/h")
    }
}

/// A brand-new session's first turn is cache-heavy and can be measured over as
/// little as 2 seconds, producing a rate an order of magnitude too high. At the
/// weekly unit that surfaces as an absurd headline number that "fixes itself"
/// moments later.
final class ProvisionalRateClampTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 5_000_000)

    private func identity(_ id: String, path: String) -> RunwaySessionIdentity {
        .init(id: id, displayName: id, isGoal: false, logPaths: [path])
    }

    private func write(_ lines: [String], to url: URL) throws {
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func usage(at: Date, input: Int, cacheRead: Int, output: Int, id: String) -> String {
        """
        {"timestamp":"\(ISO8601DateFormatter().string(from: at))","message":{"id":"\(id)","model":"claude-opus-5","usage":{"input_tokens":\(input),"cache_read_input_tokens":\(cacheRead),"cache_creation_input_tokens":0,"output_tokens":\(output)}}}
        """
    }

    /// With nothing measured anywhere, an unverified spike must be withheld
    /// rather than published as a headline rate.
    func testProvisionalOnlySessionIsWithheldWhenNothingIsMeasured() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("new.jsonl")
        let now = Date()
        // One cache-heavy turn, two seconds long.
        try write([usage(at: now.addingTimeInterval(-4), input: 1, cacheRead: 0, output: 0, id: "m0"),
                   usage(at: now.addingTimeInterval(-2), input: 2, cacheRead: 100_000, output: 500, id: "m1")],
                  to: path)
        ClaudeRunwayTokenActivityParser.resetSampleCacheForTesting()
        let clamped = ClaudeRunwayTokenActivityParser.activitiesClampingProvisional(
            identities: [identity("new", path: path.path)], now: now)
        XCTAssertTrue(clamped.isEmpty, "an unverified first-turn spike must not be published")
    }

    /// The unclamped path is what produced the absurd number, so pin the contrast.
    func testUnclampedPathStillReportsTheSpike() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prov2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("new.jsonl")
        let now = Date()
        try write([usage(at: now.addingTimeInterval(-4), input: 1, cacheRead: 0, output: 0, id: "n0"),
                   usage(at: now.addingTimeInterval(-2), input: 2, cacheRead: 100_000, output: 500, id: "n1")],
                  to: path)
        ClaudeRunwayTokenActivityParser.resetSampleCacheForTesting()
        let raw = ClaudeRunwayTokenActivityParser.activity(
            identity: identity("new", path: path.path), now: now)
        // Thousands of tokens/second — the rate the weekly row used to publish.
        XCTAssertGreaterThan(raw?.tokensPerSecond ?? 0, 1_000)
    }
}

/// The bar and the label must agree. `fillFraction` floors at 12% so a tiny rate
/// stays visible; that floor must not apply to a zero rate, or a "quiet" row
/// draws a pulsing sliver that says the opposite of its own text.
final class RunwayLoadBarAgreementTests: XCTestCase {
    func testZeroRateProducesNoFillRegardlessOfConfidence() {
        for confidence in [RunwayAttributionConfidence.direct, .mixed, .waiting, .idle, .unsupported] {
            XCTAssertFalse(RunwayLoadBarFill.shouldFill(displayRate: 0, maxDisplayRate: 10,
                                                          confidence: confidence),
                           "\(confidence) at rate 0 must leave an empty track")
        }
    }

    func testATinyButRealRateStillFills() {
        XCTAssertTrue(RunwayLoadBarFill.shouldFill(displayRate: 0.2, maxDisplayRate: 100,
                                                     confidence: .direct))
    }
}

/// The first-turn spike is unit-agnostic: it comes from the parser, so every
/// presentation that reads `activities` inherits it.
extension ProvisionalRateClampTests {
    func testClampAppliesToTokenAndDollarUnitsToo() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prov3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()

        // One established session with a real two-sample burst.
        let steady = dir.appendingPathComponent("steady.jsonl")
        try [usage(at: now.addingTimeInterval(-40), input: 100, cacheRead: 1_000, output: 200, id: "s0"),
             usage(at: now.addingTimeInterval(-20), input: 100, cacheRead: 1_000, output: 200, id: "s1"),
             usage(at: now.addingTimeInterval(-5),  input: 100, cacheRead: 1_000, output: 200, id: "s2")]
            .joined(separator: "\n").write(to: steady, atomically: true, encoding: .utf8)

        // One brand-new session whose single cache-heavy turn spans 2 seconds.
        let fresh = dir.appendingPathComponent("fresh.jsonl")
        try [usage(at: now.addingTimeInterval(-4), input: 1, cacheRead: 0, output: 0, id: "f0"),
             usage(at: now.addingTimeInterval(-2), input: 2, cacheRead: 400_000, output: 900, id: "f1")]
            .joined(separator: "\n").write(to: fresh, atomically: true, encoding: .utf8)

        ClaudeRunwayTokenActivityParser.resetSampleCacheForTesting()
        let ids = [identity("steady", path: steady.path), identity("fresh", path: fresh.path)]
        let clamped = ClaudeRunwayTokenActivityParser.activitiesClampingProvisional(
            identities: ids, now: now)
        let steadyRate = clamped.first { $0.identity.id == "steady" }?.tokensPerSecond ?? 0
        let freshRate = clamped.first { $0.identity.id == "fresh" }?.tokensPerSecond ?? 0
        XCTAssertGreaterThan(steadyRate, 0)
        XCTAssertLessThanOrEqual(freshRate, steadyRate,
            "an unverified first turn must not out-rank the busiest measured session")

        // Pricing must describe the same (clamped) token volume, or $ disagrees
        // with tk/h for the very row the clamp was meant to tame.
        if let freshActivity = clamped.first(where: { $0.identity.id == "fresh" }) {
            let priced = CodexRunwayCalculator.dollarsPerHour(
                for: freshActivity, prices: RunwayPriceTable.makeForTesting().snapshot(), source: .claude)
            XCTAssertNotNil(priced)
            XCTAssertLessThan(priced ?? .infinity, 10_000)
        }
    }
}

/// The bootstrap cache is the app's memory of what a percentage point costs.
/// Every test here pins a way that memory was observed to go wrong on a live
/// account: a good measurement left unread, a failed scan retiring its own retry,
/// or two different weeks' terms combined into one ratio.
final class WeeklyQuotaBootstrapCacheTests: XCTestCase {

    private final class ScanEntryCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.lock(); defer { lock.unlock() }
            value += 1
        }

        func hasReached(_ expected: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return value >= expected
        }
    }

    // These fixtures use the GPT-5.6 Sol promotional output rate of $20/MTok.
    private let t0 = Date(timeIntervalSince1970: 1_789_473_600) // 2026-09-15 12:00 UTC
    private let codexAccountID = "account-a"
    private var codexAccountHash: String {
        WeeklyQuotaCalibrationScope.hashAccount(codexAccountID)!
    }
    private var root: URL!
    private var suite: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wkcache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "wkcache-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        suite.removePersistentDomain(forName: suiteName)
    }

    private func key(_ provider: String, _ scope: String, _ resetsAt: Date) -> String {
        "quotaMeter.weeklyBootstrap.\(provider).\(scope).\(Int(resetsAt.timeIntervalSince1970))"
    }

    private func store(_ result: WeeklyQuotaBootstrapResult, at key: String) throws {
        suite.set(try JSONEncoder().encode(result), forKey: key)
    }

    private func result(used: Double, dollars: Double, resetsAt: Date,
                        scannedAt: Date, accountHash: String? = nil) -> WeeklyQuotaBootstrapResult {
        WeeklyQuotaBootstrapResult(
            usedPercentPoints: used, dollars: dollars, unpricedVolumeShare: 0,
            windowStart: resetsAt.addingTimeInterval(-604_800), resetsAt: resetsAt,
            scannedAt: scannedAt,
            activityAccountingRevision: WeeklyQuotaBootstrapResult.codexActivityAccountingRevision,
            accountHash: accountHash)
    }

    /// Writes a Codex transcript whose turns all carry `resetsAt` as their weekly
    /// anchor, so a scan of this root produces a real, priced measurement.
    private func writeTranscript(outputTokens: Int, resetsAt: Date, at: Date,
                                 model: String = "gpt-5.6", name: String = "s.jsonl") throws {
        let iso = ISO8601DateFormatter().string(from: at)
        let lines = [
            "{\"timestamp\":\"\(iso)\",\"type\":\"session_meta\",\"payload\":{\"account_id\":\"\(codexAccountID)\"}}",
            "{\"timestamp\":\"\(iso)\",\"type\":\"turn_context\",\"payload\":{\"model\":\"\(model)\"}}",
            "{\"timestamp\":\"\(iso)\",\"type\":\"token_count\",\"payload\":{\"info\":{\"total_token_usage\":"
            + "{\"input_tokens\":0,\"cached_input_tokens\":0,\"cache_write_input_tokens\":0,"
            + "\"output_tokens\":\(outputTokens),\"total_tokens\":\(outputTokens)},\"last_token_usage\":"
            + "{\"input_tokens\":0,\"cached_input_tokens\":0,\"cache_write_input_tokens\":0,"
            + "\"output_tokens\":\(outputTokens),\"total_tokens\":\(outputTokens)}},"
            + "\"rate_limits\":{\"primary\":{\"used_percent\":6.0,\"window_minutes\":10080,"
            + "\"resets_at\":\(resetsAt.timeIntervalSince1970)},\"secondary\":null}}}"
        ]
        try lines.joined(separator: "\n").write(
            to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func waitForScan(_ store: WeeklyQuotaCalibrationStore, provider: String) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if store.scanSucceededForTesting(provider: provider)
                || store.scanIsCoolingDownForTesting(provider: provider) { return }
            usleep(20_000)
        }
    }

    private func waitForScanToFinish(_ store: WeeklyQuotaCalibrationStore, provider: String) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && store.scanIsInFlightForTesting(provider: provider) {
            usleep(20_000)
        }
    }

    private func waitForScanEntry(_ counter: ScanEntryCounter, count: Int = 1) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if counter.hasReached(count) { return true }
            usleep(20_000)
        }
        return counter.hasReached(count)
    }

    // MARK: - Carry-over slot

    /// A scoped provider should migrate the best completed window into carry-over.
    ///
    /// Restore only ever consulted two keys — the carry-over slot and the CURRENT
    /// anchor's cache — so a completed window's measurement sat on disk unread.
    /// On the first launch after the slot was introduced it was seeded from the
    /// fresh window's sliver, and the `<=` promotion guard then locked it there.
    /// Live values: a completed week at 77pp/$1239.83 was ignored in favour of
    /// 7pp/$142.71.
    func testMigratesAScopedCompletedWindowIntoTheCarryOverSlot() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        try store(result(used: 77, dollars: 1239.83, resetsAt: previous,
                         scannedAt: previous.addingTimeInterval(-3600),
                         accountHash: codexAccountHash),
                  at: key("codex", codexAccountHash, previous))
        try store(result(used: 7, dollars: 142.71, resetsAt: current, scannedAt: current,
                         accountHash: codexAccountHash),
                  at: key("codex", codexAccountHash, current))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: current,
                              windowMinutes: 10080, usedPercentPoints: 7,
                              accountHash: codexAccountHash,
                              now: current, defaults: suite)

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "codex", now: current))
        XCTAssertEqual(served, 77.0 / 1239.83, accuracy: 0.0005,
                       "the completed week is the better-conditioned measurement")
        XCTAssertGreaterThan(served, 7.0 / 142.71,
                             "serving the 7pp sliver understates every session's %/h")
    }

    /// Migration must not let an older, worse-conditioned window displace a good
    /// carry-over that is already in the slot.
    func testMigrationKeepsTheLargerNumerator() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        try store(result(used: 4, dollars: 60, resetsAt: previous, scannedAt: previous),
                  at: key("codex", codexAccountHash, previous))
        let bestKey = "quotaMeter.weeklyBootstrapBest.codex.\(codexAccountHash)"
        try store(result(used: 70, dollars: 1000, resetsAt: previous, scannedAt: previous,
                         accountHash: codexAccountHash),
                  at: bestKey)

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: current,
                              windowMinutes: 10080, usedPercentPoints: 0,
                              accountHash: codexAccountHash,
                              now: current, defaults: suite)

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "codex", now: current))
        XCTAssertEqual(served, 70.0 / 1000.0, accuracy: 0.0005)
    }

    func testUnscopedClaudeScanStaysInMemoryAndLeavesDefaultsEmpty() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let completed = result(used: 20, dollars: 100, resetsAt: resetsAt, scannedAt: t0)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, _, _, _, _, _, _, _, _ in completed })

        store.ensureBootstrap(provider: "claude", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 20,
                              sourceFamily: "oauth", now: t0, defaults: suite)
        waitForScanToFinish(store, provider: "claude")

        XCTAssertNotNil(store.percentPointsPerDollar(provider: "claude", now: t0),
                        "the current process may use its own scan")
        XCTAssertNil(suite.data(forKey: key("claude", "unscoped", resetsAt)))
        XCTAssertNil(suite.data(forKey: "quotaMeter.weeklyBootstrapBest.claude.unscoped"))

        let relaunched = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        relaunched.ensureBootstrap(provider: "claude",
                                   root: URL(fileURLWithPath: "/nonexistent"),
                                   resetsAt: resetsAt, windowMinutes: 10080,
                                   usedPercentPoints: 20, sourceFamily: "oauth",
                                   now: t0, defaults: suite)
        XCTAssertNil(relaunched.percentPointsPerDollar(provider: "claude", now: t0))
    }

    func testUnscopedClaudeBootstrapDoesNotCarryAcrossWindowInMemory() {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        let entries = ScanEntryCounter()
        let release = DispatchSemaphore(value: 0)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: current,
            scanRunner: { _, _, _, _, _, _, _, _, _ in
                entries.increment()
                release.wait()
                return nil
            })
        store.setBootstrapForTesting(
            provider: "claude",
            result: result(used: 70, dollars: 1000, resetsAt: previous,
                           scannedAt: previous))

        store.ensureBootstrap(provider: "claude", root: root, resetsAt: current,
                              windowMinutes: 10080, usedPercentPoints: 1,
                              sourceFamily: "oauth", now: current, defaults: suite)
        XCTAssertTrue(waitForScanEntry(entries))
        XCTAssertNil(store.percentPointsPerDollar(provider: "claude", now: current),
                     "a new unscoped window must wait for its own scan")
        release.signal()
        waitForScanToFinish(store, provider: "claude")
    }

    // MARK: - Freshening across a reset

    /// Freshening extends a stored denominator with ledger spend and pairs it with
    /// the CURRENT reported percent. When the stored measurement was carried over
    /// from a previous week, those two terms describe different windows: a carried
    /// 77pp/$1239.83 beside a fresh week reporting 1pp would serve 1.5/1239.83 —
    /// roughly fifty times too low. The carried ratio must be served intact.
    func testFresheningIsRejectedAcrossAWindowBoundary() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.setBestBootstrapForTesting(
            provider: "claude",
            result: result(used: 77, dollars: 1239.83, resetsAt: previous,
                           scannedAt: current.addingTimeInterval(-1800)))
        // Fresh window, 1pp consumed, and a ledger that could otherwise freshen.
        store.recordUsedPercentForTesting(provider: "claude", usedPercentPoints: 1,
                                          resetsAt: current)
        store.ledger(provider: "claude").record(
            observations: [], priceTable: RunwayPriceTable.makeForTesting(),
            now: current.addingTimeInterval(-60))

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "claude", now: current))
        XCTAssertEqual(served, 77.0 / 1239.83, accuracy: 0.0005,
                       "a carried measurement must not borrow the new window's numerator")
    }

    // MARK: - Failed scans stay retryable

    func testClaudeBootstrapReusesCompletedScanAcrossResetJitter() {
        let anchor = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, _, resetsAt, _, used, _, now, _, _ in
                WeeklyQuotaBootstrapResult(
                    usedPercentPoints: used, dollars: 100, unpricedVolumeShare: 0,
                    windowStart: resetsAt.addingTimeInterval(-604_800),
                    resetsAt: resetsAt, scannedAt: now)
            })

        store.ensureBootstrap(provider: "claude", root: root, resetsAt: anchor.addingTimeInterval(-0.25),
                              windowMinutes: 10080, usedPercentPoints: 7, sourceFamily: "oauth",
                              now: t0, defaults: suite)
        waitForScanToFinish(store, provider: "claude")
        XCTAssertTrue(store.scanSucceededForTesting(provider: "claude"))

        store.ensureBootstrap(provider: "claude", root: root, resetsAt: anchor.addingTimeInterval(0.25),
                              windowMinutes: 10080, usedPercentPoints: 7, sourceFamily: "oauth",
                              now: t0.addingTimeInterval(60), defaults: suite)
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "claude"), 1)

        store.ensureBootstrap(provider: "claude", root: root, resetsAt: anchor.addingTimeInterval(0.25),
                              windowMinutes: 10080, usedPercentPoints: 10, sourceFamily: "oauth",
                              now: t0.addingTimeInterval(120), defaults: suite)
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "claude"), 2)
        waitForScanToFinish(store, provider: "claude")
    }

    /// A scan that fails must not retire its own retry. Marking the anchor on
    /// dispatch rather than on success meant one unreadable root permanently
    /// pinned the stale ratio the rescan existed to replace.
    func testAFailedScanRemainsRetryable() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        try store(result(used: 3, dollars: 10.84, resetsAt: resetsAt,
                         scannedAt: t0.addingTimeInterval(-24 * 3600)),
                  at: key("codex", "unscoped", resetsAt))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 3, now: t0, defaults: suite)
        waitForScan(store, provider: "codex")

        XCTAssertTrue(store.scanWasDispatchedForTesting(provider: "codex"))
        XCTAssertFalse(store.scanSucceededForTesting(provider: "codex"),
                       "an unreadable root cannot have produced a measurement")
        XCTAssertTrue(store.scanIsCoolingDownForTesting(provider: "codex", now: t0),
                      "failure must back off rather than retire the anchor")

        // Once the backoff elapses the same bucket must be scannable again. Assert
        // a SECOND dispatch, not merely that one ever happened: a provider-level
        // flag is already true from the first attempt, so it cannot fail.
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 1)
        store.clearScanCooldownForTesting(provider: "codex")
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 3, now: t0, defaults: suite)
        waitForScan(store, provider: "codex")
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 2,
                       "a burnt retry leaves the stale ratio in place for the whole window")
    }

    /// A scan walking hundreds of megabytes can outlive the account it was started
    /// for. The state dictionaries are keyed by provider, so nothing else stops the
    /// old account's result from landing in the new account's calibration.
    func testAScanCompletingAfterAnAccountSwitchIsDiscarded() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let now = t0.addingTimeInterval(7200)
        let entries = ScanEntryCounter()
        let release = DispatchSemaphore(value: 0)
        let completed = result(used: 6, dollars: 20, resetsAt: resetsAt, scannedAt: now)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, _, _, _, _, _, _, _, _ in
                entries.increment()
                release.wait()
                return completed
            })
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 6,
                              accountHash: "acct-a", now: now, defaults: suite)
        XCTAssertTrue(waitForScanEntry(entries))
        // The injected scanner cannot complete until after account B is active.
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 1, accountHash: "acct-b",
                              now: now, defaults: suite)
        release.signal()
        waitForScanToFinish(store, provider: "codex")

        XCTAssertNil(store.bootstrap(provider: "codex"),
                     "account A's scan result must not land in account B's state")
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: now))
    }

    /// Failure bookkeeping is scoped too. Account A must not fail after a switch
    /// and leave account B waiting through A's ten-minute cooldown.
    func testAFailedScanAfterAnAccountSwitchDoesNotCoolDownTheNewAccount() {
        let resetsAt = t0.addingTimeInterval(604_800)
        let entries = ScanEntryCounter()
        let release = DispatchSemaphore(value: 0)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, _, _, _, _, _, _, _, _ in
                entries.increment()
                release.wait()
                return nil
            })

        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 3,
                              accountHash: "acct-a", now: t0, defaults: suite)
        XCTAssertTrue(waitForScanEntry(entries))
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 3,
                              accountHash: "acct-b", now: t0, defaults: suite)
        release.signal()
        waitForScanToFinish(store, provider: "codex")

        XCTAssertFalse(store.scanIsCoolingDownForTesting(provider: "codex", now: t0))
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 3,
                              accountHash: "acct-b", now: t0, defaults: suite)
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 1,
                       "account B must be able to dispatch immediately")
        XCTAssertTrue(waitForScanEntry(entries, count: 2))
        release.signal()
        waitForScanToFinish(store, provider: "codex")
    }

    func testAuthoritativeSourceFallbackDoesNotRestartAnInFlightBootstrap() {
        let resetsAt = t0.addingTimeInterval(604_800)
        let entries = ScanEntryCounter()
        let release = DispatchSemaphore(value: 0)
        let completed = result(used: 6, dollars: 20, resetsAt: resetsAt,
                               scannedAt: t0, accountHash: codexAccountHash)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, _, _, _, _, _, _, _, _ in
                entries.increment()
                release.wait()
                return completed
            })

        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 6,
                              accountHash: codexAccountHash, limitShape: "weekly",
                              sourceFamily: "oauth", now: t0, defaults: suite)
        XCTAssertTrue(waitForScanEntry(entries))
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 6,
                              accountHash: codexAccountHash, limitShape: "weekly",
                              sourceFamily: "cli_rpc", now: t0.addingTimeInterval(5), defaults: suite)
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 1)

        release.signal()
        waitForScanToFinish(store, provider: "codex")
        XCTAssertNotNil(store.percentPointsPerDollar(provider: "codex", now: t0))
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 1)
    }

    // MARK: - Restart and regime changes

    /// The ledger is memory-only, so after a restart it cannot vouch for the span
    /// between the cached scan and launch. `activity` answers happily from a single
    /// post-launch bucket, so freshening used to silently drop the pre-restart
    /// spend and serve an undercounted denominator — 43% high on live data.
    func testFresheningRejectsASpanTheLedgerDidNotWatch() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let scannedAt = t0.addingTimeInterval(-3600)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.setBootstrapForTesting(
            provider: "codex",
            result: result(used: 4, dollars: 13.56, resetsAt: resetsAt, scannedAt: scannedAt))
        store.recordUsedPercentForTesting(provider: "codex", usedPercentPoints: 6,
                                          resetsAt: resetsAt)
        // One bucket, banked "after launch" — an hour after the cached scan, so the
        // ledger never observed the interval in between.
        store.ledger(provider: "codex").record(
            observations: [], priceTable: RunwayPriceTable.makeForTesting(), now: t0)

        // Falls back to the stored ratio rather than inventing a small denominator.
        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "codex",
                                                                now: t0.addingTimeInterval(30)))
        XCTAssertEqual(served, 4.5 / 13.56, accuracy: 0.0001)
    }

    /// ...and because that stored ratio is itself unverifiable, a rescan must be
    /// triggered. Neither the growth (+3pp) nor the age (6h) trigger fires here.
    func testAnUnfreshenableCacheTriggersARescan() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        try store(result(used: 4, dollars: 13.56, resetsAt: resetsAt,
                         scannedAt: t0.addingTimeInterval(-3600),
                         accountHash: codexAccountHash),
                  at: key("codex", codexAccountHash, resetsAt))
        try writeTranscript(outputTokens: 1_000_000, resetsAt: resetsAt,
                            at: t0.addingTimeInterval(3600))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 6,
                              accountHash: codexAccountHash,
                              now: t0.addingTimeInterval(7200), defaults: suite)
        waitForScan(store, provider: "codex")

        XCTAssertTrue(store.scanSucceededForTesting(provider: "codex"),
                      "a restart leaves a same-anchor cache no trigger can clear")
        let stored = try XCTUnwrap(store.bootstrap(provider: "codex"))
        XCTAssertEqual(stored.dollars, 20.0, accuracy: 0.001,
                       "the frozen $13.56 denominator must be re-measured")
    }

    /// A quota-regime change moves capacity without touching the price table or the
    /// limit shape, so the compatibility stamp cannot see it. Anthropic's +50%
    /// weekly promotion ending is exactly this. Once the current window stands on
    /// its own, recency beats numerator size.
    func testAWellConditionedCurrentWindowBeatsAnOlderCarryOver() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.setBestBootstrapForTesting(
            provider: "claude",
            result: result(used: 77, dollars: 1239.62, resetsAt: previous, scannedAt: previous))
        store.setBootstrapForTesting(
            provider: "claude",
            result: result(used: 12, dollars: 120, resetsAt: current, scannedAt: current))

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "claude", now: current))
        XCTAssertEqual(served, 12.5 / 120, accuracy: 0.0001,
                       "12pp of the CURRENT regime beats 77pp of a possibly-expired one")
    }

    /// Below that bar the carry-over still wins — a 2pp sliver swings badly inside
    /// one integer quantum.
    func testAPoorlyConditionedCurrentWindowDoesNotDisplaceTheCarryOver() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.setBestBootstrapForTesting(
            provider: "claude",
            result: result(used: 77, dollars: 1239.62, resetsAt: previous, scannedAt: previous))
        store.setBootstrapForTesting(
            provider: "claude",
            result: result(used: 2, dollars: 28, resetsAt: current, scannedAt: current))

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "claude", now: current))
        XCTAssertEqual(served, 77.5 / 1239.62, accuracy: 0.0001)
    }

    /// A carry-over no fresh measurement has displaced must not be trusted forever.
    func testAnExpiredCarryOverIsNotServed() throws {
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.setBestBootstrapForTesting(
            provider: "claude",
            result: result(used: 77, dollars: 1239.62, resetsAt: t0, scannedAt: t0))
        let muchLater = t0.addingTimeInterval(WeeklyQuotaCalibrationStore.carryOverMaximumAge + 60)
        XCTAssertNil(store.percentPointsPerDollar(provider: "claude", now: muchLater),
                     "a measurement three weeks stale may describe a different quota regime")
    }

    /// A measurement priced under a different table describes a different
    /// conversion; carrying it forward would let a stale price win purely by
    /// having reached a larger percentage.
    func testAnIncompatiblePriceRevisionIsNotMigrated() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        var stale = result(used: 80, dollars: 1000, resetsAt: t0, scannedAt: t0)
        stale.priceRevision = RunwayPriceTable.shared.rateRevision(forProvider: "codex") + 99
        try store(stale, at: key("codex", "acct-a", t0))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 1, accountHash: "acct-a",
                              now: t0, defaults: suite)
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                     "a differently-priced week is not a usable calibration")
    }

    /// Compatibility is an in-memory rule too. A remotely refreshed price table
    /// must invalidate a bootstrap already selected by this process.
    func testSol61PriceUpdateRecoversAllWeeklyRowsFromRejectedMixedHistory() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let now = t0.addingTimeInterval(120)
        try writeTranscript(outputTokens: 100_000, resetsAt: resetsAt, at: t0,
                            model: "gpt-6.1-sol", name: "sol.jsonl")
        try writeTranscript(outputTokens: 100_000, resetsAt: resetsAt, at: t0,
                            model: "gpt-6-astra", name: "astra.jsonl")
        let prices = RunwayPriceTable.makeForTesting()
        // Each successive accepted manifest needs a strictly higher sequence than
        // the one loaded before it: bundle < old < corrected.
        let bundledSequence = RunwayPriceTable.makeForTesting().sequence
        var correctedObject = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(RunwayPriceTable.bundledJSON.utf8)) as? [String: Any])
        correctedObject["sequence"] = bundledSequence + 2
        let corrected = try JSONSerialization.data(withJSONObject: correctedObject)
        var old = correctedObject
        old["sequence"] = bundledSequence + 1
        var models = try XCTUnwrap(old["models"] as? [String: Any])
        models.removeValue(forKey: "gpt-6.1-sol")
        old["models"] = models
        XCTAssertTrue(prices.loadForTesting(json: try JSONSerialization.data(withJSONObject: old)))
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            scanRunner: { _, root, reset, minutes, used, _, now, account, cancelled in
                CodexWeeklyQuotaBootstrapScanner.scan(
                    root: root, resetsAt: reset, windowMinutes: minutes,
                    usedPercentPoints: used, priceTable: prices, now: now,
                    expectedAccountHash: account, shouldCancel: cancelled)
            },
            priceRevisionProvider: { prices.rateRevision(forProvider: $0) })
        func ensure() {
            store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                                  windowMinutes: 10080, usedPercentPoints: 6,
                                  accountHash: codexAccountHash, limitShape: "weekly",
                                  sourceFamily: "oauth", now: now, defaults: suite)
            waitForScanToFinish(store, provider: "codex")
        }
        ensure()
        XCTAssertNil(store.bootstrap(provider: "codex"))
        XCTAssertTrue(store.scanIsCoolingDownForTesting(provider: "codex", now: now))
        XCTAssertTrue(store.calibrationAbandoned(provider: "codex", now: now))

        XCTAssertTrue(prices.loadForTesting(json: corrected))
        ensure() // Same instant: the table change must bypass the old ten-minute cooldown.
        XCTAssertEqual(store.scanDispatchCountForTesting(provider: "codex"), 1,
                       "scope transition resets bookkeeping and dispatches a new scan")
        XCTAssertFalse(store.scanIsCoolingDownForTesting(provider: "codex", now: now))
        XCTAssertEqual(try XCTUnwrap(store.bootstrap(provider: "codex")).dollars, 6, accuracy: 0.0001)
        let scope = WeeklyQuotaCalibrationScope(
            provider: "codex", accountHash: codexAccountHash, sourceFamily: "oauth",
            limitShape: "weekly", priceRevision: prices.rateRevision(forProvider: "codex"))
        store.observeQuota(provider: "codex", remainingPercent: 94, hasExactPercent: false,
                           resetAt: resetsAt, observedAt: now, scope: scope, now: now, defaults: suite)
        let calibration = store.runwayCalibration(provider: "codex", now: now)
        XCTAssertTrue(calibration.state.canDisplayRate)
        XCTAssertFalse(store.calibrationAbandoned(provider: "codex", now: now))

        let baseline = RunwayProviderBaseline(
            source: .codex, remainingPercent: 94, resetAt: resetsAt,
            currentRunoutAt: resetsAt, observedAt: now, hasProjectedRunout: false,
            windowMinutes: 10080, rateUnit: .weeklyPercentPerHour)
        let activities = ["gpt-6.1-sol", "gpt-6-astra", "unknown-model"].map { model in
            RunwaySessionActivity(
                identity: .init(id: model, displayName: model, isGoal: false, logPaths: [model]),
                tokensPerSecond: 1, sampleStart: t0, sampleEnd: now,
                inputPerSecond: 0, cachedInputPerSecond: 0, outputPerSecond: 1,
                cacheCreationPerSecond: 0, modelSlug: model)
        }
        let weekly = try XCTUnwrap(CodexRunwayCalculator.weeklyEstimatedSnapshot(
            baseline: baseline, activities: activities, prices: prices.snapshot(),
            percentPointsPerDollar: try XCTUnwrap(calibration.ratio), maxRows: 5))
        XCTAssertEqual(Set(weekly.snapshot.rows.map(\.id)), ["gpt-6.1-sol", "gpt-6-astra"])
        XCTAssertEqual(weekly.unpriceableIDs, ["unknown-model"])
        XCTAssertTrue(weekly.snapshot.rows.allSatisfy { $0.confidence == .direct && $0.displayRate > 0 })
    }

    @MainActor
    func testOpenRunwayReloadsDollarAndWeekPricesWithoutNewSessionActivity() async throws {
        let now = Date()
        let quotaObservedAt = now.addingTimeInterval(-5)
        let resetsAt = now.addingTimeInterval(86_400)
        let resetText = ISO8601DateFormatter().string(from: resetsAt)
        let formatter = ISO8601DateFormatter()
        let start = formatter.string(from: now.addingTimeInterval(-90))
        let end = formatter.string(from: now.addingTimeInterval(-10))
        let afterQuota = formatter.string(from: now.addingTimeInterval(-1))
        let log = root.appendingPathComponent("rollout-live-price.jsonl")
        let bytes = Data("""
        {"timestamp":"\(start)","type":"session_meta","payload":{"id":"live-price","account_id":"\(codexAccountID)"}}
        {"timestamp":"\(start)","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
        {"timestamp":"\(start)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":1000,"total_tokens":1000},"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":1000,"total_tokens":1000}},"rate_limits":{"primary":{"used_percent":6,"window_minutes":10080,"resets_at":\(Int(resetsAt.timeIntervalSince1970))},"secondary":null}}}
        {"timestamp":"\(end)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":2000,"total_tokens":2000},"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":1000,"total_tokens":1000}},"rate_limits":{"primary":{"used_percent":6,"window_minutes":10080,"resets_at":\(Int(resetsAt.timeIntervalSince1970))},"secondary":null}}}
        {"timestamp":"\(afterQuota)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":3000,"total_tokens":3000},"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":1000,"total_tokens":1000}},"rate_limits":{"primary":{"used_percent":6,"window_minutes":10080,"resets_at":\(Int(resetsAt.timeIntervalSince1970))},"secondary":null}}}
        """.utf8)
        try bytes.write(to: log)
        let modificationTime = try FileManager.default.attributesOfItem(atPath: log.path)[.modificationDate] as? Date

        let transport = RunwayManifestTestTransport()
        let prices = transport.makeTable(loadBundled: false)
        let initial = RunwayPriceTable.makeForTesting().sequence
        let oldManifest = try transport.manifest(sequence: initial, excluding: "gpt-6.2-sol")
        XCTAssertTrue(prices.loadForTesting(json: oldManifest))
        let priorCodexRevision = prices.rateRevision(forProvider: "codex")
        let priorClaudeRevision = prices.rateRevision(forProvider: "claude")
        let fixtureRoot = try XCTUnwrap(root)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: now.addingTimeInterval(-21 * 86_400),
            scanRunner: { _, _, reset, minutes, used, _, scanTime, account, cancelled in
                CodexWeeklyQuotaBootstrapScanner.scan(
                    root: fixtureRoot, resetsAt: reset, windowMinutes: minutes,
                    usedPercentPoints: used, priceTable: prices, now: scanTime,
                    expectedAccountHash: account, shouldCancel: cancelled)
            },
            priceRevisionProvider: { prices.rateRevision(forProvider: $0) })
        var accountID = codexAccountID
        let model = CodexUsageModel(calibrationStore: store, calibrationDefaults: suite,
                                    calibrationPrices: prices, calibrationAccountID: { _ in accountID })
        // The only provider quota observation in the test.
        model.applySnapshotForTesting(.init(weekRemainingPercent: 94, weekResetText: resetText,
                                            hasWeekRateLimit: true, weekLimitsSource: .cliRPC,
                                            limitsSource: .cliRPC,
                                            eventTimestamp: quotaObservedAt))
        waitForScanToFinish(store, provider: "codex")
        XCTAssertNil(store.bootstrap(provider: "codex"))

        let identity = RunwaySessionIdentity(id: "live-price", displayName: "Sol session",
                                             isGoal: false, logPaths: [log.path])
        func request(_ unit: RunwayRateUnit, calibration: WeeklyRunwayCalibration? = nil) -> CodexRunwaySnapshotRequest {
            let baseline = RunwayProviderBaseline(
                source: .codex, remainingPercent: 94, resetAt: resetsAt,
                currentRunoutAt: resetsAt, observedAt: now, hasProjectedRunout: false,
                windowMinutes: 10080, rateUnit: unit)
            return CodexRunwaySnapshotRequest(
                baseline: baseline, identities: [identity], now: now, maxRows: 4,
                recentSessionsRoot: fixtureRoot, weeklyResetAt: resetsAt,
                expectedAccountHash: codexAccountHash,
                weeklyCalibration: calibration ?? store.runwayCalibration(provider: "codex", now: now),
                weeklyCalibrationAbandoned: calibration == nil && store.calibrationAbandoned(provider: "codex", now: now))
        }

        // Simulate successive ticks of the already-open Quota Meter.
        let beforeDollar = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.dollarsPerHour), priceTable: prices, calibrationStore: store)
        XCTAssertEqual(beforeDollar?.baseline.rateUnit, .tokensPerHour)
        let beforeWeek = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.weeklyPercentPerHour), priceTable: prices, calibrationStore: store)
        XCTAssertFalse(beforeWeek?.rows.contains { $0.displayRate > 0 } ?? false)
        XCTAssertEqual(transport.requestCount, 1)
        try transport.complete(status: 200, data: oldManifest)
        transport.advance(seconds: 15 * 60)
        _ = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.weeklyPercentPerHour), priceTable: prices, calibrationStore: store)
        try transport.complete(status: 200, data: transport.manifest(sequence: initial + 1))
        XCTAssertEqual(prices.rateRevision(forProvider: "claude"), priorClaudeRevision)

        let refreshedDollar = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.dollarsPerHour), priceTable: prices, calibrationStore: store)
        XCTAssertEqual(refreshedDollar?.baseline.rateUnit, .dollarsPerHour)
        XCTAssertGreaterThan(try XCTUnwrap(refreshedDollar?.rows.first?.displayRate), 0)
        let oldCalibration = WeeklyRunwayCalibration(
            ratio: 5, state: .localEstimate,
            provenance: WeeklyQuotaCalibrationProvenance(
                origin: .live, acquiredAt: now, scannedAt: nil, sourceFamily: "cli_rpc",
                accountHash: codexAccountHash, priceRevision: priorCodexRevision,
                originResetAt: resetsAt, originWindowStart: nil))
        let waitingWeek = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.weeklyPercentPerHour, calibration: oldCalibration),
            priceTable: prices, calibrationStore: store)
        XCTAssertEqual(waitingWeek?.weeklyCalibrationState, .measuring)
        XCTAssertFalse(waitingWeek?.rows.contains { $0.displayRate > 0 } ?? false)

        model.refreshWeeklyCalibrationForNewPrices(now: now)
        waitForScanToFinish(store, provider: "codex")
        let refreshedWeek = await CodexRunwaySnapshotLoader.snapshot(
            for: request(.weeklyPercentPerHour), priceTable: prices, calibrationStore: store)
        XCTAssertEqual(refreshedWeek?.baseline.rateUnit, .weeklyPercentPerHour)
        XCTAssertEqual(refreshedWeek?.weeklyCalibrationState, .localEstimate)
        XCTAssertGreaterThan(try XCTUnwrap(refreshedWeek?.rows.first?.displayRate), 0)
        XCTAssertEqual(store.bootstrap(provider: "codex")?.priceRevision, prices.rateRevision(forProvider: "codex"))
        XCTAssertEqual(store.bootstrap(provider: "codex")?.scannedAt, quotaObservedAt)
        XCTAssertEqual(try XCTUnwrap(store.bootstrap(provider: "codex")?.dollars), 0.02, accuracy: 0.0001)
        XCTAssertEqual(try Data(contentsOf: log), bytes)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: log.path)[.modificationDate] as? Date,
                       modificationTime)

        let calibratedRevision = store.bootstrap(provider: "codex")?.priceRevision
        accountID = "a-different-account"
        XCTAssertTrue(prices.loadForTesting(json: try transport.manifest(sequence: initial + 2, excluding: "gpt-6.2-sol")))
        model.refreshWeeklyCalibrationForNewPrices(now: now)
        XCTAssertEqual(store.bootstrap(provider: "codex")?.priceRevision, calibratedRevision,
                       "a cached CLI RPC observation cannot be replayed under another account")
    }

    func testAPriceRevisionChangeDropsAnInMemoryBootstrap() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let prices = RunwayPriceTable.makeForTesting()
        var cached = result(used: 40, dollars: 500, resetsAt: resetsAt, scannedAt: t0)
        cached.accountHash = "acct-a"
        cached.priceRevision = prices.rateRevision(forProvider: "codex")
        cached.limitShape = "5h+weekly"
        try store(cached, at: key("codex", "acct-a", resetsAt))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(
            launchedAt: t0,
            priceRevisionProvider: { prices.rateRevision(forProvider: $0) })
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 40,
                              accountHash: "acct-a", limitShape: "5h+weekly",
                              now: t0, defaults: suite)
        XCTAssertNotNil(store.percentPointsPerDollar(provider: "codex", now: t0))

        let replacement = Data("""
        {"version":2,"sequence":9999999999,"updated":"9999-12-31","models":{"gpt-5.6":{"inputPerMTok":1,"cachedInputPerMTok":1,"outputPerMTok":1}}}
        """.utf8)
        XCTAssertTrue(prices.loadForTesting(json: replacement))
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 40, accountHash: "acct-a",
                              limitShape: "5h+weekly", now: t0, defaults: suite)
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                     "the old table's conversion must not survive in memory")
    }

    /// A plan-shape change on the same account is a complete scope transition,
    /// even though the persisted account key itself does not change.
    func testALimitShapeChangeDropsAnInMemoryBootstrap() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        var cached = result(used: 40, dollars: 500, resetsAt: resetsAt, scannedAt: t0,
                            accountHash: codexAccountHash)
        cached.priceRevision = RunwayPriceTable.shared.rateRevision(forProvider: "codex")
        cached.limitShape = "weekly"
        try store(cached, at: key("codex", codexAccountHash, resetsAt))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 40,
                              accountHash: codexAccountHash,
                              limitShape: "weekly", now: t0, defaults: suite)
        XCTAssertNotNil(store.percentPointsPerDollar(provider: "codex", now: t0))

        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 40, accountHash: codexAccountHash,
                              limitShape: "weekly+scoped",
                              now: t0, defaults: suite)
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                     "a different plan shape must not reuse the old conversion")
    }

    /// The served ratio must use the quantization midpoint whichever path produces
    /// it. The midpoint lived only on the freshening path, so a carried-over
    /// measurement served the raw floor while a current-window one served the
    /// midpoint — making two providers' numbers incomparable by accident.
    func testTheMidpointIsAppliedToACarriedMeasurementToo() throws {
        let previous = t0
        let current = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: current)
        store.setBestBootstrapForTesting(
            provider: "claude",
            result: result(used: 77, dollars: 1239.62, resetsAt: previous, scannedAt: previous))
        store.recordUsedPercentForTesting(provider: "claude", usedPercentPoints: 1,
                                          resetsAt: current)

        let served = try XCTUnwrap(store.percentPointsPerDollar(provider: "claude", now: current))
        XCTAssertEqual(served, 77.5 / 1239.62, accuracy: 0.00001,
                       "reported 77 means [77,78), so serve 77.5 — on every path")
    }

    /// The startup dead zone. A window at 0pp has nothing to divide by, so the
    /// scanner rejects it — but 0pp, 1pp and 2pp share one refresh bucket, so a
    /// burnt attempt at 0pp blocked every retry until 3pp.
    func testAZeroPercentWindowDoesNotBlockTheRetryAtOnePercent() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 0,
                              accountHash: codexAccountHash,
                              now: t0, defaults: suite)
        waitForScan(store, provider: "codex")
        XCTAssertFalse(store.scanSucceededForTesting(provider: "codex"),
                       "0pp gives the scanner nothing to divide")

        store.clearScanCooldownForTesting(provider: "codex")
        try writeTranscript(outputTokens: 1_000_000, resetsAt: resetsAt,
                            at: t0.addingTimeInterval(3600))
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 1,
                              accountHash: codexAccountHash,
                              now: t0.addingTimeInterval(7200), defaults: suite)
        waitForScan(store, provider: "codex")
        XCTAssertTrue(store.scanSucceededForTesting(provider: "codex"),
                      "the same bucket must still be scannable once there is data")
    }

    /// A rescan on age must actually replace the stored ratio, not merely dispatch.
    func testAStaleScanIsReplacedByTheFreshMeasurement() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        try store(result(used: 6, dollars: 10.0, resetsAt: resetsAt,
                         scannedAt: t0.addingTimeInterval(-24 * 3600),
                         accountHash: codexAccountHash),
                  at: key("codex", codexAccountHash, resetsAt))
        // 1M output tokens of gpt-5.6 at $20/MTok, so a real scan prices this
        // window at $20 rather than the stored $10.
        try writeTranscript(outputTokens: 1_000_000, resetsAt: resetsAt,
                            at: t0.addingTimeInterval(3600))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 6,
                              accountHash: codexAccountHash,
                              now: t0.addingTimeInterval(7200), defaults: suite)
        waitForScan(store, provider: "codex")

        XCTAssertTrue(store.scanSucceededForTesting(provider: "codex"))
        let stored = try XCTUnwrap(store.bootstrap(provider: "codex"))
        XCTAssertEqual(stored.dollars, 20.0, accuracy: 0.001,
                       "the day-old $10 denominator must be replaced, not merely re-dispatched")
    }

    // MARK: - Account scope

    /// The persisted keys are account-scoped but the in-memory maps are keyed by
    /// provider, so an in-process account switch would keep serving the previous
    /// account's calibration under the new account's name.
    func testAnAccountSwitchDropsThePreviousAccountsCalibration() throws {
        let resetsAt = t0.addingTimeInterval(604_800)
        try store(result(used: 40, dollars: 100, resetsAt: resetsAt, scannedAt: t0,
                         accountHash: "acct-a"),
                  at: key("codex", "acct-a", resetsAt))

        let store = WeeklyQuotaCalibrationStore.makeForTesting(launchedAt: t0)
        store.ensureBootstrap(provider: "codex", root: root, resetsAt: resetsAt,
                              windowMinutes: 10080, usedPercentPoints: 40,
                              accountHash: "acct-a", now: t0, defaults: suite)
        XCTAssertEqual(store.percentPointsPerDollar(provider: "codex", now: t0) ?? 0,
                       40.5 / 100.0, accuracy: 0.001)

        // Same process, different account, and nothing cached for it.
        store.ensureBootstrap(provider: "codex", root: URL(fileURLWithPath: "/nonexistent"),
                              resetsAt: resetsAt, windowMinutes: 10080,
                              usedPercentPoints: 2, accountHash: "acct-b",
                              now: t0, defaults: suite)
        XCTAssertNil(store.percentPointsPerDollar(provider: "codex", now: t0),
                     "account B must not inherit account A's conversion")
    }
}

final class CodexCalibrationAccountScopeTests: XCTestCase {
    func testAccountIdUsesNonDefaultCodexHomeAuthFile() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("codex-account-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        let authURL = codexHome.appendingPathComponent("auth.json")
        try Data(#"{"account_id":"non-default-account"}"#.utf8).write(to: authURL)

        XCTAssertEqual(
            CodexCalibrationAccountScope.accountId(
                environment: ["CODEX_HOME": codexHome.path],
                homeDirectory: root.appendingPathComponent("different-home", isDirectory: true)
            ),
            "non-default-account"
        )
    }

    func testAccountSwitchIsVisibleWithoutATTLWindow() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("codex-account-scope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let authURL = root.appendingPathComponent("auth.json")

        try Data(#"{"account_id":"account-a"}"#.utf8).write(to: authURL)
        XCTAssertEqual(CodexCalibrationAccountScope.accountId(authURL: authURL), "account-a")

        try Data(#"{"tokens":{"account_id":"account-b"}}"#.utf8).write(to: authURL)
        XCTAssertEqual(CodexCalibrationAccountScope.accountId(authURL: authURL), "account-b")
    }
}

/// The adaptive Quota Meter weekly header. These pin the three ways it can be
/// wrong: a total that silently drops an unmeasurable row, a run-out that is not
/// `remaining ÷ aggregate`, and a column budget that would resize the pinned
/// Quota Meter window when the lens changes.
final class QuotaMeterWeeklyHeaderTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 2_000_000)
    private var resetIn20Hours: Date { now.addingTimeInterval(20 * 3600) }

    private func row(_ id: String,
                     rate: Double,
                     _ confidence: RunwayAttributionConfidence) -> RunwayPauseImpactRow {
        RunwayPauseImpactRow(
            id: id,
            displayName: id,
            isGoal: false,
            deadline: .unavailable,
            gainedSeconds: 0,
            displayRate: rate,
            confidence: confidence
        )
    }

    private func snapshot(rows: [RunwayPauseImpactRow],
                          overflowRate: Double? = nil,
                          overflowContainsWaitingRate: Bool = false,
                          overflowContainsUnavailableRate: Bool = false,
                          remainingPercent: Double = 89,
                          resetAt: Date? = nil,
                          rateUnit: RunwayRateUnit = .weeklyPercentPerHour) -> CodexRunwaySnapshot {
        let reset = resetAt ?? resetIn20Hours
        return CodexRunwaySnapshot(
            baseline: RunwayProviderBaseline(
                source: .codex,
                remainingPercent: remainingPercent,
                resetAt: reset,
                currentRunoutAt: reset,
                observedAt: now,
                hasProjectedRunout: false,
                windowMinutes: 10080,
                rateUnit: rateUnit
            ),
            rows: rows,
            burstSummary: overflowRate.map {
                RunwayShortBurstSummary(count: 2, deadline: .unavailable,
                                        gainedSeconds: 0, displayRate: $0,
                                        containsWaitingActiveRate: overflowContainsWaitingRate,
                                        containsUnavailableActiveRate: overflowContainsUnavailableRate)
            }
        )
    }

    private func header(rows: [RunwayPauseImpactRow],
                        overflowRate: Double? = nil,
                        remainingPercent: Double = 89,
                        resetAt: Date? = nil,
                        isWeeklyLens: Bool = true,
                        weekStale: Bool = false,
                        fiveHourAbsent: Bool = false,
                        suspect: Bool = false,
                        rateUnit: RunwayRateUnit = .weeklyPercentPerHour) -> QuotaMeterWeeklyHeader? {
        QuotaMeterWeeklyHeaderResolver.header(
            isWeeklyLens: isWeeklyLens,
            weekStale: weekStale,
            fiveHourAbsent: fiveHourAbsent,
            suspect: suspect,
            snapshot: snapshot(rows: rows,
                               overflowRate: overflowRate,
                               remainingPercent: remainingPercent,
                               resetAt: resetAt,
                               rateUnit: rateUnit)
        )
    }

    /// Every visible measured row plus the `+N sessions` overflow. An idle row is
    /// not burn, so it contributes nothing rather than blocking the total.
    func testAggregatesDirectAndMixedRowsPlusOverflowAndSkipsIdle() throws {
        let resolved = try XCTUnwrap(header(
            rows: [
                row("a", rate: 1.5, .direct),
                row("b", rate: 0.9, .mixed),
                row("c", rate: 0, .idle),
            ],
            overflowRate: 2.0
        ))
        XCTAssertEqual(resolved.aggregatePercentPerHour, 4.4, accuracy: 0.0001)
        XCTAssertEqual(resolved.aggregateText, "4.4%/h")
        XCTAssertEqual(resolved.remainingPercent, 89)
    }

    /// An active row with no measured rate makes the sum incomplete — the drawer
    /// is showing it as a clock, "n/a" or "Cloud". The header must not publish a
    /// total that quietly omits it, because the projection built on it would be
    /// too long.
    func testFailsClosedWhenAnyActiveRowHasNoMeasuredRate() {
        for confidence in [RunwayAttributionConfidence.waiting, .unsupported, .cloud] {
            XCTAssertNil(
                header(rows: [row("a", rate: 2.0, .direct), row("b", rate: 0, confidence)]),
                "\(confidence) must suppress the aggregate, not be summed as zero"
            )
        }
        XCTAssertNil(header(rows: [row("a", rate: 0, .idle)]),
                     "an idle-only snapshot has no burn to report")
    }

    func testFailsClosedWhenUnknownActiveRateIsHiddenInOverflow() {
        let hiddenUnknown = snapshot(
            rows: [row("a", rate: 2.0, .direct)],
            overflowRate: 1.0,
            overflowContainsUnavailableRate: true
        )

        XCTAssertNil(
            QuotaMeterWeeklyHeaderResolver.header(
                isWeeklyLens: true,
                weekStale: false,
                fiveHourAbsent: false,
                suspect: false,
                snapshot: hiddenUnknown
            )
        )
    }

    func testWeeklyHeaderStatusExplainsTransientAndUnavailableRates() {
        let waiting = snapshot(rows: [row("a", rate: 0, .waiting)])
        let unsupported = snapshot(rows: [row("a", rate: 0, .unsupported)])

        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                suspect: false, remainingPercent: 89, snapshot: waiting
            ),
            .measuring
        )
        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                suspect: false, remainingPercent: 89, snapshot: unsupported
            ),
            .unavailable
        )
    }

    func testWeeklyHeaderHidesTrailingEstimateWhenNoSessionIsActive() {
        let trailingEstimate = snapshot(rows: [row("recent", rate: 4.4, .direct)])

        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: true,
                suspect: false, remainingPercent: 89, hasActiveSession: false,
                snapshot: trailingEstimate
            ),
            .quiet,
            "a retained scanner sample must not render as a current ETA"
        )
        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: true, fiveHourAbsent: true,
                suspect: false, remainingPercent: 89, hasActiveSession: false,
                snapshot: trailingEstimate
            ),
            .unavailable
        )
        XCTAssertNil(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: false, weekStale: false, fiveHourAbsent: true,
                suspect: false, remainingPercent: 89, hasActiveSession: false,
                snapshot: trailingEstimate
            ),
            "5h, tk and dollar lenses keep their existing header"
        )
    }

    func testExhaustedPrecedesTransientSnapshotStates() {
        let snapshots: [CodexRunwaySnapshot?] = [
            nil,
            snapshot(rows: [row("waiting", rate: 0, .waiting)], remainingPercent: 0),
            snapshot(rows: [row("unsupported", rate: 0, .unsupported)], remainingPercent: 0),
        ]

        for candidate in snapshots {
            XCTAssertEqual(
                QuotaMeterWeeklyHeaderResolver.status(
                    isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                    suspect: false, remainingPercent: 0, snapshot: candidate
                ),
                .exhausted
            )
        }
    }

    func testUnknownStatusIsStableAcrossRowOrderAndOverflow() {
        for rows in [
            [row("waiting", rate: 0, .waiting), row("cloud", rate: 0, .cloud)],
            [row("cloud", rate: 0, .cloud), row("waiting", rate: 0, .waiting)],
        ] {
            XCTAssertEqual(
                QuotaMeterWeeklyHeaderResolver.status(
                    isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                    suspect: false, remainingPercent: 89, snapshot: snapshot(rows: rows)
                ),
                .unavailable
            )
        }

        let hiddenWaiting = snapshot(
            rows: [row("measured", rate: 2, .direct)],
            overflowRate: 0,
            overflowContainsWaitingRate: true
        )
        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                suspect: false, remainingPercent: 89, snapshot: hiddenWaiting
            ),
            .measuring
        )
    }

    func testIdleClaudeCloudDoesNotBlockAggregateButActiveCloudDoes() throws {
        func cloudRow(_ state: HUDLiveState) -> HUDRow {
            HUDRow(
                id: "\(ClaudeCloudHUDRowMapper.rowIDPrefix)cloud-1",
                source: .claude,
                agentType: .claude,
                projectName: ClaudeCloudHUDRowMapper.projectLabel,
                displayName: "Cloud task",
                liveState: state,
                preview: "",
                elapsed: "",
                lastSeenAt: nil,
                itermSessionId: nil,
                revealURL: nil,
                tty: nil,
                termProgram: nil
            )
        }

        let local = snapshot(rows: [row("local", rate: 2, .direct)])
        let idleFiltered = appendingClaudeCloudRows(
            to: local,
            cloudHUDRows: [cloudRow(.idle)],
            includeIdle: false
        )
        let activeIncluded = appendingClaudeCloudRows(
            to: local,
            cloudHUDRows: [cloudRow(.active)],
            includeIdle: false
        )
        let activeCloudOnly = appendingClaudeCloudRows(
            to: nil,
            cloudHUDRows: [cloudRow(.active)],
            includeIdle: false
        )

        guard case .estimate(let estimate) = QuotaMeterWeeklyHeaderResolver.status(
            isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
            suspect: false, remainingPercent: 89, snapshot: idleFiltered
        ) else {
            return XCTFail("an idle cloud row must not block the local aggregate")
        }
        XCTAssertEqual(estimate.aggregatePercentPerHour, 2, accuracy: 0.001)
        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                suspect: false, remainingPercent: 89, snapshot: activeIncluded
            ),
            .unavailable
        )
        XCTAssertEqual(
            QuotaMeterWeeklyHeaderResolver.status(
                isWeeklyLens: true, weekStale: false, fiveHourAbsent: false,
                suspect: false, remainingPercent: 89, snapshot: activeCloudOnly
            ),
            .unavailable,
            "cloud-only burn is unknowable, not a rate that is still measuring"
        )
    }

    /// The projection is true remaining ÷ aggregate: 1% left at 4.4%/h is ~14 min.
    func testOnePercentAtFourPointFourPercentPerHourProjectsAboutFourteenMinutes() throws {
        let resolved = try XCTUnwrap(header(rows: [row("a", rate: 4.4, .direct)],
                                            remainingPercent: 1))
        XCTAssertEqual(resolved.secondsToExhaustion() ?? 0, 1 / 4.4 * 3600, accuracy: 0.01)
        XCTAssertEqual(resolved.runoutText(now: now), "▸14m")
        XCTAssertFalse(resolved.isOnTrack(now: now))
    }

    /// A run-out at or after the reset is not a run-out, so the header keeps the
    /// existing on-track signal in that slot instead of a time.
    func testShowsOnTrackInsteadWhenTheAggregateOutlastsTheReset() throws {
        let slowed = try XCTUnwrap(header(rows: [row("a", rate: 0.5, .direct)],
                                          remainingPercent: 50,
                                          resetAt: now.addingTimeInterval(20 * 3600)))
        XCTAssertTrue(slowed.isOnTrack(now: now))
        XCTAssertNil(slowed.runoutText(now: now))

        // Exactly at the reset still counts as on track.
        let boundary = try XCTUnwrap(header(rows: [row("a", rate: 2.0, .direct)],
                                            remainingPercent: 40,
                                            resetAt: now.addingTimeInterval(20 * 3600)))
        XCTAssertTrue(boundary.isOnTrack(now: now))
        XCTAssertNil(boundary.runoutText(now: now))

        // Same row, reset pushed out: now it is a real run-out again.
        let running = try XCTUnwrap(header(rows: [row("a", rate: 2.0, .direct)],
                                           remainingPercent: 40,
                                           resetAt: now.addingTimeInterval(30 * 3600)))
        XCTAssertFalse(running.isOnTrack(now: now))
        XCTAssertEqual(running.runoutText(now: now), "▸20h")
    }

    /// `<1m`, `Xm` under an hour, compact `XhYm` above.
    func testCompactDurationFormat() {
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 30), "<1m")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 840), "14m")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 59 * 60), "59m")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 90 * 60), "1h\u{202F}30m")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 2 * 3600), "2h")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 23 * 3600 + 59 * 60), "23h\u{202F}59m")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 24 * 3600), "24h")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 24 * 3600 + 30 * 60), ">24h")
        XCTAssertEqual(QuotaMeterWeeklyHeader.compactDuration(seconds: 57 * 3600 + 46 * 60), ">57h")
    }

    /// The aggregate reads as a number at any magnitude, but never as a
    /// fabricated zero.
    func testAggregateTextNeverFabricatesAZero() {
        func header(_ rate: Double) -> QuotaMeterWeeklyHeader {
            QuotaMeterWeeklyHeader(aggregatePercentPerHour: rate,
                                   remainingPercent: 50,
                                   resetAt: resetIn20Hours)
        }
        XCTAssertEqual(header(4.4).aggregateText, "4.4%/h")
        XCTAssertEqual(header(0.02).aggregateText, "<0.1%/h")
        XCTAssertEqual(header(12.4).aggregateText, "12%/h")
        XCTAssertEqual(header(100).aggregateText, "100%/h")
    }

    /// `Wk` detail belongs to the `Wk` lens only. Every other lens, a stale weekly
    /// reset, and an absent 5h window we cannot verify all keep the existing header.
    func testHeaderOnlyUnderACompleteWeeklyLens() {
        let burning = [row("a", rate: 2.0, .direct)]
        XCTAssertNil(header(rows: burning, isWeeklyLens: false), "5h/tk/$ keep their header")
        XCTAssertNil(header(rows: burning, weekStale: true),
                     "a run-out cannot be compared against a reset we do not have")
        XCTAssertNil(header(rows: burning, fiveHourAbsent: true, suspect: true),
                     "\"can't verify\" must not become \"5h:∞\"")
        XCTAssertNil(header(rows: burning, rateUnit: .tokensPerHour),
                     "a snapshot left over from another unit must not be summed as %/h")
        XCTAssertNotNil(header(rows: burning, fiveHourAbsent: true),
                        "a genuinely dropped 5h window still aggregates")
    }

    /// The contract that keeps the pinned Quota Meter from resizing: the weekly
    /// header spends the same column budget as the 5h header, so its width equals
    /// `compactContentWidth` for Standard and Enlarged alike.
    func testWeeklyLensSpendsTheSameColumnBudgetAsTheFiveHourHeader() {
        XCTAssertEqual(HUDLimitsColumnLayout.WeeklyLens.columnsTotal,
                       HUDLimitsColumnLayout.compactColumnsTotal)
        for enlarged in [false, true] {
            XCTAssertEqual(
                HUDLimitsColumnLayout.weeklyLensContentWidth(enlarged: enlarged),
                HUDLimitsColumnLayout.compactContentWidth(enlarged: enlarged),
                accuracy: 0.0001,
                "enlarged=\(enlarged): the lens must not resize the window"
            )
        }
        // Pin both outer widths, including the six-point gaps that keep adjacent
        // percentages and burn rates from reading as one token.
        XCTAssertEqual(HUDLimitsColumnLayout.compactContentWidth(enlarged: false), 417, accuracy: 0.0001)
        XCTAssertEqual(HUDLimitsColumnLayout.compactContentWidth(enlarged: true), 447.417, accuracy: 0.001)
    }
}
