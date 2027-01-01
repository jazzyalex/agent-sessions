import XCTest
@testable import AgentSessions

final class Stage0GoldenFixturesTests: XCTestCase {
    private func decodedRaw(_ event: SessionEvent) -> String {
        let data = Data(base64Encoded: event.rawJSON) ?? Data(event.rawJSON.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Format-drift guard. Each row names a fixture, a marker unique to one record family,
    /// and the event kind every matching event must have (nil: the records produce no
    /// events). A row fails when the fixture loses the record or the parser changes its
    /// kind. Format sweeps add a row here when a new record's kind matters to the user;
    /// a field the parser only has to tolerate needs no row — the fixture covers it.
    func testDriftRecordsParseAsTheirExpectedKind() throws {
        let codex = "agents/codex/small.jsonl", claude = "agents/claude/small.jsonl"
        let claudeDrift = "agents/claude/schema_drift.jsonl"
        let copilot = "agents/copilot/small.jsonl", copilotDrift = "agents/copilot/schema_drift.jsonl"
        let antigravity = "agents/antigravity/cli_small.jsonl"
        let rows: [(path: String, marker: String, kind: SessionEventKind?, why: String)] = [
            // Codex
            (codex, "\"type\":\"realtime_item\"", .meta, "realtime markers (0.167) are not messages"),
            (codex, #""type":"response_item","payload":{"type":"message","encrypted_content":"[trimmed for fixture]","status""#, .assistant, "an encrypted reply (0.167) still reads as a reply"),
            (codex, "\"call-enc-1\"", .tool_call, "a function_call with encrypted_content (0.164) stays a tool call"),
            (codex, "\"type\":\"world_state\"", .meta, "world_state snapshots (0.144, object model 0.164) are not messages"),
            (codex, "\"type\":\"raw_response_completed\"", .meta, "response accounting remains metadata"),
            (codex, "\"type\":\"item_completed\"", .meta, "item_completed lifecycle (0.151) is not a prompt"),
            (codex, "\"dynamic_tools\"", .meta, "compaction resume metadata is not a prompt or tool call"),
            (codex, "\"configuration_update\"", .meta, "a mid-session effort change is not a prompt"),
            (codex, "msg-meta-1", .meta, "a developer message with provenance is not a user prompt"),
            (codex, "\"assistant_messages\"", .meta, "retained-context snapshots do not replay messages"),
            // Claude
            (claude, "\"type\":\"session-owner\"", .meta, "account and organization ids (2.1.319) never render"),
            (claude, "\"type\":\"tools-used\"", .meta, "the tools-used summary (2.1.311) is not a tool call"),
            (claude, "\"refusedMessageId\"", .meta, "a classifier-stop notice (2.1.304) is not a user prompt"),
            (claude, "\"type\":\"artifact-autoreact-ledger\"", .meta, "artifact ledgers (2.1.251) are not messages"),
            (claude, "\"type\":\"artifact-comment-monitor\"", .meta, "artifact monitors (2.1.251) are not messages"),
            (claude, "\"type\":\"api-request", nil, "request-log records (2.1.303) produce no events"),
            (claude, "\"type\":\"api-request-route\"", nil, "routing and credential metadata belongs to the skipped request-log family"),
            (claude, "\"type\":\"denial-counts\"", .meta, "denial counters are metadata"),
            (claude, "\"type\":\"call-started\"", .meta, "tool lifecycle records stay out of the transcript"),
            (claude, "\"type\":\"curious-sprout\"", .meta, "account setup records stay out of the transcript"),
            (claude, "\"savedCopyFraming\"", .meta, "saved file framing remains attachment metadata"),
            (claude, "\"critical_system_reminder\"", .meta, "critical system reminders stay out of the user transcript"),
            (claude, "\"subagent_file_changes\"", .meta, "subagent file-change summaries remain system metadata"),
            (claude, "\"type\":\"data-flow-records\"", .meta, "data flow records are metadata"),
            (claude, "\"type\":\"data-flow-incomplete\"", .meta, "incomplete data flow markers are metadata"),
            (claude, "\"type\":\"derived-from\"", .meta, "session provenance is metadata"),
            (claudeDrift, "\"type\":\"attachment\"", .meta, "attachments are metadata"),
            (claudeDrift, "\"type\":\"permission-mode\"", .meta, "permission-mode markers are metadata"),
            (claudeDrift, "\"type\":\"mode\"", .meta, "mode markers (2.1.211) are never blank events"),
            (claudeDrift, "\"subtype\":\"stop_hook_summary\"", .meta, "stop-hook summaries are metadata"),
            // Copilot
            (copilot, "\"type\":\"instruction.update\"", .meta, "runtime instructions (1.0.107) are not user prompts"),
            (copilot, "\"type\":\"session.context_changed\"", .meta, "context changes are metadata"),
            (copilot, "\"type\":\"session.tool_baseline\"", .meta, "the available tool list records no calls"),
            (copilotDrift, "\"type\":\"session.shutdown\"", .meta, "shutdown summaries are metadata"),
            (copilotDrift, "\"type\":\"session.auto_mode_resolved\"", .meta, "auto-model selection (1.0.65) is metadata"),
            (copilotDrift, "\"type\":\"session.usage_checkpoint\"", .meta, "usage checkpoints (1.0.65) are metadata"),
            (antigravity, "\"type\":\"ERROR_MESSAGE\"", .meta, "system errors are metadata"),
        ]
        var parsed: [String: Session] = [:]
        for row in rows {
            let url = FixturePaths.stage0FixtureURL(row.path)
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.contains(row.marker), "\(row.path) lost its \(row.marker) record")
            if parsed[row.path] == nil {
                if row.path == antigravity {
                    parsed[row.path] = AntigravitySessionParser.parseFileFull(at: url)
                } else if row.path.contains("/codex/") {
                    parsed[row.path] = SessionIndexer().parseFileFull(at: url)
                } else if row.path.contains("/claude/") {
                    parsed[row.path] = ClaudeSessionParser.parseFileFull(at: url)
                } else {
                    parsed[row.path] = CopilotSessionParser.parseFileFull(at: url)
                }
            }
            let full = try XCTUnwrap(parsed[row.path], row.path)
            let events = full.events.filter { decodedRaw($0).contains(row.marker) }
            if let kind = row.kind {
                XCTAssertFalse(events.isEmpty, "\(row.marker) produced no events: \(row.why)")
                XCTAssertTrue(events.allSatisfy { $0.kind == kind }, "\(row.marker): \(row.why)")
            } else {
                XCTAssertTrue(events.isEmpty, "\(row.marker): \(row.why)")
            }
        }
    }

    func testCodexSmallPreviewAndFull() throws {
        let url = FixturePaths.stage0FixtureURL("agents/codex/small.jsonl")
        let idx = SessionIndexer()

        guard let preview = idx.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(preview.source, .codex)
        XCTAssertTrue(preview.events.isEmpty)
        XCTAssertGreaterThan(preview.eventCount, 0)
        XCTAssertEqual(preview.cwd, "/tmp/repo")
        XCTAssertFalse(preview.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        guard let full = idx.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.source, .codex)
        XCTAssertFalse(full.events.isEmpty)
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_call }))
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_result }))
    }

    func testCodexLargeAndSchemaDriftParses() throws {
        let idx = SessionIndexer()

        for name in ["agents/codex/large.jsonl", "agents/codex/schema_drift.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = idx.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertTrue(preview.events.isEmpty, "preview should stay lightweight: \(name)")
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = idx.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertFalse(full.events.isEmpty, "full parse should have events: \(name)")
        }
    }

    func testClaudeSmallPreviewAndFull() throws {
        let url = FixturePaths.stage0FixtureURL("agents/claude/small.jsonl")
        guard let preview = ClaudeSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(preview.source, .claude)
        XCTAssertTrue(preview.events.isEmpty)
        XCTAssertGreaterThan(preview.eventCount, 0)

        guard let full = ClaudeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.source, .claude)
        XCTAssertFalse(full.events.isEmpty)
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_call }))
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_result }))
        XCTAssertTrue(full.events.contains(where: { $0.kind == .meta }))
    }

    func testClaudeAITitleIsRowTitleFallback() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AgentSessions-Claude-AITitle-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("session.jsonl")
        try """
        {"type":"system","sessionId":"ses_ai_title","uuid":"s1","timestamp":"2026-04-29T21:00:00.000Z","cwd":"/tmp","version":"2.1.123"}
        {"type":"agent-name","sessionId":"ses_ai_title","agentName":"Claude Code"}
        {"type":"ai-title","sessionId":"ses_ai_title","aiTitle":"Generated concise title"}
        {"type":"user","sessionId":"ses_ai_title","uuid":"u1","timestamp":"2026-04-29T21:00:01.000Z","message":{"role":"user","content":"This is a much longer prompt"}}
        {"type":"assistant","sessionId":"ses_ai_title","uuid":"a1","timestamp":"2026-04-29T21:00:02.000Z","message":{"role":"assistant","content":"Done."}}
        """.write(to: url, atomically: true, encoding: .utf8)

        guard let preview = ClaudeSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(preview.listTitle, "Generated concise title")
        XCTAssertNil(preview.customTitle)

        guard let full = ClaudeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.listTitle, "Generated concise title")
        XCTAssertNil(full.customTitle)
    }

    func testClaudeLargeAndSchemaDriftParses() throws {
        for name in ["agents/claude/large.jsonl", "agents/claude/schema_drift.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = ClaudeSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = ClaudeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testClaudeSubagentFixtureDetectsParent() throws {
        // Authentic subagent transcript at .../<parentUUID>/subagents/agent-<id>.jsonl.
        // Exercises the otherwise-untested ClaudeSessionParser.detectSubagentInfo
        // path-detection, and pins the additive agentId/attributionAgent keys that
        // Claude subagent transcripts carry (where they actually occur, vs the main
        // session fixture).
        let child = "agents/claude/subagent/0a1b2c3d-4e5f-4061-8071-2a3b4c5d6e7f/subagents/agent-a0ad4f44468bdf20d.jsonl"
        let url = FixturePaths.stage0FixtureURL(child)
        guard let full = ClaudeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.source, .claude)
        XCTAssertFalse(full.events.isEmpty)
        // Path-based parent detection + agent type from the adjacent .meta.json sidecar.
        XCTAssertEqual(full.parentSessionID, "0a1b2c3d-4e5f-4061-8071-2a3b4c5d6e7f")
        XCTAssertEqual(full.subagentType, "general-purpose")
        // Additive subagent keys survive parsing (Claude stores rawJSON base64-encoded).
        func rawContains(_ needle: String) -> Bool {
            full.events.contains { event in
                guard let data = Data(base64Encoded: event.rawJSON),
                      let decoded = String(data: data, encoding: .utf8) else { return false }
                return decoded.contains(needle)
            }
        }
        XCTAssertTrue(rawContains("attributionAgent"), "attributionAgent key should survive parsing")
        XCTAssertTrue(rawContains("a0ad4f44468bdf20d"), "agentId value should survive parsing")
    }

    func testCopilotSmallPreviewAndFull() throws {
        let url = FixturePaths.stage0FixtureURL("agents/copilot/small.jsonl")
        guard let preview = CopilotSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(preview.source, .copilot)
        XCTAssertTrue(preview.events.isEmpty)
        XCTAssertGreaterThan(preview.eventCount, 0)
        XCTAssertEqual(preview.id, "copilot_stage0_small")
        XCTAssertEqual(preview.model, "gpt-5-mini")
        XCTAssertEqual(preview.cwd, "/tmp/repo")

        guard let full = CopilotSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.source, .copilot)
        XCTAssertFalse(full.events.isEmpty)
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_call }))
        XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_result }))

        let decodedRawEvents = full.events.compactMap { event -> String? in
            guard let data = Data(base64Encoded: event.rawJSON) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        for key in [
            "responsesReasoning", "initialEffort", "contentBlocks", "reasoningBlocks",
            "encrypted_content", "summary", "toolTitle",
        ] {
            XCTAssertTrue(decodedRawEvents.contains { $0.contains("\"\(key)\"") },
                          "Copilot 1.0.89 \(key) field should survive parsing")
        }
        XCTAssertTrue(decodedRawEvents.contains { $0.contains("\"session.usage_record\"") && $0.contains("\"cachePolicyTtlSeconds\":0") },
                      "Copilot 1.0.104 usage.cachePolicyTtlSeconds should survive parsing")
    }

    func testCopilotLargeAndSchemaDriftParses() throws {
        for name in ["agents/copilot/large.jsonl", "agents/copilot/schema_drift.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = CopilotSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = CopilotSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testCopilotSubdirLayoutV1Parses() throws {
        // Exercises the v1.0.11+ storage layout: <uuid>/events.jsonl
        let name = "agents/copilot/subdir_v1/aaaabbbb-1111-2222-3333-ccccddddeeee/events.jsonl"
        let url = FixturePaths.stage0FixtureURL(name)
        guard let preview = CopilotSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(preview.source, .copilot)
        // Session ID should be the UUID directory name, not "events"
        XCTAssertEqual(preview.id, "aaaabbbb-1111-2222-3333-ccccddddeeee")
        XCTAssertGreaterThan(preview.eventCount, 0)

        guard let full = CopilotSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(full.source, .copilot)
        XCTAssertFalse(full.events.isEmpty)
    }

    func testDroidSessionStoreAndStreamJSONFixturesParse() throws {
        let paths = [
            "agents/droid/session_store_small.jsonl",
            "agents/droid/session_store_schema_drift.jsonl",
            "agents/droid/session_store_large.jsonl",
            "agents/droid/stream_json_small.jsonl",
            "agents/droid/stream_json_schema_drift.jsonl",
            "agents/droid/stream_json_large.jsonl"
        ]

        for name in paths {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = DroidSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertEqual(preview.source, .droid)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = DroidSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertEqual(full.source, .droid)
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testHermesFixturesParse() throws {
        for name in ["agents/hermes/small.json", "agents/hermes/large.json", "agents/hermes/schema_drift.json"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = HermesSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertEqual(preview.source, .hermes)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = HermesSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertEqual(full.source, .hermes)
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testCursorFixturesParse() throws {
        for name in ["agents/cursor/small.jsonl", "agents/cursor/large.jsonl", "agents/cursor/schema_drift.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = CursorSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertEqual(preview.source, .cursor)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = CursorSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertEqual(full.source, .cursor)
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testCursorRolelessTurnEndedErrorFixtureRenders() throws {
        let url = FixturePaths.stage0FixtureURL("agents/cursor/small.jsonl")
        guard let preview = CursorSessionParser.parseFile(at: url) else {
            return XCTFail("preview parse returned nil")
        }
        XCTAssertEqual(preview.eventCount, 5)

        guard let full = CursorSessionParser.parseFileFull(at: url) else {
            return XCTFail("full parse returned nil")
        }
        let error = try XCTUnwrap(full.events.first(where: { $0.kind == .error }))
        XCTAssertNil(error.role)
        XCTAssertEqual(error.text, "[trimmed for fixture]")
    }

    func testCursorSchemaDriftBlocksMapToExpectedEvents() throws {
        let url = FixturePaths.stage0FixtureURL("agents/cursor/schema_drift.jsonl")
        guard let full = CursorSessionParser.parseFileFull(at: url) else {
            return XCTFail("full parse returned nil")
        }

        XCTAssertTrue(full.events.contains { $0.kind == .meta && ($0.text ?? "").contains("inspect the build log") })
        XCTAssertTrue(full.events.contains { $0.kind == .tool_call && $0.toolName == "read_file" && ($0.toolInput ?? "").contains("build.log") })
        XCTAssertTrue(full.events.contains { $0.kind == .tool_result && $0.toolName == "read_file" && ($0.toolOutput ?? "").contains("Example.swift:42") })
        XCTAssertTrue(full.events.contains { $0.kind == .assistant && ($0.text ?? "").contains("unknown block with visible text") })
    }

    /// The `agents/gemini/*` fixtures are kept ONLY as negative-test inputs for this
    /// guard — Gemini CLI support was removed 2026-06-24. Do not delete them as dead
    /// weight: real Gemini sessions still sit under `~/.gemini/tmp/*/chats/`, the same
    /// tree Antigravity discovers from (`~/.gemini/antigravity-cli/brain`), so this
    /// proves a discovery widening cannot silently start parsing them as Antigravity.
    /// `scripts/scan_tool_formats.py`'s `agent == "gemini"` skip is what keeps these
    /// same files out of the format scanner.
    func testGeminiFixturesAreIgnoredAfterAntigravityMigration() throws {
        for name in ["agents/gemini/small.json", "agents/gemini/schema_drift.json", "agents/gemini/large.json", "agents/gemini/jsonl_v040.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            XCTAssertNil(AntigravitySessionParser.parseFile(at: url), name)
            XCTAssertNil(AntigravitySessionParser.parseFileFull(at: url), name)
        }
    }

    func testAntigravityCLITranscriptFixtureParses() throws {
        let url = FixturePaths.stage0FixtureURL("agents/antigravity/cli_small.jsonl")
        guard let preview = AntigravitySessionParser.parseFile(at: url) else { return XCTFail("preview nil") }
        XCTAssertEqual(preview.source, .antigravity)
        XCTAssertTrue(preview.events.isEmpty)
        XCTAssertGreaterThan(preview.eventCount, 0)

        guard let full = AntigravitySessionParser.parseFileFull(at: url) else { return XCTFail("full nil") }
        XCTAssertEqual(full.source, .antigravity)
        XCTAssertTrue(full.events.contains { $0.kind == .user })
        XCTAssertTrue(full.events.contains { $0.kind == .tool_call && $0.toolName == "list_dir" })
        XCTAssertTrue(full.events.contains { $0.kind == .tool_result })
        // The planner reports the model that actually ran after the user selected a model.
        XCTAssertEqual(preview.model, "gemini-3.8-flash-medium")
        XCTAssertEqual(full.model, "gemini-3.8-flash-medium")
        // The model's actual answer (PLANNER_RESPONSE.content) is surfaced, not just thinking.
        XCTAssertTrue(full.events.contains { $0.kind == .assistant && ($0.text ?? "").contains("The directory contains a.txt and b.txt.") })

        // Legacy markdown still parses.
        let md = FixturePaths.stage0FixtureURL("agents/antigravity/small.md")
        XCTAssertNotNil(AntigravitySessionParser.parseFileFull(at: md))
    }

    func testOpenCodeFixturesParse() throws {
        // v2 fixtures
        for name in ["agents/opencode/storage_v2/session/proj_test/ses_s_stage0_small.json",
                     "agents/opencode/storage_v2/session/proj_test/ses_s_stage0_large.json"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = OpenCodeSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertEqual(preview.source, .opencode)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)
            XCTAssertNotNil(preview.model)

            guard let full = OpenCodeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertEqual(full.source, .opencode)
            XCTAssertFalse(full.events.isEmpty)
            XCTAssertTrue(full.events.contains(where: { $0.kind == .tool_call }) || full.events.contains(where: { $0.kind == .assistant }))
        }

        // legacy fixtures (schema drift)
        do {
            let url = FixturePaths.stage0FixtureURL("agents/opencode/storage_legacy/session/proj_test/ses_s_stage0_drift.json")
            guard let preview = OpenCodeSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil") }
            XCTAssertEqual(preview.source, .opencode)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = OpenCodeSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil") }
            XCTAssertEqual(full.source, .opencode)
            XCTAssertFalse(full.events.isEmpty)
        }
    }

    func testOpenClawFixturesParse() throws {
        let smallURL = FixturePaths.stage0FixtureURL("agents/openclaw/small.jsonl")
        guard let smallPreview = OpenClawSessionParser.parseFile(at: smallURL) else { return XCTFail("preview parse returned nil") }
        XCTAssertEqual(smallPreview.source, .openclaw)
        XCTAssertTrue(smallPreview.events.isEmpty)
        XCTAssertGreaterThan(smallPreview.eventCount, 0)
        XCTAssertEqual(smallPreview.model, "openclaw-small")

        guard let smallFull = OpenClawSessionParser.parseFileFull(at: smallURL) else { return XCTFail("full parse returned nil") }
        XCTAssertEqual(smallFull.source, .openclaw)
        XCTAssertFalse(smallFull.events.isEmpty)
        XCTAssertTrue(smallFull.events.contains(where: { $0.kind == .tool_call }))
        XCTAssertTrue(smallFull.events.contains(where: { $0.kind == .tool_result }))

        for name in ["agents/openclaw/large.jsonl", "agents/openclaw/schema_drift.jsonl"] {
            let url = FixturePaths.stage0FixtureURL(name)
            guard let preview = OpenClawSessionParser.parseFile(at: url) else { return XCTFail("preview parse returned nil: \(name)") }
            XCTAssertEqual(preview.source, .openclaw)
            XCTAssertTrue(preview.events.isEmpty)
            XCTAssertGreaterThan(preview.eventCount, 0)

            guard let full = OpenClawSessionParser.parseFileFull(at: url) else { return XCTFail("full parse returned nil: \(name)") }
            XCTAssertEqual(full.source, .openclaw)
            XCTAssertFalse(full.events.isEmpty)
            XCTAssertTrue(full.events.contains { $0.kind == .tool_call || $0.kind == .assistant })
        }
    }

    func testOpenClawParserHandlesCaseAndSnakeCaseVariants() throws {
        let jsonl = """
        {"type":"session","id":"openclaw-variant","version":3,"timestamp":"2026-02-24T13:00:00Z","cwd":"/tmp"}
        {"type":"message","id":"m1","timestamp":"2026-02-24T13:00:01Z","message":{"role":"user","content":[{"type":"text","text":"Run shell status"}]}}
        {"type":"message","id":"m2","timestamp":"2026-02-24T13:00:02Z","message":{"role":"assistant","content":[{"type":"TOOL_CALL","id":"tc1","name":"shell","arguments":{"command":"pwd"}}]}}
        {"type":"message","id":"m3","timestamp":"2026-02-24T13:00:03Z","message":{"role":"tool_result","tool_call_id":"tc1","tool_name":"shell","content":"ok","isError":false}}
        {"type":"message","id":"m4","timestamp":"2026-02-24T13:00:04Z","message":{"role":"tool_result","tool_call_id":"tc2","tool_name":"shell","content":"failed","is_error":true}}
        """

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try (jsonl + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        guard let full = OpenClawSessionParser.parseFileFull(at: url) else { return XCTFail("openclaw variant parse nil") }
        let toolCalls = full.events.filter { $0.kind == .tool_call }
        let toolResults = full.events.filter { $0.kind == .tool_result }
        let errors = full.events.filter { $0.kind == .error }
        XCTAssertEqual(toolCalls.count, 1)
        XCTAssertEqual(toolResults.count, 1)
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(toolCalls.first?.toolName, "shell")
        XCTAssertEqual(toolResults.first?.toolName, "shell")
        XCTAssertEqual(errors.first?.toolName, "shell")
    }

    /// The invariant that matters most about these fixtures: they are committed, public
    /// artifacts, so no identifier may ever appear as a dict KEY in one.
    ///
    /// `rebuild_stage0_baseline._redact` blanks string *values* but never dict *keys*, so
    /// a map keyed by an id serialises its real ids into the fixture as if they were
    /// schema. That is what `_NESTED_OPAQUE_KEYS` prevents. On 2026-08-30 Claude's
    /// `artifacts` map — keyed by artifact UUID — was one emit away from doing exactly
    /// this; it is opaque-listed now and lands as an empty dict. This test is the
    /// forcing function, so the next unlisted id-keyed map fails here rather than
    /// shipping and making every future id read as schema drift.
    func testCommittedFixturesCarryNoIdentifierShapedDictKeys() throws {
        let uuidish = try NSRegularExpression(
            pattern: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
        var offenders: [String] = []

        func scan(_ value: Any, path: String, fixture: String) {
            if let dict = value as? [String: Any] {
                for (key, child) in dict {
                    let range = NSRange(key.startIndex..., in: key)
                    if uuidish.firstMatch(in: key, range: range) != nil {
                        offenders.append("\(fixture): \(path).\(key)")
                    }
                    scan(child, path: "\(path).\(key)", fixture: fixture)
                }
            } else if let list = value as? [Any] {
                for item in list { scan(item, path: "\(path)[]", fixture: fixture) }
            }
        }

        let root = FixturePaths.stage0FixtureURL("agents")
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return XCTFail("could not enumerate \(root.path)")
        }
        var scanned = 0
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            scanned += 1
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let name = url.lastPathComponent
            for line in text.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
                scan(obj, path: "", fixture: name)
            }
        }
        XCTAssertGreaterThan(scanned, 0, "no fixtures were scanned — the walk found nothing")
        XCTAssertTrue(offenders.isEmpty,
                      "identifier-shaped dict keys in committed fixtures: \(offenders.prefix(10))")
    }
}
