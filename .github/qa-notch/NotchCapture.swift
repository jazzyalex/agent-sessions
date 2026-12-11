
import AppKit

extension OpenCodeHUDGroupTests {
    func testNativeNotchRendersLateQuotaRows() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["AS_NOTCH_QA_DIR"])
        let evidence = URL(fileURLWithPath: path, isDirectory: true)
        let files = FileManager.default
        let defaults = UserDefaults.standard
        let preferences: [String: Any] = [
            PreferencesKey.Agents.antigravityEnabled: true,
            PreferencesKey.antigravityUsageEnabled: true,
            AntigravityCLISettings.Keys.binaryOverride: evidence.appendingPathComponent("agy").path,
            PreferencesKey.Agents.codexEnabled: true,
            PreferencesKey.codexUsageEnabled: true,
            PreferencesKey.claudeUsageEnabled: false,
            PreferencesKey.quotaMeterHiddenProviders: "[]"
        ]
        let previous = preferences.keys.reduce(into: [String: Any]()) { values, key in
            values[key] = defaults.object(forKey: key)
        }
        for (key, value) in preferences { defaults.set(value, forKey: key) }
        defer {
            for key in preferences.keys {
                if let old = previous[key] { defaults.set(old, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }

        print("Candidate \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "?"), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let display = try XCTUnwrap(NSScreen.main.flatMap(QuotaStripController.displayID))
        let controller = QuotaStripController(codexIndexer: SessionIndexer(),
                                              claudeIndexer: ClaudeSessionIndexer(),
                                              opencodeIndexer: OpenCodeSessionIndexer(),
                                              activeCodex: CodexActiveSessionsModel(),
                                              codexUsage: .shared,
                                              claudeUsage: .shared)
        controller.present(on: display)
        defer { controller.dismiss() }
        XCTAssertTrue(controller.isPresented)
        controller.peek(duration: 22)
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == QuotaStripController.windowIdentifier && $0.isVisible })
        let view = try XCTUnwrap(window.contentView)

        func capture(_ stage: String) throws -> CGFloat {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: evidence.appendingPathComponent(stage + ".png"))
            let height = window.frame.height
            print("\(stage) panel=\(Int(window.frame.width))x\(Int(height))")
            return height
        }

        let started = evidence.appendingPathComponent("request-started").path
        for _ in 0..<40 where !files.fileExists(atPath: started) {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertTrue(files.fileExists(atPath: started))
        try await Task.sleep(for: .milliseconds(500))
        let loading = try capture("01-quota-loading")
        try Data("ready".utf8).write(to: evidence.appendingPathComponent("send-quota"))
        for _ in 0..<35 where AntigravityQuotaStore.shared.state.visibleSnapshot(at: Date()) == nil {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(AntigravityQuotaStore.shared.state.visibleSnapshot(at: Date())?.groups.count, 2)
        try await Task.sleep(for: .milliseconds(800))
        let loaded = try capture("02-quota-loaded")
        XCTAssertGreaterThanOrEqual(loaded, loading + 12)
        defaults.set("[\"antigravity\"]", forKey: PreferencesKey.quotaMeterHiddenProviders)
        try await Task.sleep(for: .seconds(2))
        let hidden = try capture("03-provider-hidden")
        XCTAssertLessThanOrEqual(hidden, loaded - 12)
    }
}
