import XCTest
@testable import AgentSessions

final class OpenCodeGoQuotaTests: XCTestCase {
    func testDecodesValidUsageSnapshotWithFractionalAndWholeDates() throws {
        let json = """
        {
          "usage": {
            "rolling": { "status": "ok", "percent": 0, "resetsAt": "2026-12-07T05:50:11.119Z" },
            "weekly": { "status": "ok", "percent": 35, "resetsAt": "2026-12-14T00:00:00.000Z" },
            "monthly": { "status": "ok", "percent": 19, "resetsAt": "2026-12-23T17:45:06Z" }
          }
        }
        """.data(using: .utf8)!
        let now = Date(timeIntervalSince1970: 1_796_604_000)

        let snapshot = try OpenCodeGoQuotaSnapshot.decode(json, observedAt: now)
        XCTAssertEqual(snapshot.rolling?.usedPercent, 0)
        XCTAssertEqual(snapshot.rolling?.remainingPercent, 100)
        XCTAssertEqual(snapshot.rolling?.showsReset, false)
        XCTAssertEqual(snapshot.weekly?.usedPercent, 35)
        XCTAssertEqual(snapshot.weekly?.remainingPercent, 65)
        XCTAssertEqual(snapshot.weekly?.showsReset, true)
        XCTAssertEqual(snapshot.monthly?.usedPercent, 19)
        XCTAssertEqual(snapshot.monthly?.remainingPercent, 81)
        XCTAssertNotNil(snapshot.monthly?.resetAt)
    }

    func testActiveRollingWindowShowsReset() throws {
        let json = """
        {
          "usage": {
            "rolling": { "status": "rate-limited", "percent": 100, "resetsAt": "2026-12-07T15:00:00.000Z" }
          }
        }
        """.data(using: .utf8)!
        let now = ISO8601DateFormatter().date(from: "2026-12-07T12:00:00Z")!

        let snapshot = try OpenCodeGoQuotaSnapshot.decode(json, observedAt: now)
        XCTAssertEqual(snapshot.rolling?.isExhausted, true)
        XCTAssertEqual(snapshot.rolling?.showsReset, true)
        XCTAssertNotNil(snapshot.rolling?.futureReset(at: now))
        XCTAssertEqual(snapshot.rolling?.compactPercentLabel(showUsed: false), "0%")
        XCTAssertEqual(snapshot.rolling?.compactPercentLabel(showUsed: true), "100%")
    }

    func testRejectsOutOfRangePercent() {
        let json = """
        { "usage": { "rolling": { "status": "ok", "percent": 105, "resetsAt": null } } }
        """.data(using: .utf8)!
        XCTAssertThrowsError(try OpenCodeGoQuotaSnapshot.decode(json, observedAt: Date()))
    }

    func testAuthResolverReadsOpenCodeGoKeyFromAuthJson() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("oc-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent(".local/share/opencode"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let authURL = tmp.appendingPathComponent(".local/share/opencode/auth.json")
        try #"{"opencode-go":{"type":"api","key":"sk-test-go-key"}}"#.write(to: authURL, atomically: true, encoding: .utf8)

        let token = OpenCodeGoAuthResolver.resolveToken(environment: [:], homeDirectory: tmp)
        XCTAssertEqual(token, "sk-test-go-key")

        let envToken = OpenCodeGoAuthResolver.resolveToken(environment: ["OPENCODE_GO_API_KEY": "sk-env-override"], homeDirectory: tmp)
        XCTAssertEqual(envToken, "sk-env-override")
    }

    @MainActor
    func testStateRetainsRecentSnapshotOnTransientFailureAndClearsOnAuthFailure() {
        let observed = Date()
        let snapshot = OpenCodeGoQuotaSnapshot(
            observedAt: observed,
            rolling: .init(window: .rolling, status: "ok", usedPercent: 10, resetAt: observed.addingTimeInterval(3600)),
            weekly: .init(window: .weekly, status: "ok", usedPercent: 25, resetAt: observed.addingTimeInterval(86400)),
            monthly: .init(window: .monthly, status: "ok", usedPercent: 40, resetAt: observed.addingTimeInterval(864000))
        )
        let ready = OpenCodeGoQuotaStore.State.ready(snapshot)

        let retrying = ready.afterFailure(.timedOut, at: observed.addingTimeInterval(60))
        XCTAssertEqual(retrying, .retrying(snapshot, .timedOut))
        XCTAssertEqual(retrying.visibleSnapshot(at: observed.addingTimeInterval(120)), snapshot)
        XCTAssertNil(retrying.visibleSnapshot(at: observed.addingTimeInterval(301)))

        let unauthorized = ready.afterFailure(.unauthorized, at: observed.addingTimeInterval(60))
        XCTAssertEqual(unauthorized, .unavailable(.unauthorized))
        XCTAssertNil(unauthorized.visibleSnapshot(at: observed.addingTimeInterval(60)))
    }
}
