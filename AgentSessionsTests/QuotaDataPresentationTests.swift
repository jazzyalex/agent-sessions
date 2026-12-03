import XCTest
@testable import AgentSessions

final class QuotaDataPresentationTests: XCTestCase {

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
        XCTAssertEqual(snapshot.groups.map(\.compactLabel), ["Gemini", "Claude/GPT"])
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
