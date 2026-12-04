import Foundation
import Combine
import SwiftUI
import AppKit

// Antigravity has no top-level source folder (only `AntigravityResume/`), so its descriptor
// lives here alongside codex/claude/openclaw.

extension SessionSourceDescriptor {
    static let antigravity: SessionSourceDescriptor = {
        // The binary is "agy", not "antigravity".
        let isBinaryInstalled: (AvailabilityContext) -> Bool = { ctx in
            ctx.detectBinary("agy")
        }
        return SessionSourceDescriptor(
            source: .antigravity,
            telemetry: TelemetryCapabilities(
                configuration: .partial("newer planner records report the model; older records use the last model selection"),
                tokens: .supported,
                cost: .partial("models without a published first-party price are not estimated; usage before the first recorded model selection is not priced"),
                weeklyQuota: .unavailable("account pools report balances and resets; usage attribution to sessions is unverified"),
                // PLANNER_RESPONSE records no cache-write field, and nothing upstream shows
                // that input_tokens excludes cache creation, so writes may hide in input.
                recordsCacheWrites: false
            ),
            makeTelemetryProvider: { AntigravityTelemetryProvider() },
            shortLabel: "Antigravity",
            badgeInitials: "AG",
            // Teal. Calibrated to what `systemTeal` drew in light mode through macOS 15;
            // pinned as a literal so the brand no longer moves when Apple restyles the
            // system palette (macOS 26 changed `systemTeal`).
            brandHue: .calibrated(red: 0.289820, green: 0.617301, blue: 0.718147),
            monochromeWhite: 0.6,
            onboardingAccent: { $0.accentBlue },
            enablementKey: PreferencesKey.Agents.antigravityEnabled,
            cliAvailableKey: PreferencesKey.antigravityCLIAvailable,
            rootOverrideKeys: [PreferencesKey.Paths.antigravitySessionsRootOverride],
            includeKey: PreferencesKey.Include.antigravity,
            binaryNames: ["agy"],
            isBinaryInstalled: isBinaryInstalled,
            isAvailable: { ctx in
                let custom = ctx.customRoot(PreferencesKey.Paths.antigravitySessionsRootOverride)
                let root = AntigravitySessionDiscovery(customRoot: custom).sessionsRoot()
                if ctx.directoryExists(root) { return true }
                return isBinaryInstalled(ctx)
            },
            defaultEnabled: .always,
            parseFullByPath: { url in AntigravitySessionParser.parseFileFull(at: url) },
            parseFullByIdentity: nil,
            searchUsesIdentityAtURL: nil,
            archive: ArchiveCapability(
                backfillURLs: { defaults in
                    var map: [String: URL] = [:]
                    let custom = defaults.string(forKey: PreferencesKey.Paths.antigravitySessionsRootOverride)
                    let discovery = AntigravitySessionDiscovery(customRoot: custom?.isEmpty == false ? custom : nil)
                    for url in discovery.discoverSessionFiles() {
                        if let session = AntigravitySessionParser.parseFile(at: url), !session.id.isEmpty {
                            map[session.id] = url
                        }
                        if let conversationID = AntigravitySessionIDHelper.conversationID(fromArtifactURL: url),
                           map[conversationID] == nil {
                            map[conversationID] = url
                        }
                    }
                    return map
                },
                sessionForBackfill: { sessionID, upstreamURL in
                    AntigravitySessionParser.parseFile(at: upstreamURL, forcedID: sessionID)
                        ?? SessionArchiveBackfill.minimalSession(source: .antigravity, id: sessionID, url: upstreamURL)
                }
            ),
            supportsResume: true,
            resumeAgentLabel: "Antigravity CLI",
            otherAgentPill: PillSpec(color: Color(nsColor: SessionSourceRegistry.resolvedBrandAccent(for: .antigravity)),
                                     shortcut: "3")
        )
    }()
}

// MARK: - Adapter

extension SessionSourceAdapter {
    /// Descriptor + runtime factory for antigravity (SPEC §3.2). `makeRuntime` runs once,
    /// from `SessionProviderCatalog.init`; every closure below captures only the local
    /// `indexer`, never `self` or the catalog (SPEC §3.4 retain-cycle rule).
    static let antigravity = SessionSourceAdapter(
        descriptor: .antigravity,
        makeRuntime: {
            let indexer = AntigravitySessionIndexer()
            return SourceRuntime(
                source: .antigravity,
                indexerObject: indexer,
                handle: UnifiedSessionIndexer.ProviderHandle(
                    allSessions: indexer.$allSessions.eraseToAnyPublisher(),
                    isIndexing: indexer.$isIndexing.eraseToAnyPublisher(),
                    isProcessingTranscripts: indexer.$isProcessingTranscripts.eraseToAnyPublisher(),
                    filesProcessed: indexer.$filesProcessed.eraseToAnyPublisher(),
                    totalFiles: indexer.$totalFiles.eraseToAnyPublisher(),
                    indexingError: indexer.$indexingError.eraseToAnyPublisher(),
                    launchPhase: indexer.$launchPhase.eraseToAnyPublisher(),
                    currentSessions: { indexer.allSessions },
                    currentIsIndexing: { indexer.isIndexing },
                    currentLaunchPhase: { indexer.launchPhase },
                    searchIdentitySnapshots: .notApplicable,
                    refresh: { mode, trigger, profile in
                        indexer.refresh(mode: mode, trigger: trigger, executionProfile: profile)
                    },
                    reloadFocusedSession: { id, force, trigger in
                        let reason: AntigravitySessionIndexer.ReloadReason
                        switch trigger {
                        case .selection: reason = .selection
                        case .monitor: reason = .focusedSessionMonitor
                        case .manual: reason = .manualRefresh
                        }
                        indexer.reloadSession(id: id, force: force, reason: reason)
                    }
                ),
                // Transcribed verbatim from UnifiedSessionsView.init's adapter dictionary.
                searchAdapter: .init(
                    transcriptCache: indexer.searchTranscriptCache,
                    update: { indexer.updateSession($0) },
                    parseFull: { url, forcedID in AntigravitySessionParser.parseFileFull(at: url, forcedID: forcedID) }
                )
            )
        }
    )
}
