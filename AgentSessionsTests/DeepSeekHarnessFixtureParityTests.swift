import CryptoKit
import Foundation
import XCTest
@testable import AgentSessions

/// Differential parity tests for the checked-in, pinned DSH stage-0 corpus.
///
/// The expected JSON is the canonical output captured from the pinned DSH
/// catalog. These tests deliberately exercise only the production Swift
/// reader and historical normalizer; they never invoke the generator or a
/// sibling checkout.
final class DeepSeekHarnessFixtureParityTests: XCTestCase {
    private static let expectedCommit = "ddefc45fbc7f8e46dd73185e68295696d1297887"
    private static let acceptedFiles = [
        "v0_minimal_session.jsonl",
        "v1_minimal_session.jsonl",
        "v2_minimal_session.jsonl",
        "v3_minimal_session.jsonl",
        "unknown_ignorable_event.jsonl",
    ]
    private static let acceptedVariants = [
        (plain: "v0_minimal_session.jsonl", compressed: "v0_minimal_session.jsonl.zstd"),
        (plain: "v1_minimal_session.jsonl", compressed: "v1_minimal_session.jsonl.zstd"),
        (plain: "v2_minimal_session.jsonl", compressed: "v2_minimal_session.jsonl.zstd"),
        (plain: "v3_minimal_session.jsonl", compressed: "v3_minimal_session.jsonl.zstd"),
        (plain: "unknown_ignorable_event.jsonl", compressed: "unknown_ignorable_event.jsonl.zstd"),
    ]

    private func fixtureDir() throws -> URL {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Fixtures/stage0/agents/deepseek-harness", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        return dir
    }

    private func readUTF8(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return text
    }

