// AgentSessionsTests/AntigravityResumeTypesTests.swift
import XCTest
@testable import AgentSessions

final class AntigravityResumeTypesTests: XCTestCase {
    func testConversationIDFromNewNestedPath() {
        let url = URL(fileURLWithPath: "/h/.gemini/antigravity-cli/brain/abc-123/.system_generated/logs/transcript.jsonl")
        XCTAssertEqual(AntigravitySessionIDHelper.conversationID(fromArtifactURL: url), "abc-123")
    }
    func testConversationIDFromLegacyMarkdownPath() {
        let url = URL(fileURLWithPath: "/h/.gemini/antigravity/brain/def-456/task.md")
        XCTAssertEqual(AntigravitySessionIDHelper.conversationID(fromArtifactURL: url), "def-456")
    }

    func testDesktopAndCLIUseTheirRecordedSurface() {
        let desktop = session(id: "desktop-id#artifact", path: "/custom/desktop/task.md", surface: .desktop)
        XCTAssertTrue(AntigravitySessionIDHelper.isDesktop(desktop))
        XCTAssertFalse(AntigravitySessionIDHelper.isCLI(desktop))
        XCTAssertEqual(AntigravitySessionIDHelper.deriveSessionID(from: desktop), "desktop-id")

        let cli = session(id: "cli-id", path: "/custom/cli/transcript.jsonl", surface: .cli)
        XCTAssertTrue(AntigravitySessionIDHelper.isCLI(cli))
        XCTAssertFalse(AntigravitySessionIDHelper.isDesktop(cli))
        XCTAssertEqual(AntigravitySessionIDHelper.deriveSessionID(from: cli), "cli-id")
    }

    func testMissingStoredIDDoesNotGuessFromFilePath() {
        let cli = session(id: "", path: "/home/.gemini/antigravity-cli/brain/name/transcript.jsonl", surface: nil)
        XCTAssertTrue(AntigravitySessionIDHelper.isCLI(cli))
        XCTAssertNil(AntigravitySessionIDHelper.deriveSessionID(from: cli))
    }

    @MainActor
    func testExactResumeWithoutIDDoesNotProbeOrContinue() async {
        let coordinator = AntigravityResumeCoordinator(
            env: AntigravityCLIEnvironment(), builder: AntigravityResumeCommandBuilder(),
            launcher: AntigravityTerminalLauncher()
        )
        let result = await coordinator.resumeInTerminal(
            input: AntigravityResumeInput(sessionID: nil, workingDirectory: nil, binaryOverride: nil),
            dryRun: true
        )
        XCTAssertFalse(result.launched)
        XCTAssertNil(result.command)
        XCTAssertNotNil(result.error)
        guard case .none = result.strategy else { return XCTFail("Missing ID must leave the strategy unset") }
    }

    private func session(id: String, path: String, surface: SessionSurface?) -> Session {
        Session(id: id, source: .antigravity, startTime: nil, endTime: nil, model: nil,
                filePath: path, eventCount: 0, events: [], surface: surface)
    }
}
