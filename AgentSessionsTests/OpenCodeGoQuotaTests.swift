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

    func testRateLimitedStatusOverridesContradictoryPercent() throws {
        let json = Data(#"{"usage":{"rolling":{"status":"rate-limited","percent":0,"resetsAt":"2030-01-01T15:00:00Z"}}}"#.utf8)
        let observed = try XCTUnwrap(ISO8601DateFormatter().date(from: "2030-01-01T12:00:00Z"))
        let meter = try XCTUnwrap(OpenCodeGoQuotaSnapshot.decode(json, observedAt: observed).rolling)

        XCTAssertEqual(meter.remainingFraction, 0)
        XCTAssertEqual(meter.compactPercentLabel(showUsed: false), "0%")
        XCTAssertEqual(meter.compactPercentLabel(showUsed: true), "100%")
        XCTAssertNotNil(meter.futureReset(at: observed))
    }

    @MainActor
    func testResetHidesOnlyExpiredWindowsAndPreservesUntouchedRollingWindow() {
        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        let boundary = observed.addingTimeInterval(10)
        let snapshot = OpenCodeGoQuotaSnapshot(
            observedAt: observed,
            rolling: .init(window: .rolling, status: "ok", usedPercent: 0, resetAt: boundary),
            weekly: .init(window: .weekly, status: "rate-limited", usedPercent: 100, resetAt: boundary),
            monthly: .init(window: .monthly, status: "ok", usedPercent: 30, resetAt: boundary.addingTimeInterval(30))
        )
        let retrying = OpenCodeGoQuotaStore.State.retrying(snapshot, .timedOut)
        XCTAssertEqual(snapshot.nextReset(after: observed), boundary)
        XCTAssertEqual(retrying.visibleSnapshot(at: observed), snapshot)
        let filtered = retrying.visibleSnapshot(at: boundary)
        XCTAssertNil(filtered?.weekly)
        XCTAssertEqual(filtered?.rolling, snapshot.rolling)
        XCTAssertEqual(filtered?.monthly, snapshot.monthly)
    }

    func testRejectsOutOfRangePercent() {
        let json = """
        { "usage": { "rolling": { "status": "ok", "percent": 105, "resetsAt": null } } }
        """.data(using: .utf8)!
        XCTAssertThrowsError(try OpenCodeGoQuotaSnapshot.decode(json, observedAt: Date()))
    }

    // MARK: - Credential resolution (synthetic keys only)

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("oc-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    private func writeAuth(_ json: String, at relativePath: String, in home: URL) throws {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try json.write(to: url, atomically: true, encoding: .utf8)
    }

    func testAuthResolverReadsOpenCodeGoKeyFromAuthJson() throws {
        let home = try makeHome()
        try writeAuth(#"{"opencode-go":{"type":"api","key":"sk-synthetic-go-file"}}"#,
                      at: ".local/share/opencode/auth.json", in: home)

        let credential = OpenCodeGoAuthResolver.resolveCredential(environment: [:], homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-go-file")
        XCTAssertEqual(credential?.isGoSpecific, true)
    }

    func testGoEnvironmentKeyWinsOverEverything() throws {
        let home = try makeHome()
        try writeAuth(#"{"opencode-go":{"type":"api","key":"sk-synthetic-go-file"}}"#,
                      at: ".local/share/opencode/auth.json", in: home)
        let env = ["OPENCODE_GO_API_KEY": "sk-synthetic-go-env", "OPENCODE_API_KEY": "sk-synthetic-generic-env"]

        let credential = OpenCodeGoAuthResolver.resolveCredential(environment: env, homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-go-env")
        XCTAssertEqual(credential?.source, .environment("OPENCODE_GO_API_KEY"))
    }

    func testStoredGoKeyWinsOverGenericEnvironmentKey() throws {
        let home = try makeHome()
        try writeAuth(#"{"opencode-go":{"type":"api","key":"sk-synthetic-go-file"}}"#,
                      at: ".config/opencode/auth.json", in: home)
        let env = ["OPENCODE_API_KEY": "sk-synthetic-generic-env"]

        let credential = OpenCodeGoAuthResolver.resolveCredential(environment: env, homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-go-file")
        XCTAssertEqual(credential?.isGoSpecific, true)
    }

    func testLaterGoEntryWinsOverEarlierGenericEntryAcrossFiles() throws {
        let home = try makeHome()
        // Data home is read before config home and ~/.opencode.
        try writeAuth(#"{"opencode":{"type":"api","key":"sk-synthetic-generic-data"}}"#,
                      at: ".local/share/opencode/auth.json", in: home)
        try writeAuth(#"{"opencode-go":{"type":"api","key":"sk-synthetic-go-legacy"}}"#,
                      at: ".opencode/auth.json", in: home)

        let credential = OpenCodeGoAuthResolver.resolveCredential(environment: [:], homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-go-legacy")
        XCTAssertEqual(credential?.source,
                       .authFile(home.appendingPathComponent(".opencode/auth.json"), providerKey: "opencode-go"))
    }

    func testGenericEnvironmentKeyWinsOverGenericStoredKey() throws {
        let home = try makeHome()
        try writeAuth(#"{"opencode":{"type":"api","key":"sk-synthetic-generic-file"}}"#,
                      at: ".local/share/opencode/auth.json", in: home)

        let credential = OpenCodeGoAuthResolver.resolveCredential(
            environment: ["OPENCODE_API_KEY": "sk-synthetic-generic-env"], homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-generic-env")
        XCTAssertEqual(credential?.isGoSpecific, false)

        let fileOnly = OpenCodeGoAuthResolver.resolveCredential(environment: [:], homeDirectory: home)
        XCTAssertEqual(fileOnly?.token, "sk-synthetic-generic-file")
    }

    func testUnsupportedCredentialTypesAreIgnored() throws {
        let home = try makeHome()
        try writeAuth(#"""
        {
          "opencode-go": {"type":"oauth","access":"synthetic-access","refresh":"synthetic-refresh","expires":1},
          "opencode": {"type":"api","key":"sk-synthetic-generic-file"}
        }
        """#, at: ".local/share/opencode/auth.json", in: home)
        try writeAuth(#"""
        {
          "opencode-go": "sk-synthetic-bare-string",
          "opencode": {"key":"sk-synthetic-untyped"}
        }
        """#, at: ".config/opencode/auth.json", in: home)
        try writeAuth(#"{"opencode-go":{"type":"wellknown","key":"k","token":"synthetic-wellknown"}}"#,
                      at: ".opencode/auth.json", in: home)

        let credential = OpenCodeGoAuthResolver.resolveCredential(environment: [:], homeDirectory: home)
        XCTAssertEqual(credential?.token, "sk-synthetic-generic-file")
        XCTAssertEqual(credential?.isGoSpecific, false)
    }

    func testNoSupportedCredentialResolvesNil() throws {
        let home = try makeHome()
        try writeAuth(#"{"opencode-go":{"type":"oauth","access":"synthetic-access"},"opencode":{"type":"api","key":"  "}}"#,
                      at: ".local/share/opencode/auth.json", in: home)
        XCTAssertNil(OpenCodeGoAuthResolver.resolveCredential(environment: ["OPENCODE_API_KEY": " "], homeDirectory: home))
    }

    func testFingerprintIdentifiesCredentialWithoutEmbeddingIt() {
        let a = OpenCodeGoCredential(token: "sk-synthetic-a", source: .environment("OPENCODE_API_KEY"), isGoSpecific: false)
        let b = OpenCodeGoCredential(token: "sk-synthetic-b", source: .environment("OPENCODE_API_KEY"), isGoSpecific: false)
        XCTAssertNotEqual(a.fingerprint, b.fingerprint)
        XCTAssertFalse(a.fingerprint.contains("sk-synthetic-a"))
    }

    #if DEBUG
    func testLoopbackFixtureUsesOnlyItsDedicatedToken() throws {
        let home = try makeHome()
        let storedKey = "fixture-file"
        let environmentKey = "fixture-env"
        try writeAuth(#"{"opencode-go":{"type":"api","key":"fixture-file"}}"#,
                      at: ".local/share/opencode/auth.json", in: home)
        let fixtureURL = "http://127.0.0.1:8765/usage"
        let withoutToken = [
            "AS_TEST_OPENCODE_GO_USAGE_URL": fixtureURL,
            "OPENCODE_GO_API_KEY": environmentKey
        ]
        let probeWithoutToken = OpenCodeGoQuotaProbe(environment: { withoutToken }, homeDirectory: home)
        XCTAssertNil(probeWithoutToken.resolveCredential())
        XCTAssertNil(probeWithoutToken.request(token: environmentKey))
        XCTAssertNil(probeWithoutToken.request(token: storedKey))

        let fixtureValue = "fixture-local"
        let withToken = withoutToken.merging(["AS_TEST_OPENCODE_GO_USAGE_TOKEN": fixtureValue]) { _, new in new }
        let probeWithToken = OpenCodeGoQuotaProbe(environment: { withToken }, homeDirectory: home)
        let credential = try XCTUnwrap(probeWithToken.resolveCredential())
        XCTAssertEqual(credential.token, fixtureValue)
        let request = try XCTUnwrap(probeWithToken.request(token: credential.token))
        XCTAssertEqual(request.url?.absoluteString, fixtureURL)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fixtureValue)")
        XCTAssertNil(probeWithToken.request(token: environmentKey))
        XCTAssertNil(probeWithToken.request(token: storedKey))
    }
    #endif

    func testQuotaSessionDisablesStorageAndRejectsRedirects() async throws {
        let session = OpenCodeGoQuotaProbe.session
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertNil(session.configuration.urlCredentialStorage)

        let endpoint = URL(string: "https://quota.example.invalid/usage")!
        let task = session.dataTask(with: endpoint)
        defer { task.cancel() }
        let delegate = try XCTUnwrap(session.delegate as? URLSessionTaskDelegate)
        for destination in [endpoint.appendingPathComponent("redirect"), URL(string: "https://example.invalid/")!] {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: endpoint, statusCode: 307, httpVersion: nil,
                headerFields: ["Location": destination.absoluteString]
            ))
            var redirect = URLRequest(url: destination)
            redirect.setValue("Bearer synthetic-redirect-token", forHTTPHeaderField: "Authorization")
            let decision = expectation(description: "Redirect decision")
            delegate.urlSession?(session, task: task, willPerformHTTPRedirection: response,
                                 newRequest: redirect) { request in
                XCTAssertNil(request)
                decision.fulfill()
            }
            await fulfillment(of: [decision], timeout: 1)
        }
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

    // MARK: - Store: credential binding and request fencing (synthetic responses only)

    private static func snapshot(rolling: Int, weekly: Int = 20, monthly: Int = 30) -> OpenCodeGoQuotaSnapshot {
        let observed = Date()
        return OpenCodeGoQuotaSnapshot(
            observedAt: observed,
            rolling: .init(window: .rolling, status: "ok", usedPercent: rolling, resetAt: observed.addingTimeInterval(3600)),
            weekly: .init(window: .weekly, status: "ok", usedPercent: weekly, resetAt: observed.addingTimeInterval(86_400)),
            monthly: .init(window: .monthly, status: "ok", usedPercent: monthly, resetAt: observed.addingTimeInterval(864_000))
        )
    }

    private static func credential(_ token: String) -> OpenCodeGoCredential {
        OpenCodeGoCredential(token: token, source: .environment("OPENCODE_GO_API_KEY"), isGoSpecific: true)
    }

    @MainActor
    private final class Harness {
        typealias Response = Result<OpenCodeGoQuotaSnapshot, OpenCodeGoQuotaError>
        struct Call {
            let token: String
            let continuation: CheckedContinuation<Response, Never>
        }

        var credential: OpenCodeGoCredential?
        var calls: [Call] = []
        var cancelledTokens: [String] = []
        var onFetch: (() -> Void)?
        var beforeResolve: (() async -> Void)?
        lazy var store = OpenCodeGoQuotaStore(
            resolveCredential: { [unowned self] in
                await self.beforeResolve?()
                return self.credential
            },
            fetch: { [unowned self] token in await self.fetch(token) }
        )

        init(credential: OpenCodeGoCredential?) {
            self.credential = credential
        }

        func fetch(_ token: String) async -> Response {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    calls.append(Call(token: token, continuation: continuation))
                    onFetch?()
                }
            } onCancel: {
                Task { @MainActor in self.cancelledTokens.append(token) }
            }
        }

        func waitForCalls(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
            for _ in 0..<1_000 where calls.count < count {
                await Task.yield()
            }
            XCTAssertEqual(calls.count, count, "expected \(count) fetches", file: file, line: line)
        }

        func settle() async {
            for _ in 0..<50 { await Task.yield() }
        }
    }

    @MainActor
    func testResetBoundaryStartsRefreshWithoutWaitingForPoll() async throws {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let first = try XCTUnwrap(harness.calls.first)
        let observed = Date()
        let boundary = observed.addingTimeInterval(0.2)
        let snapshot = OpenCodeGoQuotaSnapshot(
            observedAt: observed,
            rolling: .init(window: .rolling, status: "rate-limited", usedPercent: 100, resetAt: boundary),
            weekly: nil, monthly: nil
        )
        let refreshed = expectation(description: "request at quota reset")
        harness.onFetch = { refreshed.fulfill() }
        first.continuation.resume(returning: .success(snapshot))

        await fulfillment(of: [refreshed], timeout: 3)
        harness.onFetch = nil
        XCTAssertNil(harness.store.state.visibleSnapshot(at: Date()))
        let second = try XCTUnwrap(harness.calls.dropFirst().first)
        second.continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
    }

    @MainActor
    func testFirstReadCrossingResetImmediatelyRechecksExpiredResponse() async throws {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let first = try XCTUnwrap(harness.calls.first)
        let boundary = Date().addingTimeInterval(0.2)
        try await Task.sleep(for: .seconds(0.25))
        let stale = OpenCodeGoQuotaSnapshot(
            observedAt: Date(),
            rolling: .init(window: .rolling, status: "rate-limited", usedPercent: 100, resetAt: boundary),
            weekly: nil, monthly: nil
        )

        first.continuation.resume(returning: .success(stale))
        await harness.waitForCalls(2)
        XCTAssertNil(harness.store.state.visibleSnapshot(at: Date()))
        let retry = try XCTUnwrap(harness.calls.dropFirst().first)
        retry.continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
    }

    @MainActor
    func testStaleOrTimedOutPreResetRequestGetsBoundaryRefresh() async throws {
        try await checkBoundaryRefresh(deliverStaleReading: true)
        try await checkBoundaryRefresh(deliverStaleReading: false)
    }

    @MainActor
    private func checkBoundaryRefresh(deliverStaleReading: Bool) async throws {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let initial = try XCTUnwrap(harness.calls.first)
        let observed = Date()
        let boundary = observed.addingTimeInterval(0.5)
        let snapshot = OpenCodeGoQuotaSnapshot(
            observedAt: observed,
            rolling: .init(window: .rolling, status: "rate-limited", usedPercent: 100, resetAt: boundary),
            weekly: nil, monthly: nil
        )
        initial.continuation.resume(returning: .success(snapshot))
        await harness.settle()
        harness.store.refresh()
        await harness.waitForCalls(2)
        let preReset = try XCTUnwrap(harness.calls.dropFirst().first)
        try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow) + 0.05))

        preReset.continuation.resume(returning: deliverStaleReading ? .success(snapshot) : .failure(.timedOut))
        await harness.waitForCalls(3)
        XCTAssertNil(harness.store.state.visibleSnapshot(at: Date()))
        let postReset = try XCTUnwrap(harness.calls.dropFirst(2).first)
        postReset.continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
    }

    @MainActor
    func testManualRefreshJoinsRunningCredentialCheckAfterTerminalError() async throws {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let first = try XCTUnwrap(harness.calls.first)
        first.continuation.resume(returning: .failure(.unauthorized))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .unavailable(.unauthorized))

        let checking = expectation(description: "periodic credential check running")
        var resumeCheck: CheckedContinuation<Void, Never>?
        harness.beforeResolve = {
            await withCheckedContinuation { continuation in
                resumeCheck = continuation
                checking.fulfill()
            }
        }
        harness.store.pollTick()
        await fulfillment(of: [checking], timeout: 2)
        harness.store.refresh()
        harness.beforeResolve = nil
        resumeCheck?.resume()
        await harness.waitForCalls(2)
        let retry = try XCTUnwrap(harness.calls.dropFirst().first)
        retry.continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
    }

    @MainActor
    func testManualRefreshJoinsCredentialCheckOnReopenWithFreshReading() async throws {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let first = try XCTUnwrap(harness.calls.first)
        first.continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
        harness.store.setDemand(surface, enabled: false)

        let checking = expectation(description: "reopen credential check running")
        var resumeCheck: CheckedContinuation<Void, Never>?
        harness.beforeResolve = {
            await withCheckedContinuation { continuation in
                resumeCheck = continuation
                checking.fulfill()
            }
        }
        harness.store.setDemand(surface, enabled: true)
        await fulfillment(of: [checking], timeout: 2)
        harness.store.refresh()
        harness.beforeResolve = nil
        resumeCheck?.resume()
        await harness.waitForCalls(2)
        let retry = try XCTUnwrap(harness.calls.dropFirst().first)
        retry.continuation.resume(returning: .success(Self.snapshot(rolling: 20)))
        await harness.settle()
    }

    @MainActor
    func testClosingBeforeQueuedWorkStartsNeverInvokesFetcher() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()

        harness.store.setDemand(surface, enabled: true)
        harness.store.setDemand(surface, enabled: false)
        await harness.settle()

        XCTAssertTrue(harness.calls.isEmpty)
        XCTAssertFalse(harness.store.credentialVerified)
    }

    @MainActor
    func testChangedCredentialClearsCachedSnapshotWhenTrackingResumes() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        let snapshotA = Self.snapshot(rolling: 10)

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        XCTAssertEqual(harness.calls[0].token, "sk-synthetic-account-a")
        harness.calls[0].continuation.resume(returning: .success(snapshotA))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(snapshotA))

        harness.store.setDemand(surface, enabled: false)
        harness.credential = Self.credential("sk-synthetic-account-b")
        harness.store.setDemand(surface, enabled: true)

        XCTAssertFalse(harness.store.credentialVerified)
        await harness.waitForCalls(2)
        XCTAssertEqual(harness.store.state, .loading)
        XCTAssertNil(harness.store.state.visibleSnapshot(at: Date()))
        XCTAssertEqual(harness.calls[1].token, "sk-synthetic-account-b")
        harness.calls[1].continuation.resume(returning: .success(Self.snapshot(rolling: 70)))
        await harness.settle()
    }

    @MainActor
    func testSameCredentialReusesFreshSnapshotWhenTrackingResumes() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        let snapshotA = Self.snapshot(rolling: 10)

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        harness.calls[0].continuation.resume(returning: .success(snapshotA))
        await harness.settle()

        harness.store.setDemand(surface, enabled: false)
        harness.store.setDemand(surface, enabled: true)
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(snapshotA))
        XCTAssertEqual(harness.calls.count, 1)
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testRemovedCredentialClearsCachedSnapshot() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        harness.calls[0].continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()

        harness.store.setDemand(surface, enabled: false)
        harness.credential = nil
        harness.store.setDemand(surface, enabled: true)

        await harness.settle()
        XCTAssertEqual(harness.store.state, .unavailable(.missingKey))
        XCTAssertEqual(harness.calls.count, 1)
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testRemovingLastDemandCancelsInFlightRequestAndDropsItsResponse() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let first = UUID()
        let second = UUID()

        harness.store.setDemand(first, enabled: true)
        harness.store.setDemand(second, enabled: true)
        await harness.waitForCalls(1)

        harness.store.setDemand(first, enabled: false)
        XCTAssertTrue(harness.store.isRequestInFlight, "another surface still wants the quota")

        harness.store.setDemand(second, enabled: false)
        XCTAssertFalse(harness.store.isRequestInFlight)
        XCTAssertFalse(harness.store.refreshing)
        await harness.settle()
        XCTAssertEqual(harness.cancelledTokens, ["sk-synthetic-account-a"])

        harness.credential = Self.credential("sk-synthetic-account-b")
        harness.store.setDemand(first, enabled: true)
        await harness.waitForCalls(2)

        // The cancelled request answers late with the previous account's balance.
        harness.calls[0].continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .loading)
        XCTAssertTrue(harness.store.isRequestInFlight, "a stale response must not end the current request")

        let snapshotB = Self.snapshot(rolling: 80)
        harness.calls[1].continuation.resume(returning: .success(snapshotB))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(snapshotB))
        harness.store.setDemand(first, enabled: false)
    }

    @MainActor
    func testCredentialChangeDuringRequestCancelsItAndStartsANewOne() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)

        harness.credential = Self.credential("sk-synthetic-account-b")
        harness.store.pollTick()
        await harness.waitForCalls(2)
        XCTAssertEqual(harness.calls[1].token, "sk-synthetic-account-b")
        await harness.settle()
        XCTAssertEqual(harness.cancelledTokens, ["sk-synthetic-account-a"])

        harness.calls[0].continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .loading)

        harness.calls[1].continuation.resume(returning: .failure(.timedOut))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .unavailable(.timedOut))
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testReplacementBeforeCompletionClearsOldReadingAndFetchesWithoutPoll() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        defer { harness.store.setDemand(surface, enabled: false) }
        await harness.waitForCalls(1)
        let oldReading = Self.snapshot(rolling: 10)
        harness.calls[0].continuation.resume(returning: .success(oldReading))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(oldReading))

        harness.store.refresh()
        await harness.waitForCalls(2)
        harness.credential = Self.credential("sk-synthetic-account-b")
        harness.calls[1].continuation.resume(returning: .success(Self.snapshot(rolling: 20)))

        await harness.waitForCalls(3)
        XCTAssertEqual(harness.store.state, .loading)
        guard harness.calls.count == 3 else { return }
        XCTAssertEqual(harness.calls[2].token, "sk-synthetic-account-b")
        let newReading = Self.snapshot(rolling: 80)
        harness.calls[2].continuation.resume(returning: .success(newReading))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(newReading))
    }

    @MainActor
    func testRemovalBeforeCompletionClearsOldReadingWithoutPoll() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        let oldReading = Self.snapshot(rolling: 10)
        harness.calls[0].continuation.resume(returning: .success(oldReading))
        await harness.settle()
        XCTAssertEqual(harness.store.state, .ready(oldReading))

        harness.store.refresh()
        await harness.waitForCalls(2)
        harness.credential = nil
        harness.calls[1].continuation.resume(returning: .success(Self.snapshot(rolling: 20)))

        await harness.settle()
        XCTAssertEqual(harness.store.state, .unavailable(.missingKey))
        XCTAssertNil(harness.store.boundFingerprint)
        XCTAssertFalse(harness.store.isRequestInFlight)
        XCTAssertEqual(harness.calls.count, 2)
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testTransientFailureAfterCredentialChangeDoesNotShowPreviousBalance() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        harness.calls[0].continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()

        harness.credential = Self.credential("sk-synthetic-account-b")
        harness.store.pollTick()
        await harness.waitForCalls(2)
        XCTAssertEqual(harness.store.state, .loading)
        harness.calls[1].continuation.resume(returning: .failure(.transientRequestFailed))
        await harness.settle()

        XCTAssertEqual(harness.store.state, .unavailable(.transientRequestFailed))
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testTransientFailureKeepsSnapshotForSameCredential() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()
        let snapshotA = Self.snapshot(rolling: 10)

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        harness.calls[0].continuation.resume(returning: .success(snapshotA))
        await harness.settle()

        harness.store.refresh()
        await harness.waitForCalls(2)
        harness.calls[1].continuation.resume(returning: .failure(.timedOut))
        await harness.settle()

        XCTAssertEqual(harness.store.state, .retrying(snapshotA, .timedOut))
        harness.store.setDemand(surface, enabled: false)
    }

    @MainActor
    func testResetClearsSnapshotAndCredentialBinding() async {
        let harness = Harness(credential: Self.credential("sk-synthetic-account-a"))
        let surface = UUID()

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(1)
        harness.calls[0].continuation.resume(returning: .success(Self.snapshot(rolling: 10)))
        await harness.settle()

        harness.store.setDemand(surface, enabled: false)
        harness.store.reset()
        XCTAssertEqual(harness.store.state, .loading)
        XCTAssertNil(harness.store.boundFingerprint)

        harness.store.setDemand(surface, enabled: true)
        await harness.waitForCalls(2)
        harness.calls[1].continuation.resume(returning: .success(Self.snapshot(rolling: 15)))
        await harness.settle()
        harness.store.setDemand(surface, enabled: false)
    }
}