    private func jsonObject(_ text: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [])
                as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return object
    }

    private func manifest(in dir: URL) throws -> [String: Any] {
        try jsonObject(try readUTF8(dir.appendingPathComponent("manifest.json")))
    }

    private func manifestEntries(_ manifest: [String: Any]) throws -> [[String: Any]] {
        guard let entries = manifest["fixtures"] as? [[String: Any]], !entries.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entries
    }

    private func manifestEntry(_ file: String, in entries: [[String: Any]]) throws -> [String: Any] {
        guard let entry = entries.first(where: { $0["file"] as? String == file }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return entry
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func expectedEntry(_ file: String, in expected: [String: Any]) throws -> [String: Any] {
        guard let fixtures = expected["fixtures"] as? [String: Any],
              let entry = fixtures[file] as? [String: Any] else {
            throw CocoaError(.fileNoSuchFile)
        }
        return entry
    }

    private func stableRepresentation(
        result: DeepSeekHarnessParseResult,
        events: [DeepSeekHarnessNormalizedEvent]
    ) throws -> Data {
        let header = DeepSeekHarnessHistoricalNormalizer.normalizedHeader(result.header)
        var headerObject: [String: Any] = [
            "version": header.version,
            "id": header.id,
            "createdAt": header.createdAtMilliseconds,
            "isSeeded": header.isSeeded,
            "delegationDepth": header.delegationDepth,
        ]
        if let cwd = header.cwd { headerObject["cwd"] = cwd }
        if let parent = header.parentSessionID { headerObject["parentSession"] = parent }
        if let origin = header.origin { headerObject["origin"] = origin }
        if let preset = header.agentPreset { headerObject["agentPreset"] = preset }

        let eventObjects: [[String: Any]] = events.map { item in
            let envelope = item.envelope
            var object: [String: Any] = [
                "type": envelope.type,
                "seq": envelope.sequence,
                "time": envelope.timeMilliseconds,
                "data": envelope.data,
            ]
            if envelope.ignorable { object["ignorable"] = true }
            if let sourceEventSeqs = envelope.sourceEventSeqs {
                object["sourceEventSeqs"] = sourceEventSeqs
            }
            if let surfaceOp = envelope.surfaceOp {
                object["surfaceOp"] = surfaceOp.canonicalV3().rawValue()
            }
            return object
        }

        let representation: [String: Any] = [
            "header": headerObject,
            "events": eventObjects,
            "inheritedEventCount": result.inheritedEventCount,
        ]
        guard let canonical = DeepSeekHarnessJSON.canonicalString(representation) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Data(canonical.utf8)
    }

    func testManifestPinsSourceCommitAndEveryCorpusHash() throws {
        let dir = try fixtureDir()
        let manifest = try manifest(in: dir)
        XCTAssertEqual(manifest["sourceCommit"] as? String, Self.expectedCommit)

        let entries = try manifestEntries(manifest)
        let listedFixtures = Set(entries.compactMap { $0["file"] as? String })
        let onDiskFixtures = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".jsonl") || $0.hasSuffix(".jsonl.zstd") })
        XCTAssertEqual(listedFixtures, onDiskFixtures, "manifest inventory must match every committed fixture file")

        guard let expectedDescriptor = manifest["expectedNormalizedV3"] as? [String: Any],
              let expectedFile = expectedDescriptor["file"] as? String,
              let expectedHash = expectedDescriptor["sha256"] as? String else {
            return XCTFail("manifest is missing normalized_v3_expected metadata")
        }
        let expectedURL = dir.appendingPathComponent(expectedFile)
        let expectedData = try Data(contentsOf: expectedURL)
        XCTAssertEqual(sha256Hex(expectedData), expectedHash.lowercased(), expectedFile)
        let expected = try jsonObject(String(decoding: expectedData, as: UTF8.self))
        XCTAssertEqual(expected["sourceCommit"] as? String, Self.expectedCommit)

        for entry in entries {
            guard let file = entry["file"] as? String,
                  let hash = entry["sha256"] as? String,
                  let outcome = entry["expectedOutcome"] as? String else {
                return XCTFail("manifest entry is missing file/hash/outcome: \(entry)")
            }
            let data = try Data(contentsOf: dir.appendingPathComponent(file))
            XCTAssertEqual(sha256Hex(data), hash.lowercased(), file)

            if outcome.hasPrefix("accept:") && entry["physicalFormatVersion"] as? Int != 4 {
                XCTAssertEqual(entry["expectedNormalizedV3"] as? String, expectedFile, file)
            } else {
                XCTAssertNil(entry["expectedNormalizedV3"], file)
            }
        }
    }

    func testAcceptedFixturesMatchCanonicalNormalizedV3AndRepeatDeterministically() throws {
        let dir = try fixtureDir()
        let manifest = try manifest(in: dir)
        let entries = try manifestEntries(manifest)
        let expectedFile = try XCTUnwrap((manifest["expectedNormalizedV3"] as? [String: Any])?["file"] as? String)
        let expectedData = try Data(contentsOf: dir.appendingPathComponent(expectedFile))
        let expected = try jsonObject(String(decoding: expectedData, as: UTF8.self))

        var canonicalByFile: [String: String] = [:]
        let filesAndCompression: [(String, DeepSeekHarnessCompression)] =
            Self.acceptedFiles.map { ($0, .plain) } +
            Self.acceptedVariants.map { ($0.compressed, .zstd) }

        for (file, compression) in filesAndCompression {
            let entry = try manifestEntry(file, in: entries)
            let outcome = try XCTUnwrap(entry["expectedOutcome"] as? String, file)
            XCTAssertTrue(outcome.hasPrefix("accept:"), file)
            let version = try XCTUnwrap(entry["physicalFormatVersion"] as? Int, file)

            let url = dir.appendingPathComponent(file)
            let result = try DeepSeekHarnessArtifactReader.read(url: url, compression: compression)
            XCTAssertEqual(result.header.version, version, file)

            let first = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
            let second = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
            let firstBytes = try stableRepresentation(result: result, events: first)
            let secondBytes = try stableRepresentation(result: result, events: second)
            XCTAssertEqual(firstBytes, secondBytes, "normalization must be byte-deterministic: \(file)")

            let expectedFileKey = Self.acceptedVariants.first(where: { $0.compressed == file })?.plain ?? file
            let expectedObject = try expectedEntry(expectedFileKey, in: expected)
            let expectedCanonical = try XCTUnwrap(
                DeepSeekHarnessJSON.canonicalString(expectedObject),
                file
            )
            let actualCanonical = String(decoding: firstBytes, as: UTF8.self)
            XCTAssertEqual(actualCanonical, expectedCanonical, file)
            canonicalByFile[file] = actualCanonical
        }

        for variant in Self.acceptedVariants {
            XCTAssertEqual(
                canonicalByFile[variant.compressed],
                canonicalByFile[variant.plain],
                "plain and independently framed Zstandard artifacts must normalize identically: \(variant.plain)"
            )
        }
    }

    func testUnknownIgnorableEventIsAcceptedWithExplicitDiagnosticDisposition() throws {
        let dir = try fixtureDir()
        let manifest = try manifest(in: dir)
        let entries = try manifestEntries(manifest)
        let entry = try manifestEntry("unknown_ignorable_event.jsonl", in: entries)
        let outcome = try XCTUnwrap(entry["expectedOutcome"] as? String)
        XCTAssertTrue(outcome.localizedCaseInsensitiveContains("retain"))
        XCTAssertTrue(outcome.localizedCaseInsensitiveContains("non-rendered"))

        let result = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent("unknown_ignorable_event.jsonl"),
            compression: .plain
        )
        XCTAssertEqual(result.skippedIgnorableTypes, ["x-synth/unknown-ignorable"])
        XCTAssertEqual(result.skippedIgnorableEvents, [
            DeepSeekHarnessIgnorableDiagnostic(type: "x-synth/unknown-ignorable", sequence: 11)
        ])

        let normalized = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
        let retained = normalized.filter { $0.canonicalType == "x-synth/unknown-ignorable" }
        XCTAssertEqual(retained.count, 1)
        XCTAssertTrue(retained[0].envelope.ignorable)
        XCTAssertTrue(retained[0].diagnosticOnly)
    }

    func testNativeV4ToolFixturePlainAndZstdNormalizeIdentically() throws {
        let dir = try fixtureDir()
        var normalizedRepresentations: [Data] = []
        for (file, compression) in [
            ("v4_tool_session.jsonl", DeepSeekHarnessCompression.plain),
            ("v4_tool_session.jsonl.zstd", DeepSeekHarnessCompression.zstd),
        ] {
            let result = try DeepSeekHarnessArtifactReader.read(
                url: dir.appendingPathComponent(file), compression: compression)
            XCTAssertEqual(result.header.version, 4, file)
            XCTAssertEqual(result.rows.count, 14, file)
            let normalized = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
            XCTAssertEqual(normalized.count, 14, file)
            let toolResult = try XCTUnwrap(normalized.first { $0.canonicalType == "tool/result" })
            let message = try XCTUnwrap(toolResult.data["message"] as? [String: Any])
            XCTAssertEqual(message["role"] as? String, "tool", file)
            XCTAssertEqual(message["toolCallId"] as? String, "call-v4-1", file)
            normalizedRepresentations.append(try stableRepresentation(result: result, events: normalized))
        }
        XCTAssertEqual(normalizedRepresentations[0], normalizedRepresentations[1])
    }

    func testNativeV4FinishProviderIDsRetainTheToolTurn() throws {
        let dir = try fixtureDir()
        let original = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent("v4_tool_session.jsonl"), compression: .plain)
        let withProviderIDs = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent("v4_finish_provider_ids.jsonl"), compression: .plain)
        let before = try DeepSeekHarnessHistoricalNormalizer.normalize(original)
        let after = try DeepSeekHarnessHistoricalNormalizer.normalize(withProviderIDs)
        XCTAssertEqual(before.map(\.canonicalType), after.map(\.canonicalType))
        let toolResult = try XCTUnwrap(after.first { $0.canonicalType == "tool/result" })
        let message = try XCTUnwrap(toolResult.data["message"] as? [String: Any])
        XCTAssertEqual(message["toolCallId"] as? String, "call-v4-1")
    }

    /// DSH 0.2.1-rc.2 shapes: required `job/registered` / `job/settled`
    /// records around a shell tool, a failed `assistant/attempt`, a structured
    /// `turn/end` error, and the optional title-request `reasoningEffort`.
    func testNativeV4JobAndFailedTurnFixturePlainAndZstdNormalizeIdentically() throws {
        let dir = try fixtureDir()
        var normalizedRepresentations: [Data] = []
        for (file, compression) in [
            ("v4_job_failed_turn_session.jsonl", DeepSeekHarnessCompression.plain),
            ("v4_job_failed_turn_session.jsonl.zstd", DeepSeekHarnessCompression.zstd),
        ] {
            let result = try DeepSeekHarnessArtifactReader.read(
                url: dir.appendingPathComponent(file), compression: compression)
            XCTAssertEqual(result.header.version, 4, file)
            XCTAssertEqual(result.rows.count, 32, file)
            let normalized = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
            XCTAssertEqual(normalized.count, 32, file)
            for type in ["job/registered", "job/settled"] {
                let job = try XCTUnwrap(normalized.first { $0.canonicalType == type }, "\(file) \(type)")
                XCTAssertFalse(job.envelope.ignorable, "0.2.1-rc.2 writes \(type) as a required event")
                XCTAssertFalse(job.diagnosticOnly, file)
            }
            let attempt = try XCTUnwrap(normalized.first { $0.canonicalType == "assistant/attempt" })
            XCTAssertTrue(attempt.diagnosticOnly, file)
            let title = try XCTUnwrap(normalized.first { $0.canonicalType == "session/title-llm-request" })
            XCTAssertEqual(title.data["reasoningEffort"] as? String, "off", file)
            let turnEnd = try XCTUnwrap(normalized.last { $0.canonicalType == "turn/end" })
            let reason = try XCTUnwrap(turnEnd.data["reason"] as? [String: Any])
            XCTAssertEqual((reason["error"] as? [String: Any])?["code"] as? String, "MISSING_CREDENTIAL", file)
            normalizedRepresentations.append(try stableRepresentation(result: result, events: normalized))
        }
        XCTAssertEqual(normalizedRepresentations[0], normalizedRepresentations[1])
    }

    func testMonitorOnlySystemAndAgentInstructionSourceFixturesAreAdmitted() throws {
        let dir = try fixtureDir()
        let file = "v3_agent_instructions_source.jsonl"
        let manifest = try manifest(in: dir)
        let entry = try manifestEntry(file, in: manifestEntries(manifest))
        XCTAssertTrue((entry["expectedOutcome"] as? String)?.hasPrefix("monitor-only:") == true)

        let result = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent(file), compression: .plain)
        XCTAssertEqual(result.header.version, 3)
        let normalized = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
        let userMessage = try XCTUnwrap(normalized.first { $0.canonicalType == "user/message" })
        let source = try XCTUnwrap(userMessage.data["source"] as? [String: Any])
        XCTAssertEqual(source["kind"] as? String, "agent-instructions")
        let changes = try XCTUnwrap(source["changes"] as? [[String: Any]])
        XCTAssertEqual(Set(changes[0].keys), ["action", "scope", "path", "digest"])

        let v4File = "v4_system_prompt_sections.jsonl"
        let v4Entry = try manifestEntry(v4File, in: manifestEntries(manifest))
        XCTAssertTrue((v4Entry["expectedOutcome"] as? String)?.hasPrefix("monitor-only:") == true)
        let v4Result = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent(v4File), compression: .plain)
        XCTAssertEqual(v4Result.header.version, 4)
        let v4Events = try DeepSeekHarnessHistoricalNormalizer.normalize(v4Result)
        let systemMessage = try XCTUnwrap(v4Events.first { $0.canonicalType == "system/message" })
        let message = try XCTUnwrap(systemMessage.data["message"] as? [String: Any])
        let systemSource = try XCTUnwrap(message["source"] as? [String: Any])
        XCTAssertEqual(systemSource["kind"] as? String, "system-prompt")
        let sections = try XCTUnwrap(systemSource["sections"] as? [[String: Any]])
        let section = try XCTUnwrap(sections.first)
        XCTAssertEqual(Set(section.keys), ["contentIndex", "name", "order", "state"])
    }

    func testFutureVersionRejectsAtPhysicalRead() throws {
        let dir = try fixtureDir()
        do {
            _ = try DeepSeekHarnessArtifactReader.read(
                url: dir.appendingPathComponent("future_v5_header.jsonl"),
                compression: .plain
            )
            XCTFail("future v5 must be rejected")
        } catch let error as DeepSeekHarnessFormatError {
            XCTAssertEqual(error, .unsupportedVersion(5))
        }
    }

    func testTornTailRejectsAtPhysicalRead() throws {
        let dir = try fixtureDir()
        do {
            _ = try DeepSeekHarnessArtifactReader.read(
                url: dir.appendingPathComponent("malformed_torn_tail.jsonl"),
                compression: .plain
            )
            XCTFail("torn tail must be rejected")
        } catch let error as DeepSeekHarnessFormatError {
            guard case .tornLine = error else {
                return XCTFail("unexpected torn-tail error: \(error)")
            }
        }
    }

    func testSequenceGapRejectsAtPhysicalRead() throws {
        let dir = try fixtureDir()
        do {
            _ = try DeepSeekHarnessArtifactReader.read(
                url: dir.appendingPathComponent("malformed_seq_gap.jsonl"),
                compression: .plain
            )
            XCTFail("sequence gap must be rejected")
        } catch let error as DeepSeekHarnessFormatError {
            XCTAssertEqual(error, .sequence(expected: 3, actual: 4))
        }
    }

    func testUnknownRequiredEventRejectsDuringNormalization() throws {
        let dir = try fixtureDir()
        let result = try DeepSeekHarnessArtifactReader.read(
            url: dir.appendingPathComponent("unknown_required_event.jsonl"),
            compression: .plain
        )
        do {
            _ = try DeepSeekHarnessHistoricalNormalizer.normalize(result)
            XCTFail("unknown required event must be rejected")
        } catch let error as DeepSeekHarnessFormatError {
            XCTAssertEqual(error, .unknownRequiredEvent("x-synth/unknown-required"))
        }
    }
}
