import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PreferencesView: View {
    private let agentUpdateService = AgentUpdateService()
    @EnvironmentObject var indexer: SessionIndexer
    @EnvironmentObject var updaterController: UpdaterController
    @EnvironmentObject var columnVisibility: ColumnVisibilityStore
    @State var selectedTab: PreferencesTab?
    // Persist last-selected tab for smoother navigation across launches
    @AppStorage(PreferencesKey.lastSelectedTab) var lastSelectedTabRaw: String = PreferencesTab.general.rawValue
    private let initialTabArg: PreferencesTab
    @ObservedObject var resumeSettings = CodexResumeSettings.shared
    @ObservedObject var claudeSettings = ClaudeResumeSettings.shared
    @ObservedObject var antigravitySettings = AntigravityCLISettings.shared
    @ObservedObject var hermesSettings = HermesSettings.shared
    @ObservedObject var copilotSettings = CopilotSettings.shared
    @ObservedObject var cursorSettings = CursorSettings.shared
    @ObservedObject var piSettings = PiSettings.shared
    @ObservedObject var kimiSettings = KimiSettings.shared
    @ObservedObject var grokSettings = GrokSettings.shared
    @ObservedObject var qwenSettings = QwenSettings.shared
    @ObservedObject var devinSettings = DevinSettings.shared
    @ObservedObject var fxSettings = FxSettings.shared
    @ObservedObject var clineSettings = ClineSettings.shared
    @State var showingResetConfirm: Bool = false
    @AppStorage(PreferencesKey.showUsageStrip) var showUsageStrip: Bool = false
    // Codex tracking master toggle
    @AppStorage(PreferencesKey.codexUsageEnabled) var codexUsageEnabled: Bool = false
    // Codex auto-probe pref (secondary tmux-based /status probe when stale)
    @AppStorage(PreferencesKey.codexAllowStatusProbe) var codexAllowStatusProbe: Bool = false
    // Cockpit: active-session registry + iTerm focus
    @AppStorage(PreferencesKey.Cockpit.codexActiveSessionsEnabled) var codexActiveSessionsEnabled: Bool = true
    @AppStorage(PreferencesKey.Cockpit.codexActiveRegistryRootOverride) var codexActiveRegistryRootOverride: String = ""
    @AppStorage(PreferencesKey.Cockpit.hudReduceTransparency) var cockpitReduceTransparency: Bool = true
    // Codex probe cleanup prefs
    @AppStorage(PreferencesKey.codexProbeCleanupMode) var codexProbeCleanupMode: String = "none" // none | auto
    @State var showConfirmCodexAutoDelete: Bool = false
    @State var showConfirmCodexDeleteNow: Bool = false
    // Claude tracking master toggle
    @AppStorage(PreferencesKey.claudeUsageEnabled) var claudeUsageEnabled: Bool = false
    @AppStorage(PreferencesKey.antigravityUsageEnabled) var antigravityUsageEnabled = false
    @AppStorage(PreferencesKey.openCodeGoUsageEnabled) var openCodeGoUsageEnabled = false
    // Claude Probe cleanup prefs
    @AppStorage(PreferencesKey.claudeProbeCleanupMode) var claudeProbeCleanupMode: String = "none" // none | auto
    // Debug: show probe sessions in lists
    @AppStorage(PreferencesKey.showSystemProbeSessions) var showSystemProbeSessions: Bool = false
    @AppStorage(PreferencesKey.Cockpit.showProbeSessionsInHUD) var showProbeSessionsInHUD: Bool = false
    @State var showConfirmAutoDelete: Bool = false
    @State var showConfirmDeleteNow: Bool = false
    @State var showClaudeCleanupResult: Bool = false
    @State var claudeCleanupMessage: String = ""
    @State var showCodexCleanupResult: Bool = false
    @State var codexCleanupMessage: String = ""
    @State var showCodexProbeResult: Bool = false
    @State var codexProbeMessage: String = ""
    @State var isCodexHardProbeRunning: Bool = false
    @State var showClaudeProbeResult: Bool = false
    @State var claudeProbeMessage: String = ""
    @State var isClaudeHardProbeRunning: Bool = false
    @State var cleanupFlashText: String? = nil
    @State var cleanupFlashColor: Color = .secondary
    // CLI availability (assume installed until a probe fails)
    @AppStorage(PreferencesKey.codexCLIAvailable) var codexCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.claudeCLIAvailable) var claudeCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.antigravityCLIAvailable) var antigravityCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.openCodeCLIAvailable) var openCodeCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.hermesCLIAvailable) var hermesCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.copilotCLIAvailable) var copilotCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.droidCLIAvailable) var droidCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.cursorCLIAvailable) var cursorCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.piCLIAvailable) var piCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.kimiCLIAvailable) var kimiCLIAvailable: Bool = true
    @AppStorage(PreferencesKey.grokCLIAvailable) var grokCLIAvailable: Bool = true
    @AppStorage(QwenPreferencesKey.cliAvailable) var qwenCLIAvailable: Bool = true
    @AppStorage(DevinPreferencesKey.cliAvailable) var devinCLIAvailable: Bool = true
    @AppStorage(FxPreferencesKey.cliAvailable) var fxCLIAvailable: Bool = true
    @AppStorage(ClinePreferencesKey.cliAvailable) var clineCLIAvailable: Bool = true
    @AppStorage(DeepSeekHarnessSettings.Keys.cliAvailable) var deepSeekHarnessCLIAvailable: Bool = true
    // Global agent enablement
    @AppStorage(PreferencesKey.Agents.codexEnabled) var codexAgentEnabled: Bool = AgentEnablement.isEnabled(.codex)
    @AppStorage(PreferencesKey.Agents.claudeEnabled) var claudeAgentEnabled: Bool = AgentEnablement.isEnabled(.claude)
    @AppStorage(PreferencesKey.Agents.antigravityEnabled) var antigravityAgentEnabled: Bool = AgentEnablement.isEnabled(.antigravity)
    @AppStorage(PreferencesKey.Agents.openCodeEnabled) var openCodeAgentEnabled: Bool = AgentEnablement.isEnabled(.opencode)
    @AppStorage(PreferencesKey.Agents.hermesEnabled) var hermesAgentEnabled: Bool = AgentEnablement.isEnabled(.hermes)
    @AppStorage(PreferencesKey.Agents.copilotEnabled) var copilotAgentEnabled: Bool = AgentEnablement.isEnabled(.copilot)
    @AppStorage(PreferencesKey.Agents.droidEnabled) var droidAgentEnabled: Bool = AgentEnablement.isEnabled(.droid)
    @AppStorage(PreferencesKey.Agents.openClawEnabled) var openClawAgentEnabled: Bool = AgentEnablement.isEnabled(.openclaw)
    @AppStorage(PreferencesKey.Agents.cursorEnabled) var cursorAgentEnabled: Bool = AgentEnablement.isEnabled(.cursor)
    @AppStorage(PreferencesKey.Agents.piEnabled) var piAgentEnabled: Bool = AgentEnablement.isEnabled(.pi)
    @AppStorage(PreferencesKey.Agents.kimiEnabled) var kimiAgentEnabled: Bool = AgentEnablement.isEnabled(.kimi)
    @AppStorage(PreferencesKey.Agents.grokEnabled) var grokAgentEnabled: Bool = AgentEnablement.isEnabled(.grok)
    @AppStorage(QwenPreferencesKey.enabled) var qwenAgentEnabled: Bool = AgentEnablement.isEnabled(.qwen)
    @AppStorage(DevinPreferencesKey.enabled) var devinAgentEnabled: Bool = AgentEnablement.isEnabled(.devin)
    @AppStorage(FxPreferencesKey.enabled) var fxAgentEnabled: Bool = AgentEnablement.isEnabled(.fx)
    @AppStorage(ClinePreferencesKey.enabled) var clineAgentEnabled: Bool = AgentEnablement.isEnabled(.cline)
    @AppStorage(DeepSeekHarnessSettings.Keys.enabled) var deepSeekHarnessAgentEnabled: Bool = AgentEnablement.isEnabled(.deepseekHarness)
    // Menu bar prefs
    @AppStorage(PreferencesKey.menuBarEnabled) var menuBarEnabled: Bool = false
    @AppStorage(PreferencesKey.menuBarScope) var menuBarScopeRaw: String = MenuBarScope.both.rawValue
    @AppStorage(PreferencesKey.menuBarStyle) var menuBarStyleRaw: String = MenuBarStyleKind.bars.rawValue
    /// Defaults ON so existing users see no change until they choose otherwise.
    @AppStorage(PreferencesKey.Unified.showFooterUsage) var showFooterUsage: Bool = true
    @AppStorage(PreferencesKey.stripMonochromeMeters) var stripMonochromeGlobal: Bool = false
    @AppStorage(PreferencesKey.usageDisplayMode) var usageDisplayModeRaw: String = UsageDisplayMode.left.rawValue
    @AppStorage(PreferencesKey.quotaMeterRunwayVisibility) var quotaMeterRunwayVisibilityRaw: String = QuotaMeterRunwayVisibility.automatic.rawValue
    @AppStorage(PreferencesKey.quotaMeterHiddenProviders) var quotaMeterHiddenProvidersRaw: String = QuotaMeterProviderVisibility.defaultRawValue
    @AppStorage(PreferencesKey.quotaMeterOnTrackGlyph) var quotaMeterOnTrackGlyphRaw: String = QuotaMeterOnTrackGlyph.smile.rawValue
    @AppStorage(PreferencesKey.usageLimitNotificationsEnabled) var usageLimitNotificationsEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationVisualEnabled) var usageLimitNotificationVisualEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationSoundEnabled) var usageLimitNotificationSoundEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationThresholdPercent) var usageLimitNotificationThresholdPercent: Int = 10
    @AppStorage(PreferencesKey.usageLimitNotificationCodexEnabled) var usageLimitNotificationCodexEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationClaudeEnabled) var usageLimitNotificationClaudeEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationApproachingEnabled) var usageLimitNotificationApproachingEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationProjectedEnabled) var usageLimitNotificationProjectedEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitCockpitProjectionEnabled) var usageLimitCockpitProjectionEnabled: Bool = true
    @AppStorage(PreferencesKey.quotaMeterEnlarged) var quotaMeterEnlarged: Bool = false
    @AppStorage(PreferencesKey.quotaMeterChrome) var quotaMeterChromeRaw: String = QuotaMeterChrome.onDemand.rawValue
    @AppStorage(PreferencesKey.quotaMeterPlacement) var quotaMeterPlacementRaw: String = QuotaMeterPlacement.floating.rawValue
    @AppStorage(PreferencesKey.quotaMeterNotchStyle) var quotaMeterNotchStyleRaw: String = QuotaMeterNotchStyle.wings.rawValue
    @AppStorage(PreferencesKey.usageLimitNotificationExhaustedEnabled) var usageLimitNotificationExhaustedEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitNotificationFiveHourResetEnabled) var usageLimitNotificationFiveHourResetEnabled: Bool = true
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexSource) var usageLimitDiagnosticsCodexSource: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexFreshness) var usageLimitDiagnosticsCodexFreshness: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexObservedAt) var usageLimitDiagnosticsCodexObservedAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexProjection) var usageLimitDiagnosticsCodexProjection: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexProjectionRunoutAt) var usageLimitDiagnosticsCodexProjectionRunoutAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexProjectionObservedAt) var usageLimitDiagnosticsCodexProjectionObservedAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexLastAlertSummary) var usageLimitDiagnosticsCodexLastAlertSummary: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexLastAlertAt) var usageLimitDiagnosticsCodexLastAlertAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexDelivery) var usageLimitDiagnosticsCodexDelivery: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexDeliveryAt) var usageLimitDiagnosticsCodexDeliveryAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsCodexNextResetReminderAt) var usageLimitDiagnosticsCodexNextResetReminderAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeSource) var usageLimitDiagnosticsClaudeSource: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeFreshness) var usageLimitDiagnosticsClaudeFreshness: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeObservedAt) var usageLimitDiagnosticsClaudeObservedAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeProjection) var usageLimitDiagnosticsClaudeProjection: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeProjectionRunoutAt) var usageLimitDiagnosticsClaudeProjectionRunoutAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeProjectionObservedAt) var usageLimitDiagnosticsClaudeProjectionObservedAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeLastAlertSummary) var usageLimitDiagnosticsClaudeLastAlertSummary: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeLastAlertAt) var usageLimitDiagnosticsClaudeLastAlertAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeDelivery) var usageLimitDiagnosticsClaudeDelivery: String = ""
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeDeliveryAt) var usageLimitDiagnosticsClaudeDeliveryAt: Double = 0
    @AppStorage(PreferencesKey.usageLimitDiagnosticsClaudeNextResetReminderAt) var usageLimitDiagnosticsClaudeNextResetReminderAt: Double = 0
    @AppStorage(PreferencesKey.hideZeroMessageSessions) var hideZeroMessageSessionsPref: Bool = true
    @AppStorage(PreferencesKey.hideLowMessageSessions) var hideLowMessageSessionsPref: Bool = true
    @AppStorage(PreferencesKey.showHousekeepingSessions) var showHousekeepingSessions: Bool = false
    @AppStorage(PreferencesKey.Unified.showTranscriptWindow) var unifiedShowTranscriptWindow: Bool = true
    @AppStorage("InlineSessionImageThumbnailsEnabled") var inlineSessionImageThumbnailsEnabled: Bool = true
    @AppStorage("SessionShowContext") var sessionShowContext: Bool = false
    @AppStorage(PreferencesKey.Transcript.preferredIDETarget) var transcriptPreferredIDETargetRaw: String = IDEOpener.Target.systemDefault.rawValue
    @AppStorage(PreferencesKey.Transcript.ideBinaryOverridePath) var transcriptIDEBinaryOverridePath: String = ""
    @AppStorage(PreferencesKey.Transcript.enableReviewCards) var transcriptEnableReviewCards: Bool = true
    @AppStorage(PreferencesKey.Transcript.enableCodeDiffLineNumbers) var transcriptEnableCodeDiffLineNumbers: Bool = true
    @AppStorage(PreferencesKey.Transcript.enableLinkification) var transcriptEnableLinkification: Bool = true
    // Per-agent polling intervals
    @AppStorage(PreferencesKey.codexPollingInterval) var codexPollingInterval: Int = 60    // 1/2/3 min options, default 1m
    @AppStorage(PreferencesKey.claudePollingInterval) var claudePollingInterval: Int = 180 // tmux fallback options, default 3m
    // Star / Pin behavior
    @AppStorage(PreferencesKey.Archives.starPinsSessions) var starPinsSessions: Bool = true
    @AppStorage(PreferencesKey.Archives.stopSyncAfterInactivityMinutes) var stopSyncAfterInactivityMinutes: Int = 30
    @AppStorage(PreferencesKey.Archives.unstarRemovesArchive) var unstarRemovesArchive: Bool = false
    // Diagnostics
    @State var crashPendingCount: Int = 0
    @State var crashLastDetectedAt: Date? = nil
    @State var crashLastSendAt: Date? = nil
    @State var crashLastSendError: String? = nil
    @State var isCrashSendRunning: Bool = false
    @State var showCrashSendResult: Bool = false
    @State var crashSendResultMessage: String = ""
    @State var showCrashClearConfirm: Bool = false
    @State var showCrashExportError: Bool = false
    @State var crashExportErrorMessage: String = ""
    @State var showCoreIndexRebuildConfirm: Bool = false

    init(initialTab: PreferencesTab = .general) {
        self.initialTabArg = initialTab
        _selectedTab = State(initialValue: initialTab)
    }

    // General tab state
    @State var detectedTerminals: [DetectedTerminal] = []
    @State var modifiedDisplay: SessionIndexer.ModifiedDisplay = .relative

    // Codex CLI tab state
    @State var codexPath: String = ""
    @State var codexPathValid: Bool = true
    @State var codexBinaryOverride: String = ""
    @State var codexBinaryValid: Bool = true
    @State var defaultResumeDirectory: String = ""
    @State var defaultResumeDirectoryValid: Bool = true
    @State var preferredLaunchMode: CodexLaunchMode = .terminal
    @State var probeState: ProbeState = .idle
    @State var probeVersion: CodexVersion? = nil
    @State var resolvedCodexPath: String? = nil
    @State var codexPathDebounce: DispatchWorkItem? = nil
    @State var codexProbeDebounce: DispatchWorkItem? = nil
    @State var codexActiveRegistryRootValid: Bool = true
    @State var codexActiveRegistryRootDebounce: DispatchWorkItem? = nil

    // Claude CLI probe state (for Resume tab)
    @State var claudeProbeState: ProbeState = .idle
    @State var claudeVersionString: String? = nil
    @State var claudeResolvedPath: String? = nil
    @State var claudeProbeDebounce: DispatchWorkItem? = nil
    @State var showClaudeExperimentalWarning: Bool = false
    // Claude Sessions directory override
    @State var claudePath: String = ""
    @State var claudePathValid: Bool = true
    @State var claudePathDebounce: DispatchWorkItem? = nil

    // Antigravity CLI probe state
    @State var antigravityProbeState: ProbeState = .idle
    @State var antigravityVersionString: String? = nil
    @State var antigravityResolvedPath: String? = nil
    @State var antigravityProbeDebounce: DispatchWorkItem? = nil
    // Antigravity artifact directory override
    @AppStorage(PreferencesKey.Paths.antigravitySessionsRootOverride) var antigravitySessionsPath: String = ""
    @State var antigravitySessionsPathValid: Bool = true
    @State var antigravitySessionsPathDebounce: DispatchWorkItem? = nil

    // OpenCode probe state
    @ObservedObject var opencodeSettings = OpenCodeSettings.shared
    @State var opencodeProbeState: ProbeState = .idle
    @State var opencodeVersionString: String? = nil
    @State var opencodeResolvedPath: String? = nil
    @State var opencodeProbeDebounce: DispatchWorkItem? = nil
    // OpenCode Sessions directory override
    @AppStorage(PreferencesKey.Paths.opencodeSessionsRootOverride) var opencodeSessionsPath: String = ""
    @State var opencodeSessionsPathValid: Bool = true
    @State var opencodeSessionsPathDebounce: DispatchWorkItem? = nil
    // Hermes probe state
    @State var hermesProbeState: ProbeState = .idle
    @State var hermesVersionString: String? = nil
    @State var hermesResolvedPath: String? = nil
    @State var hermesProbeDebounce: DispatchWorkItem? = nil
    @AppStorage(PreferencesKey.Paths.hermesSessionsRootOverride) var hermesSessionsPath: String = ""
    @State var hermesSessionsPathValid: Bool = true
    @State var hermesSessionsPathDebounce: DispatchWorkItem? = nil

    // Copilot probe state
    @State var copilotProbeState: ProbeState = .idle
    @State var copilotVersionString: String? = nil
    @State var copilotResolvedPath: String? = nil
    @State var copilotProbeDebounce: DispatchWorkItem? = nil
    // Cursor probe state
    @State var cursorProbeState: ProbeState = .idle
    @State var cursorVersionString: String? = nil
    @State var cursorResolvedPath: String? = nil
    @State var cursorProbeDebounce: DispatchWorkItem? = nil
    @State var piProbeState: ProbeState = .idle
    @State var piVersionString: String? = nil
    @State var piResolvedPath: String? = nil
    @State var piProbeDebounce: DispatchWorkItem? = nil
    @State var kimiProbeState: ProbeState = .idle
    @State var kimiVersionString: String? = nil
    @State var kimiResolvedPath: String? = nil
    @State var kimiProbeDebounce: DispatchWorkItem? = nil
    @State var grokProbeState: ProbeState = .idle
    @State var grokVersionString: String? = nil
    @State var grokResolvedPath: String? = nil
    @State var grokProbeDebounce: DispatchWorkItem? = nil
    @State var qwenProbeState: ProbeState = .idle
    @State var qwenVersionString: String? = nil
    @State var qwenResolvedPath: String? = nil
    @State var qwenProbeDebounce: DispatchWorkItem? = nil
    @State var fxProbeState: ProbeState = .idle
    @State var fxVersionString: String? = nil
    @State var fxResolvedPath: String? = nil
    @State var fxProbeDebounce: DispatchWorkItem? = nil
    @State var fxActiveProbeRequest: FxProbeRequest? = nil
    @State var qwenActiveProbeRequest: QwenProbeRequest? = nil
    @State var devinProbeState: ProbeState = .idle
    @State var devinVersionString: String? = nil
    @State var devinResolvedPath: String? = nil
    @State var devinProbeDebounce: DispatchWorkItem? = nil
    @State var devinActiveProbeRequest: DevinProbeRequest? = nil
    @State var clineProbeState: ProbeState = .idle
    @State var clineVersionString: String? = nil
    @State var clineResolvedPath: String? = nil
    @State var clineProbeDebounce: DispatchWorkItem? = nil
    @State var clineActiveProbeRequest: ClineProbeRequest? = nil
    // Copilot sessions directory override
    @AppStorage(PreferencesKey.Paths.copilotSessionsRootOverride) var copilotSessionsPath: String = ""
    @State var copilotSessionsPathValid: Bool = true
    @State var copilotSessionsPathDebounce: DispatchWorkItem? = nil

    // Droid probe state
    @ObservedObject var droidSettings = DroidSettings.shared
    @State var droidProbeState: ProbeState = .idle
    @State var droidVersionString: String? = nil
    @State var droidResolvedPath: String? = nil
    @State var droidProbeDebounce: DispatchWorkItem? = nil
    // OpenClaw probe state
    @AppStorage(PreferencesKey.Paths.openClawBinaryOverride) var openClawBinaryPath: String = ""
    @State var openClawBinaryValid: Bool = true
    @State var openClawProbeState: ProbeState = .idle
    @State var openClawVersionString: String? = nil
    @State var openClawResolvedPath: String? = nil
    @State var openClawProbeDebounce: DispatchWorkItem? = nil

    // Droid sessions/projects roots
    @AppStorage(PreferencesKey.Paths.droidSessionsRootOverride) var droidSessionsPath: String = ""
    @State var droidSessionsPathValid: Bool = true
    @State var droidSessionsPathDebounce: DispatchWorkItem? = nil
    @AppStorage(PreferencesKey.Paths.droidProjectsRootOverride) var droidProjectsPath: String = ""
    @State var droidProjectsPathValid: Bool = true
    @State var droidProjectsPathDebounce: DispatchWorkItem? = nil
    // OpenClaw sessions root
    @AppStorage(PreferencesKey.Paths.openClawSessionsRootOverride) var openClawSessionsPath: String = ""
    @State var openClawSessionsPathValid: Bool = true
    @State var openClawSessionsPathDebounce: DispatchWorkItem? = nil
    @AppStorage(PreferencesKey.Paths.piSessionsRootOverride) var piSessionsPath: String = ""
    @State var piSessionsPathValid: Bool = true
    @State var piSessionsPathDebounce: DispatchWorkItem? = nil
    // Kimi Code sessions root
    @AppStorage(PreferencesKey.Paths.kimiSessionsRootOverride) var kimiSessionsPath: String = ""
    @State var kimiSessionsPathValid: Bool = true
    @State var kimiSessionsPathDebounce: DispatchWorkItem? = nil

    // Grok CLI sessions root
    @AppStorage(PreferencesKey.Paths.grokSessionsRootOverride) var grokSessionsPath: String = ""
    @State var grokSessionsPathValid: Bool = true
    @State var grokSessionsPathDebounce: DispatchWorkItem? = nil
    @AppStorage(QwenPreferencesKey.sessionsRootOverride) var qwenSessionsPath: String = ""
    @AppStorage(FxPreferencesKey.sessionsRootOverride) var fxSessionsPath: String = ""
    @State var fxSessionsPathValid: Bool = true
    @State var fxSessionsPathDebounce: DispatchWorkItem? = nil
    @State var qwenSessionsPathValid: Bool = true
    @State var qwenSessionsPathDebounce: DispatchWorkItem? = nil
    @AppStorage(DevinPreferencesKey.sessionsRootOverride) var devinSessionsPath: String = ""
    @State var devinSessionsPathValid: Bool = true
    @State var devinSessionsPathDebounce: DispatchWorkItem? = nil
    @State var clineSessionsPath: String = UserDefaults.standard.string(forKey: ClinePreferencesKey.sessionsRootOverride) ?? ""
    @State var deepSeekHarnessSessionsPath: String = UserDefaults.standard.string(forKey: DeepSeekHarnessSettings.Keys.rootOverride) ?? ""
    @State var clineSessionsPathValid: Bool = true
    @State var clineSessionsPathDebounce: DispatchWorkItem? = nil
    @State var deepSeekHarnessSessionsPathValid: Bool = true
    @State var deepSeekHarnessSessionsPathDebounce: DispatchWorkItem? = nil
    // Per-agent update flow state
    @State var agentUpdateCheckingSources: Set<SessionSource> = []
    @State var agentUpdatingSources: Set<SessionSource> = []

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $selectedTab) {
                // The app-wide panes: everything that configures no particular agent, with
                // About pulled out below so it can carry its own top padding. The
                // hand-listed "and not any of the twelve agent tabs" filter this replaces
                // had to be extended for every new source.
                ForEach(visibleTabs.filter { $0 != .about && $0.configuredSource == nil }, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.iconName)
                        .tag(tab)
                }
                Label(PreferencesTab.about.title, systemImage: PreferencesTab.about.iconName)
                    .padding(.top, 1)
                    .tag(PreferencesTab.about)
                Divider()
                // Two literal ForEach groups collapsed into the frozen order they
                // concatenated to; droid is absent because it is in `sidebarHiddenSources`.
                ForEach(PreferencesTab.sidebarAgentTabs, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.iconName)
                        .tag(tab)
                }
            }
            // Fix the sidebar width to avoid horizontal jumps when switching panes
            .navigationSplitViewColumnWidth(min: 200, ideal: 200, max: 200)
        } detail: {
            // Make content scrollable so footer actions remain visible on smaller panes
            VStack(spacing: 0) {
                ScrollView {
                    tabBody
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.bottom, 12)
                }
                Divider()
                footer
            }
        }
        .frame(width: 740, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            loadCurrentSettings()
            // Respect caller-provided tab, otherwise restore last selection
            if initialTabArg == .general, let restored = PreferencesTab(rawValue: lastSelectedTabRaw) {
                selectedTab = restored == .droidCLI ? .general : restored
            }
            // Trigger any probes needed for the initial/visible tab
            if let tab = selectedTab ?? .some(initialTabArg) { maybeProbe(for: tab) }
            if (selectedTab ?? initialTabArg) == .about {
                refreshCrashDiagnosticsState()
            }
        }
        // Keep UI feeling responsive when switching between panes
        .animation(.easeInOut(duration: 0.12), value: selectedTab)
        // NOTE: the old per-provider strip keys used to be force-synced here whenever the
        // usage master toggle flipped. Nothing ever read them, so the sync only served to
        // overwrite a choice the user had made. Footer visibility now lives in
        // Unified.showFooterUsage and is owned solely by its own toggle; a provider whose
        // tracking is off simply contributes no meter (see footerQuotas).
        .onChange(of: selectedTab) { _, newValue in
            guard let t = newValue else { return }
            lastSelectedTabRaw = t.rawValue
            maybeProbe(for: t)
            if t == .about {
                refreshCrashDiagnosticsState()
            }
        }
        .alert("Claude Usage Tracking (Experimental)", isPresented: $showClaudeExperimentalWarning) {
            Button("Cancel", role: .cancel) { }
                .help("Keep Claude usage tracking disabled")
            Button("Enable Anyway") {
                UserDefaults.standard.set(true, forKey: PreferencesKey.showClaudeUsageStrip)
                ClaudeUsageModel.shared.setEnabled(true)
            }
            .help("Enable the experimental Claude usage tracker despite the warning")
        } message: {
            Text("""
            This feature runs Claude Code headlessly via tmux to fetch `/usage` data (default: every 3 minutes while visible).

            Requirements: Claude CLI + tmux installed and authenticated

            Install tmux (via Homebrew):
              brew install tmux

            ⚠️ Warnings:
            - Experimental - may fail or cause slowdowns
            - Probing may count toward Claude Code usage limits
            - Disable immediately if you notice performance issues
            - First use requests file access permission (one-time)

            Privacy: Only reads usage percentages, no conversation data accessed.
            """)
        }
        .alert("Rebuild Core Index?", isPresented: $showCoreIndexRebuildConfirm) {
            Button("Rebuild", role: .destructive) {
                NotificationCenter.default.post(name: .requestCoreIndexRebuild, object: nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This rebuild purges cached core index data for all providers (including disabled ones), then rebuilds enabled providers. It can use significant CPU and may reduce responsiveness until complete.")
        }
    }

    // MARK: Layout chrome

    private var tabBody: some View {
        VStack(alignment: .leading, spacing: 24) {
            switch selectedTab ?? .general {
            case .general:
                generalTab
            case .usageTracking:
                usageTrackingTab
            case .limitAlerts:
                limitAlertsTab
            case .usageProbes:
                usageProbesTab
            case .menuBar:
                // The Menu Bar pane is retired with the old status item; old deep links land here.
                agentCockpitTab
            case .unified:
                unifiedTab
            case .advanced:
                advancedTab
            case .agentCockpit:
                agentCockpitTab
            case .codexCLI:
                codexCLITab
            case .claudeResume:
                claudeResumeTab
            case .opencode:
                openCodeTab
            case .antigravityCLI:
                antigravityCLITab
            case .hermesCLI:
                hermesCLITab
            case .copilotCLI:
                copilotCLITab
            case .droidCLI:
                droidCLITab
            case .openClawCLI:
                openClawCLITab
            case .cursor:
                cursorTab
            case .pi:
                piTab
            case .kimi:
                kimiTab
            case .grok:
                grokTab
            case .qwen:
                qwenTab
            case .devin:
                devinTab
            case .fx:
                fxTab
            case .cline:
                clineTab
            case .deepseekHarness:
                deepseekHarnessTab
            case .about:
                aboutTab
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .controlSize(.small)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer()
            Button("Reset to Defaults") { showingResetConfirm = true }
                .buttonStyle(.bordered)
                .help("Revert all settings to their original values")
            Button("Close", action: closeWindow)
                .buttonStyle(.borderedProminent)
                .help("Dismiss settings without additional changes")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .alert("Reset All Settings?", isPresented: $showingResetConfirm) {
            Button("Reset", role: .destructive) { resetToDefaults() }
                .help("Confirm and restore default settings across all tabs")
            Button("Cancel", role: .cancel) {}
                .help("Abort resetting preferences")
        } message: {
            Text("This will reset General, Sessions, Resume (Codex & Claude), Usage, and Menu Bar settings.")
        }
    }

    // MARK: Tabs





    // New Usage Tracking pane (combines usage strips and menu bar configuration)


    // New separate pane for terminal probes and cleanup








    // MARK: - Cleanup flash helpers
    func showCleanupFlash(_ text: String, color: Color) {
        cleanupFlashText = text
        cleanupFlashColor = color
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            withAnimation { cleanupFlashText = nil }
        }
    }
    func handleCleanupResult(_ res: ClaudeProbeProject.ResultStatus, manual: Bool) {
        // Immediate feedback is now handled by a result dialog fed from the notification listener.
        // Keep a subtle flash for non-modal cases (e.g., auto mode), but avoid double messaging.
        if !manual {
            switch res {
            case .success: showCleanupFlash("Deleted Claude probe project.", color: .green)
            case .notFound: showCleanupFlash("No Claude probe project to delete.", color: .secondary)
            case .unsafe: showCleanupFlash("Skipped: project contained non-probe sessions.", color: .orange)
            case .ioError: showCleanupFlash("Failed to delete probe project.", color: .red)
            case .disabled: break
            }
        }
    }
    func handleCodexCleanupResult(_ res: CodexProbeCleanup.ResultStatus) {
        // Manual deletion shows a modal dialog via the notification handler.
        // Avoid duplicating feedback in-pane here.
    }





    // MARK: Actions

    func loadCurrentSettings() {
        codexPath = indexer.sessionsRootOverride
        validateCodexPath()
        validateCodexActiveRegistryRootOverride()
        // Load Claude sessions override from defaults
        let cp = UserDefaults.standard.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride) ?? ""
        claudePath = cp
        validateClaudePath()
        modifiedDisplay = indexer.modifiedDisplay
        codexBinaryOverride = resumeSettings.binaryOverride
        validateBinaryOverride()
        defaultResumeDirectory = resumeSettings.defaultWorkingDirectory
        validateDefaultDirectory()
        preferredLaunchMode = resumeSettings.launchMode
        validateOpenClawBinaryPath()
        validateOpenClawSessionsPath()
        // Reset probe state; actual probing is triggered when related tab is shown
        probeState = .idle
        probeVersion = nil
        resolvedCodexPath = nil
    }

    func validateCodexPath() {
        guard !codexPath.isEmpty else {
            codexPathValid = true
            return
        }
        var isDir: ObjCBool = false
        codexPathValid = FileManager.default.fileExists(atPath: codexPath, isDirectory: &isDir) && isDir.boolValue
    }

    func validateCodexActiveRegistryRootOverride() {
        guard !codexActiveRegistryRootOverride.isEmpty else {
            codexActiveRegistryRootValid = true
            return
        }
        let expanded = (codexActiveRegistryRootOverride as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir)
        codexActiveRegistryRootValid = exists && isDir.boolValue
    }

    func commitCodexPathIfValid() {
        guard codexPathValid else { return }
        // Persist and refresh index once
        if indexer.sessionsRootOverride != codexPath {
            indexer.sessionsRootOverride = codexPath
            indexer.refresh()
        }
    }

    func pickCodexFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                codexPath = url.path
                validateCodexPath()
                commitCodexPathIfValid()
            }
        }
    }

    func pickCodexActiveRegistryFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Codex Active Registry Directory", comment: "Title in a file selection panel.")
        panel.message = String(localized: "Choose the folder that contains active-session presence JSON files.", comment: "Instructions in a file selection panel.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if !codexActiveRegistryRootOverride.isEmpty {
            let expanded = (codexActiveRegistryRootOverride as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded)
        } else if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            let expanded = (env as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded).appendingPathComponent("active")
        } else if let homeDir = FileManager.default.homeDirectoryForCurrentUser as URL? {
            panel.directoryURL = homeDir.appendingPathComponent(".codex/active")
        }

        panel.begin { response in
            if response == .OK, let url = panel.url {
                codexActiveRegistryRootOverride = url.path
                validateCodexActiveRegistryRootOverride()
            }
        }
    }

    func validateClaudePath() {
        guard !claudePath.isEmpty else {
            claudePathValid = true
            return
        }
        var isDir: ObjCBool = false
        claudePathValid = FileManager.default.fileExists(atPath: claudePath, isDirectory: &isDir) && isDir.boolValue
    }

    func commitClaudePathIfValid() {
        guard claudePathValid else { return }
        let current = UserDefaults.standard.string(forKey: PreferencesKey.Paths.claudeSessionsRootOverride) ?? ""
        if current != claudePath {
            UserDefaults.standard.set(claudePath, forKey: PreferencesKey.Paths.claudeSessionsRootOverride)
            // ClaudeSessionIndexer listens to UserDefaults changes and triggers its own refresh
        }
    }

    func pickClaudeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                claudePath = url.path
                validateClaudePath()
                commitClaudePathIfValid()
            }
        }
    }

    func validateBinaryOverride() {
        guard !codexBinaryOverride.isEmpty else {
            codexBinaryValid = true
            return
        }
        let expanded = (codexBinaryOverride as NSString).expandingTildeInPath
        codexBinaryValid = FileManager.default.isExecutableFile(atPath: expanded)
    }

    func commitCodexBinaryIfValid() {
        if codexBinaryOverride.isEmpty {
            // handled by Clear path
            return
        }
        if codexBinaryValid {
            resumeSettings.setBinaryOverride(codexBinaryOverride)
            scheduleCodexProbe()
        }
    }

    func pickCodexBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                codexBinaryOverride = url.path
                validateBinaryOverride()
                commitCodexBinaryIfValid()
            }
        }
    }

    func pickClaudeBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                claudeSettings.setBinaryPath(url.path)
            }
        }
    }

    func pickAntigravityBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                antigravitySettings.setBinaryOverride(url.path)
            }
        }
    }

    func validateDefaultDirectory() {
        guard !defaultResumeDirectory.isEmpty else {
            defaultResumeDirectoryValid = true
            return
        }
        var isDir: ObjCBool = false
        defaultResumeDirectoryValid = FileManager.default.fileExists(atPath: defaultResumeDirectory, isDirectory: &isDir) && isDir.boolValue
    }

    func pickDefaultDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                defaultResumeDirectory = url.path
                validateDefaultDirectory()
            }
        }
    }

    func resetToDefaults() {
        codexPath = ""
        indexer.sessionsRootOverride = ""
        validateCodexPath()

        indexer.setAppearance(.system)

        modifiedDisplay = .relative
        indexer.setModifiedDisplay(.relative)

        columnVisibility.restoreDefaults()

        codexBinaryOverride = ""
        resumeSettings.setBinaryOverride("")
        validateBinaryOverride()

        defaultResumeDirectory = ""
        resumeSettings.setDefaultWorkingDirectory("")
        validateDefaultDirectory()

        preferredLaunchMode = .terminal
        resumeSettings.setLaunchMode(.terminal)

        antigravitySettings.setBinaryOverride("")
        copilotSettings.setBinaryPath("")
        cursorSettings.setBinaryPath("")
        cursorSettings.setResolvedBinaryPath(nil)
        piSettings.setBinaryPath("")
        piSettings.clearResolvedBinary()
        kimiSettings.setBinaryPath("")
        kimiSettings.clearResolvedBinary()
        grokSettings.setBinaryPath("")
        grokSettings.clearResolvedBinary()
        qwenSettings.setBinaryPath("")
        qwenSettings.clearResolvedBinary()
        devinSettings.setBinaryPath("")
        devinSettings.clearResolvedBinary()
        fxSettings.setBinaryPath("")
        fxSettings.clearResolvedBinary()
        clineSettings.setBinaryPath("")
        droidSettings.setBinaryPath("")
        openClawBinaryPath = ""
        validateOpenClawBinaryPath()

        // Reset agent storage overrides
        copilotSessionsPath = ""
        droidSessionsPath = ""
        droidProjectsPath = ""
        openClawSessionsPath = ""
        piSessionsPath = ""
        kimiSessionsPath = ""
        grokSessionsPath = ""
        qwenSessionsPath = ""
        devinSessionsPath = ""
        fxSessionsPath = ""
        clineSessionsPath = ""
        UserDefaults.standard.removeObject(forKey: ClinePreferencesKey.sessionsRootOverride)
        deepSeekHarnessSessionsPath = ""
        UserDefaults.standard.removeObject(forKey: DeepSeekHarnessSettings.Keys.rootOverride)
        validateDroidSessionsPath()
        validateDroidProjectsPath()
        validateOpenClawSessionsPath()
        validatePiSessionsPath()
        validateKimiSessionsPath()
        validateGrokSessionsPath()
        validateQwenSessionsPath()
        validateDevinSessionsPath()
        validateFxSessionsPath()
        validateClineSessionsPath()
        validateDeepSeekHarnessSessionsPath()

        cockpitReduceTransparency = true
        usageLimitCockpitProjectionEnabled = true
        quotaMeterEnlarged = false
        quotaMeterChromeRaw = QuotaMeterChrome.onDemand.rawValue
        quotaMeterRunwayVisibilityRaw = QuotaMeterRunwayVisibility.automatic.rawValue
        quotaMeterHiddenProvidersRaw = QuotaMeterProviderVisibility.defaultRawValue
        antigravityUsageEnabled = false
        openCodeGoUsageEnabled = false
        quotaMeterOnTrackGlyphRaw = QuotaMeterOnTrackGlyph.smile.rawValue

        // Reset usage strip preferences
        UserDefaults.standard.set(false, forKey: PreferencesKey.showClaudeUsageStrip)
        ClaudeUsageModel.shared.setEnabled(false)

        // Re-probe after reset
        scheduleCodexProbe()
        scheduleClaudeProbe()
        scheduleAntigravityProbe()
        scheduleCopilotProbe()
        scheduleCursorProbe()
        scheduleDroidProbe()
        scheduleOpenClawProbe()
        schedulePiProbe()
        scheduleQwenProbe()
        scheduleDevinProbe()
        scheduleFxProbe()
        scheduleClineProbe()
    }

    func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    // MARK: - Agent Update Flow

    func isAgentUpdateBusy(_ source: SessionSource) -> Bool {
        agentUpdateCheckingSources.contains(source) || agentUpdatingSources.contains(source)
    }

    func agentUpdateButtonTitle(for source: SessionSource) -> LocalizedStringResource {
        if agentUpdatingSources.contains(source) { return "Updating..." }
        if agentUpdateCheckingSources.contains(source) { return "Checking..." }
        return "Update..."
    }

    func runAgentUpdateFlow(for source: SessionSource) {
        if isAgentUpdateBusy(source) { return }

        let resolved = resolvedBinaryPath(for: source)
        let custom = customBinaryPath(for: source)
        let service = agentUpdateService
        agentUpdateCheckingSources.insert(source)

        DispatchQueue.global(qos: .userInitiated).async {
            let result = service.checkForUpdates(
                source: source,
                resolvedBinaryPath: resolved,
                customBinaryPath: custom
            )
            DispatchQueue.main.async {
                self.agentUpdateCheckingSources.remove(source)
                self.handleAgentUpdateCheckResult(result)
            }
        }
    }

    func handleAgentUpdateCheckResult(_ result: AgentUpdateCheckResult) {
        switch result.status {
        case .upToDate:
            showUpdateAlert(
                title: "\(result.source.displayName): No Update Available",
                message: result.detailMessage
            )
        case .updateAvailable:
            let latest = result.latestVersion ?? "newer version"
            let shouldUpdate = showUpdateConfirmationAlert(
                title: "\(result.source.displayName) Update Available",
                message: "Update \(latest) is available via \(result.primaryManager.displayName).\n\n\(result.detailMessage)\n\nUpdate now?"
            )
            if shouldUpdate {
                runAgentUpdate(source: result.source, manager: result.primaryManager, packageIdentifier: result.packageIdentifier)
            }
        case .builtInUpdaterAvailable:
            let shouldUpdate = showUpdateConfirmationAlert(
                title: "\(result.source.displayName): Built-in Updater",
                message: "\(result.detailMessage)\n\nRun the built-in updater now?"
            )
            if shouldUpdate {
                runAgentUpdate(source: result.source, manager: result.primaryManager, packageIdentifier: result.packageIdentifier)
            }
        case .noPackageManagerDetected, .latestVersionUnavailable, .unsupportedForManager, .failed:
            showUpdateAlert(
                title: "\(result.source.displayName): Update Check",
                message: result.detailMessage
            )
        }
    }

    func runAgentUpdate(source: SessionSource, manager: AgentPackageManager, packageIdentifier: String? = nil) {
        if isAgentUpdateBusy(source) { return }
        let service = agentUpdateService
        agentUpdatingSources.insert(source)

        DispatchQueue.global(qos: .userInitiated).async {
            let result = service.performUpdate(source: source, manager: manager, packageIdentifier: packageIdentifier)
            DispatchQueue.main.async {
                self.agentUpdatingSources.remove(source)
                self.handleAgentUpdateExecutionResult(result)
            }
        }
    }

    func handleAgentUpdateExecutionResult(_ result: AgentUpdateExecutionResult) {
        if result.success {
            showUpdateAlert(
                title: "\(result.source.displayName): Update Complete",
                message: result.detailMessage
            )
            reprobeAgentBinary(result.source)
            return
        }

        let stderr = trimmedForAlert(result.stderr)
        let stdout = trimmedForAlert(result.stdout)
        var details = result.detailMessage
        if !stderr.isEmpty {
            details += "\n\nstderr:\n\(stderr)"
        } else if !stdout.isEmpty {
            details += "\n\noutput:\n\(stdout)"
        }
        showUpdateAlert(
            title: "\(result.source.displayName): Update Failed",
            message: details
        )
    }

    func reprobeAgentBinary(_ source: SessionSource) {
        switch source {
        case .codex: scheduleCodexProbe()
        case .claude: scheduleClaudeProbe()
        case .antigravity: scheduleAntigravityProbe()
        case .opencode: scheduleOpenCodeProbe()
        case .hermes: scheduleHermesProbe()
        case .copilot: scheduleCopilotProbe()
        case .droid: scheduleDroidProbe()
        case .openclaw: scheduleOpenClawProbe()
        case .cursor: scheduleCursorProbe()
        case .pi: schedulePiProbe()
        case .kimi: scheduleKimiProbe()
        case .grok: scheduleGrokProbe()
        case .qwen: scheduleQwenProbe()
        case .devin: scheduleDevinProbe()
        case .fx: scheduleFxProbe()
        case .cline: scheduleClineProbe()
        case .deepseekHarness: break
        }
    }

    func resolvedBinaryPath(for source: SessionSource) -> String? {
        switch source {
        case .codex:
            return resolvedCodexPath
        case .claude:
            return claudeResolvedPath
        case .antigravity:
            return antigravityResolvedPath
        case .opencode:
            return opencodeResolvedPath
        case .hermes:
            return hermesResolvedPath
        case .copilot:
            return copilotResolvedPath
        case .droid:
            return droidResolvedPath
        case .openclaw:
            return openClawResolvedPath
        case .cursor:
            return cursorResolvedPath
        case .pi:
            return piResolvedPath
        case .kimi:
            return kimiResolvedPath
        case .grok:
            return grokResolvedPath
        case .qwen:
            return qwenResolvedPath
        case .devin:
            return devinResolvedPath
        case .fx:
            return fxResolvedPath
        case .cline:
            return clineResolvedPath
        case .deepseekHarness:
            return nil
        }
    }

    func customBinaryPath(for source: SessionSource) -> String? {
        switch source {
        case .codex:
            let value = codexBinaryOverride.isEmpty ? resumeSettings.binaryOverride : codexBinaryOverride
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .claude:
            let value = claudeSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .antigravity:
            let value = antigravitySettings.binaryOverride
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .opencode:
            let value = opencodeSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .hermes:
            let value = hermesSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .copilot:
            let value = copilotSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .droid:
            let value = droidSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .openclaw:
            let value = openClawBinaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .cursor:
            let value = cursorSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .pi:
            let value = piSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .kimi:
            let value = kimiSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .grok:
            let value = grokSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .qwen:
            let value = qwenSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .devin:
            let value = devinSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .fx:
            let value = fxSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .cline:
            let value = clineSettings.binaryPath
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        case .deepseekHarness:
            return nil
        }
    }

    func showUpdateConfirmationAlert(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Update", comment: "Confirmation button in an update alert."))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button in an update alert."))
        return alert.runModal() == .alertFirstButtonReturn
    }

    func showUpdateAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "OK", comment: "Confirmation button in an error alert."))
        _ = alert.runModal()
    }

    func trimmedForAlert(_ text: String, maxLength: Int = 1400) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= maxLength { return trimmed }
        let index = trimmed.index(trimmed.startIndex, offsetBy: maxLength)
        return String(trimmed[..<index]) + "\n…"
    }

    // MARK: - Crash diagnostics

    func refreshCrashDiagnosticsState() {
        Task {
            let snapshot = await CrashReportingService.shared.diagnosticsSnapshot()
            await MainActor.run {
                crashPendingCount = snapshot.pendingCount
                crashLastDetectedAt = snapshot.lastDetectedAt
                crashLastSendAt = snapshot.lastSendAt
                crashLastSendError = snapshot.lastSendError
            }
        }
    }

    func sendPendingCrashReports() {
        if isCrashSendRunning { return }
        isCrashSendRunning = true
        Task {
            let recipient = "jazzyalex@gmail.com"
            let maybeURL = await CrashReportingService.shared.supportEmailDraftURL(recipient: recipient)
            guard let url = maybeURL else {
                await CrashReportingService.shared.setLastEmailError("Failed to build email draft URL.")
                await MainActor.run {
                    isCrashSendRunning = false
                    crashSendResultMessage = "Could not prepare the email draft."
                    showCrashSendResult = true
                }
                refreshCrashDiagnosticsState()
                return
            }

            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            if opened {
                await CrashReportingService.shared.markEmailDraftOpened()
            } else {
                await CrashReportingService.shared.setLastEmailError("Could not open the default email app.")
            }

            await MainActor.run {
                isCrashSendRunning = false
                if opened {
                    if crashPendingCount > 0 {
                        crashSendResultMessage = "Opened an email draft to \(recipient) with the latest crash report in the message body."
                    } else {
                        crashSendResultMessage = "Opened an email draft to \(recipient). No pending crash report was available."
                    }
                } else {
                    crashSendResultMessage = "Unable to open the email draft."
                }
                showCrashSendResult = true
            }
            refreshCrashDiagnosticsState()
        }
    }

    func exportLatestCrashReport() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "agent-sessions-crash-report-\(Int(Date().timeIntervalSince1970)).json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await CrashReportingService.shared.exportLatestPendingReport(to: url)
                } catch {
                    await MainActor.run {
                        crashExportErrorMessage = error.localizedDescription
                        showCrashExportError = true
                    }
                }
            }
        }
    }

    func clearPendingCrashReports() {
        Task {
            await CrashReportingService.shared.clearPendingReports()
            refreshCrashDiagnosticsState()
        }
    }

}

// MARK: - Tabs

enum PreferencesTab: String, CaseIterable, Identifiable {
    case general
    case usageTracking
    case limitAlerts
    case usageProbes
    case menuBar
    case unified
    case advanced
    case agentCockpit
    case codexCLI
    case claudeResume
    case opencode
    case antigravityCLI
    case hermesCLI
    case copilotCLI
    case droidCLI
    case openClawCLI
    case cursor
    case pi
    case kimi
    case grok
    case qwen
    case devin
    case fx
    case cline
    case deepseekHarness
    case about

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .general: return "General"
        case .usageTracking: return "Usage Tracking"
        case .limitAlerts: return "Limit Alerts"
        case .usageProbes: return "Usage Probes"
        case .menuBar: return "Menu Bar"
        case .unified: return "Unified Window"
        case .advanced: return "Advanced"
        case .agentCockpit: return "Quota Meter"
        case .codexCLI: return "Codex CLI"
        case .claudeResume: return "Claude Code"
        case .opencode: return "OpenCode"
        case .antigravityCLI: return "Antigravity CLI"
        case .hermesCLI: return "Hermes"
        case .copilotCLI: return "GitHub Copilot CLI"
        case .droidCLI: return "Droid"
        case .openClawCLI: return "OpenClaw"
        case .cursor: return "Cursor"
        case .pi: return "Pi"
        case .kimi: return "Kimi Code"
        case .grok: return "Grok CLI"
        case .qwen: return "Qwen Code"
        case .devin: return "Devin CLI"
        case .fx: return "fx"
        case .cline: return "Cline"
        case .deepseekHarness: return "DeepSeek"
        case .about: return "About"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "gearshape"
        case .usageTracking: return "chart.bar"
        case .limitAlerts: return "bell.badge"
        case .usageProbes: return "wrench.and.screwdriver"
        case .menuBar: return "menubar.rectangle"
        case .unified: return "square.grid.2x2"
        case .advanced: return "gearshape.2"
        case .agentCockpit: return "rectangle.3.group"
        case .codexCLI: return "terminal"
        case .claudeResume: return "c.square"
        case .opencode: return "chevron.left.slash.chevron.right"
        case .antigravityCLI: return "sparkles"
        case .hermesCLI: return "brain"
        case .copilotCLI: return "bolt.horizontal.circle"
        case .droidCLI: return "d.circle"
        case .openClawCLI: return "o.circle"
        case .cursor: return "cursorarrow.rays"
        case .pi: return "p.circle"
        case .kimi: return "k.circle"
        case .grok: return "g.circle"
        case .qwen: return "q.circle"
        case .devin: return "cpu"
        case .fx: return "f.circle"
        case .cline: return "c.circle"
        case .deepseekHarness: return "d.circle"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Tab ↔ source mapping (K13)
//
// `title` and `iconName` above stay hand-written. They are *not* `source.displayName` /
// `source.iconName`: several panes deliberately differ ("Antigravity CLI" vs
// "Antigravity", "GitHub Copilot CLI" vs "Copilot CLI", claude's `c.square` vs `command`,
// openclaw's `o.circle` vs `pawprint`), and this task may not change a rendered value.
// Both switches are already exhaustive over `PreferencesTab`, so neither can grow a silent
// hole; what was missing — and is added here — is the link from a *source* to its pane.
extension PreferencesTab {
    /// The settings pane that configures `source`. One exhaustive switch: a new
    /// source has to declare its pane here rather than silently having none.
    init(source: SessionSource) {
        switch source {
        case .codex:       self = .codexCLI
        case .claude:      self = .claudeResume
        case .antigravity: self = .antigravityCLI
        case .opencode:    self = .opencode
        case .hermes:      self = .hermesCLI
        case .copilot:     self = .copilotCLI
        case .droid:       self = .droidCLI
        case .openclaw:    self = .openClawCLI
        case .cursor:      self = .cursor
        case .pi:          self = .pi
        case .kimi:        self = .kimi
        case .grok:        self = .grok
        case .qwen:        self = .qwen
        case .devin:       self = .devin
        case .fx:          self = .fx
        case .cline:       self = .cline
        case .deepseekHarness: self = .deepseekHarness
        }
    }

    /// The source this pane configures, or nil for the app-wide panes. Reverse of
    /// `init(source:)`; `ViewRegistryDerivationTests` pins the round trip. The sidebar's
    /// first `ForEach` filters on this instead of listing every agent tab by hand.
    var configuredSource: SessionSource? {
        switch self {
        case .general, .usageTracking, .limitAlerts, .usageProbes,
             .menuBar, .unified, .advanced, .agentCockpit, .about:
            return nil
        case .codexCLI:        return .codex
        case .claudeResume:    return .claude
        case .antigravityCLI:  return .antigravity
        case .opencode:        return .opencode
        case .hermesCLI:       return .hermes
        case .copilotCLI:      return .copilot
        case .droidCLI:        return .droid
        case .openClawCLI:     return .openclaw
        case .cursor:          return .cursor
        case .pi:              return .pi
        case .kimi:            return .kimi
        case .grok:            return .grok
        case .qwen:            return .qwen
        case .devin:           return .devin
        case .fx:              return .fx
        case .cline:           return .cline
        case .deepseekHarness: return .deepseekHarness
        }
    }

    /// §8.7: Droid's pane exists and is still reachable (`selectedTab = .droidCLI`), but it
    /// is deliberately kept out of the sidebar. This set is the single place that says so —
    /// the sidebar used to express it by simply omitting `.droidCLI` from two literals.
    static let sidebarHiddenSources: Set<SessionSource> = [.droid]

    /// The agent panes in sidebar order. Frozen history, NOT registry order: these rows
    /// have shipped in this sequence and reordering them would move settings under the
    /// user. Only the *membership* is derived — `ViewRegistryDerivationTests` asserts this
    /// is exactly `SessionSource.allCases` minus `sidebarHiddenSources`, so a new source
    /// that forgets its row fails there instead of vanishing from Settings.
    static let sidebarAgentSources: [SessionSource] = [
        .codex, .claude, .opencode, .antigravity, .copilot,
        .cursor, .pi, .kimi, .grok, .qwen, .devin, .hermes, .openclaw, .fx, .cline, .deepseekHarness
    ]

    static var sidebarAgentTabs: [PreferencesTab] {
        sidebarAgentSources.map(PreferencesTab.init(source:))
    }

    /// The app-wide panes, in sidebar order.
    static let generalSidebarTabs: [PreferencesTab] = [
        .general, .agentCockpit, .unified, .usageTracking,
        .limitAlerts, .usageProbes, .advanced, .about
    ]
}

private extension PreferencesView {
    // Sidebar order: General → Quota Meter → Unified Window → Usage Tracking → Limit Alerts → Usage Probes → Advanced → About → Agents
    var visibleTabs: [PreferencesTab] {
        PreferencesTab.generalSidebarTabs + PreferencesTab.sidebarAgentTabs
    }
}

// MARK: - Probe helpers

extension PreferencesView {
    enum ProbeState { case idle, probing, success, failure }

    func probeCodex() {
        if probeState == .probing { return }
        probeState = .probing
        probeVersion = nil
        resolvedCodexPath = nil
        let override = codexBinaryOverride.isEmpty ? (resumeSettings.binaryOverride) : codexBinaryOverride
        DispatchQueue.global(qos: .userInitiated).async {
            let env = CodexCLIEnvironment()
            let result = env.probeVersion(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let data):
                    self.probeVersion = data.version
                    self.resolvedCodexPath = data.binaryURL.path
                    self.probeState = .success
                    self.codexCLIAvailable = true
                case .failure:
                    self.probeVersion = nil
                    self.resolvedCodexPath = nil
                    self.probeState = .failure
                    self.codexCLIAvailable = false
                }
            }
        }
    }

    func probeClaude() {
        if claudeProbeState == .probing { return }
        claudeProbeState = .probing
        claudeVersionString = nil
        claudeResolvedPath = nil
        let override = claudeSettings.binaryPath.isEmpty ? nil : claudeSettings.binaryPath
        DispatchQueue.global(qos: .userInitiated).async {
            let env = ClaudeCLIEnvironment()
            let result = env.probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.claudeVersionString = res.versionString
                    self.claudeResolvedPath = res.binaryURL.path
                    self.claudeProbeState = .success
                    self.claudeCLIAvailable = true
                case .failure:
                    self.claudeVersionString = nil
                    self.claudeResolvedPath = nil
                    self.claudeProbeState = .failure
                    self.claudeCLIAvailable = false
                }
            }
        }
    }

    func probeAntigravity() {
        if antigravityProbeState == .probing { return }
        antigravityProbeState = .probing
        antigravityVersionString = nil
        antigravityResolvedPath = nil
        let override = antigravitySettings.binaryOverride.isEmpty ? nil : antigravitySettings.binaryOverride
        DispatchQueue.global(qos: .userInitiated).async {
            let env = AntigravityCLIEnvironment()
            let result = env.probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.antigravityVersionString = res.versionString
                    self.antigravityResolvedPath = res.binaryURL.path
                    self.antigravityProbeState = .success
                    self.antigravityCLIAvailable = true
                case .failure:
                    self.antigravityVersionString = nil
                    self.antigravityResolvedPath = nil
                    self.antigravityProbeState = .failure
                    self.antigravityCLIAvailable = false
                }
            }
        }
    }

    func probeDroid() {
        if droidProbeState == .probing { return }
        droidProbeState = .probing
        droidVersionString = nil
        droidResolvedPath = nil
        let override = droidSettings.binaryPath.isEmpty ? nil : droidSettings.binaryPath
        DispatchQueue.global(qos: .userInitiated).async {
            let env = DroidCLIEnvironment()
            let result = env.probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.droidVersionString = res.versionString
                    self.droidResolvedPath = res.binaryURL.path
                    self.droidProbeState = .success
                    self.droidCLIAvailable = true
                case .failure:
                    self.droidVersionString = nil
                    self.droidResolvedPath = nil
                    self.droidProbeState = .failure
                    self.droidCLIAvailable = false
                }
            }
        }
    }

    func probeCline() {
        guard clineActiveProbeRequest == nil else { return }
        startClineProbe(clineSettings.currentProbeRequest(), resetPresentation: true)
    }

    private func startClineProbe(_ request: ClineProbeRequest, resetPresentation: Bool) {
        clineActiveProbeRequest = request
        if resetPresentation {
            clineProbeState = .probing
            clineVersionString = nil
            clineResolvedPath = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let env = ClineCLIEnvironment()
            let result = env.probe(customPath: request.binaryOverride)
            DispatchQueue.main.async {
                guard self.clineActiveProbeRequest == request else { return }
                switch self.clineSettings.acceptProbeCompletion(result, for: request) {
                case .stale(let currentRequest):
                    self.startClineProbe(currentRequest, resetPresentation: false)
                    return
                case .accepted:
                    self.clineActiveProbeRequest = nil
                }

                switch result {
                case .success(let res):
                    self.clineVersionString = res.versionString
                    self.clineResolvedPath = res.binaryURL.path
                    self.clineProbeState = .success
                    self.clineCLIAvailable = true
                case .failure:
                    self.clineVersionString = nil
                    self.clineResolvedPath = nil
                    self.clineProbeState = .failure
                    self.clineCLIAvailable = false
                }
            }
        }
    }

    func probeCursor() {
        if cursorProbeState == .probing { return }
        cursorProbeState = .probing
        cursorVersionString = nil
        cursorResolvedPath = nil
        let override = cursorSettings.binaryPath.isEmpty ? nil : cursorSettings.binaryPath
        let isAutoProbe = override == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let env = CursorCLIEnvironment()
            let result = env.probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.cursorVersionString = res.versionString
                    self.cursorResolvedPath = res.binaryURL.path
                    if isAutoProbe {
                        self.cursorSettings.setResolvedBinary(res.binaryURL.path,
                                                              supportsResume: res.supportsResume,
                                                              supportsContinue: res.supportsContinue)
                    }
                    self.cursorProbeState = .success
                    self.cursorCLIAvailable = true
                case .failure:
                    self.cursorVersionString = nil
                    self.cursorResolvedPath = nil
                    if isAutoProbe {
                        self.cursorSettings.setResolvedBinaryPath(nil)
                    }
                    self.cursorProbeState = .failure
                    self.cursorCLIAvailable = false
                }
            }
        }
    }

    func probePi() {
        if piProbeState == .probing { return }
        piProbeState = .probing
        piVersionString = nil
        piResolvedPath = nil
        let override = piSettings.binaryPath.isEmpty ? nil : piSettings.binaryPath
        let isAutoProbe = override == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = PiCLIEnvironment().probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.piVersionString = res.versionString
                    self.piResolvedPath = res.binaryURL.path
                    if isAutoProbe {
                        self.piSettings.setResolvedBinary(res.binaryURL.path,
                                                          supportsSession: res.supportsSession,
                                                          supportsResume: res.supportsResume,
                                                          supportsContinue: res.supportsContinue)
                    }
                    self.piProbeState = .success
                    self.piCLIAvailable = true
                case .failure:
                    self.piVersionString = nil
                    self.piResolvedPath = nil
                    if isAutoProbe {
                        self.piSettings.clearResolvedBinary()
                    }
                    self.piProbeState = .failure
                    self.piCLIAvailable = false
                }
            }
        }
    }

    func probeKimi() {
        if kimiProbeState == .probing { return }
        kimiProbeState = .probing
        kimiVersionString = nil
        kimiResolvedPath = nil
        let override = kimiSettings.binaryPath.isEmpty ? nil : kimiSettings.binaryPath
        let isAutoProbe = override == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = KimiCLIEnvironment().probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.kimiVersionString = res.versionString
                    self.kimiResolvedPath = res.binaryURL.path
                    if isAutoProbe {
                        self.kimiSettings.setResolvedBinary(res.binaryURL.path,
                                                            supportsSession: res.supportsSession,
                                                            supportsContinue: res.supportsContinue)
                    }
                    self.kimiProbeState = .success
                    self.kimiCLIAvailable = true
                case .failure:
                    self.kimiVersionString = nil
                    self.kimiResolvedPath = nil
                    if isAutoProbe {
                        self.kimiSettings.clearResolvedBinary()
                    }
                    self.kimiProbeState = .failure
                    self.kimiCLIAvailable = false
                }
            }
        }
    }

    func probeGrok() {
        if grokProbeState == .probing { return }
        grokProbeState = .probing
        grokVersionString = nil
        grokResolvedPath = nil
        let override = grokSettings.binaryPath.isEmpty ? nil : grokSettings.binaryPath
        let isAutoProbe = override == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = GrokCLIEnvironment().probe(customPath: override)
            DispatchQueue.main.async {
                switch result {
                case .success(let res):
                    self.grokVersionString = res.versionString
                    self.grokResolvedPath = res.binaryURL.path
                    if isAutoProbe {
                        self.grokSettings.setResolvedBinary(res.binaryURL.path,
                                                            supportsResume: res.supportsResume,
                                                            supportsContinue: res.supportsContinue)
                    }
                    self.grokProbeState = .success
                    self.grokCLIAvailable = true
                case .failure:
                    self.grokVersionString = nil
                    self.grokResolvedPath = nil
                    if isAutoProbe {
                        self.grokSettings.clearResolvedBinary()
                    }
                    self.grokProbeState = .failure
                    self.grokCLIAvailable = false
                }
            }
        }
    }

    func probeQwen() {
        guard qwenActiveProbeRequest == nil else { return }
        startQwenProbe(qwenSettings.currentProbeRequest(), resetPresentation: true)
    }

    func probeFx() {
        guard fxActiveProbeRequest == nil else { return }
        startFxProbe(fxSettings.currentProbeRequest(), resetPresentation: true)
    }

    private func startFxProbe(_ request: FxProbeRequest, resetPresentation: Bool) {
        fxActiveProbeRequest = request
        if resetPresentation {
            fxProbeState = .probing
            fxVersionString = nil
            fxResolvedPath = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = FxCLIEnvironment().probe(customPath: request.binaryOverride)
            DispatchQueue.main.async {
                guard self.fxActiveProbeRequest == request else { return }
                switch self.fxSettings.acceptProbeCompletion(result, for: request) {
                case .stale(let currentRequest):
                    // Keep the presentation in its existing probing state. The stale
                    // result must not flash success/failure or change persisted flags.
                    self.startFxProbe(currentRequest, resetPresentation: false)
                    return
                case .accepted:
                    self.fxActiveProbeRequest = nil
                }

                switch result {
                case .success(let resolved):
                    self.fxVersionString = resolved.versionString
                    self.fxResolvedPath = resolved.binaryURL.path
                    self.fxProbeState = .success
                    self.fxCLIAvailable = true
                case .failure:
                    self.fxVersionString = nil
                    self.fxResolvedPath = nil
                    self.fxProbeState = .failure
                    self.fxCLIAvailable = false
                }
            }
        }
    }

    private func startQwenProbe(_ request: QwenProbeRequest, resetPresentation: Bool) {
        qwenActiveProbeRequest = request
        if resetPresentation {
            qwenProbeState = .probing
            qwenVersionString = nil
            qwenResolvedPath = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = QwenCLIEnvironment().probe(customPath: request.binaryOverride)
            DispatchQueue.main.async {
                guard self.qwenActiveProbeRequest == request else { return }
                switch self.qwenSettings.acceptProbeCompletion(result, for: request) {
                case .stale(let currentRequest):
                    // Keep the presentation in its existing probing state. The stale
                    // result must not flash success/failure or change persisted flags.
                    self.startQwenProbe(currentRequest, resetPresentation: false)
                    return
                case .accepted:
                    self.qwenActiveProbeRequest = nil
                }

                switch result {
                case .success(let resolved):
                    self.qwenVersionString = resolved.versionString
                    self.qwenResolvedPath = resolved.binaryURL.path
                    self.qwenProbeState = .success
                    self.qwenCLIAvailable = true
                case .failure:
                    self.qwenVersionString = nil
                    self.qwenResolvedPath = nil
                    self.qwenProbeState = .failure
                    self.qwenCLIAvailable = false
                }
            }
        }
    }

    func probeDevin() {
        guard devinActiveProbeRequest == nil else { return }
        startDevinProbe(devinSettings.currentProbeRequest(), resetPresentation: true)
    }

    private func startDevinProbe(_ request: DevinProbeRequest, resetPresentation: Bool) {
        devinActiveProbeRequest = request
        if resetPresentation {
            devinProbeState = .probing
            devinVersionString = nil
            devinResolvedPath = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DevinCLIEnvironment().probe(customPath: request.binaryOverride)
            DispatchQueue.main.async {
                guard self.devinActiveProbeRequest == request else { return }
                switch self.devinSettings.acceptProbeCompletion(result, for: request) {
                case .stale(let currentRequest):
                    // Keep the presentation in its existing probing state. The stale
                    // result must not flash success/failure or change persisted flags.
                    self.startDevinProbe(currentRequest, resetPresentation: false)
                    return
                case .accepted:
                    self.devinActiveProbeRequest = nil
                }

                switch result {
                case .success(let res):
                    self.devinVersionString = res.versionString
                    self.devinResolvedPath = res.binaryURL.path
                    self.devinProbeState = .success
                    self.devinCLIAvailable = true
                case .failure:
                    self.devinVersionString = nil
                    self.devinResolvedPath = nil
                    self.devinProbeState = .failure
                    self.devinCLIAvailable = false
                }
            }
        }
    }

    func probeOpenClaw() {
        if openClawProbeState == .probing { return }
        openClawProbeState = .probing
        openClawVersionString = nil
        openClawResolvedPath = nil
        let override = openClawBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = probeOpenClawEnvironment(customPath: override.isEmpty ? nil : override)
            DispatchQueue.main.async {
                switch result {
                case .success(let resolved):
                    self.openClawVersionString = resolved.version
                    self.openClawResolvedPath = resolved.binary.path
                    self.openClawProbeState = .success
                case .failure:
                    self.openClawVersionString = nil
                    self.openClawResolvedPath = nil
                    self.openClawProbeState = .failure
                }
            }
        }
    }

    // Trigger background probes only when a relevant pane is active
    func maybeProbe(for tab: PreferencesTab) {
        switch tab {
        case .codexCLI, .usageTracking:
            if probeVersion == nil && probeState != .probing { probeCodex() }
        case .claudeResume:
            if claudeVersionString == nil && claudeProbeState != .probing { probeClaude() }
        case .opencode:
            if opencodeVersionString == nil && opencodeProbeState != .probing { probeOpenCode() }
        case .antigravityCLI:
            if antigravityVersionString == nil && antigravityProbeState != .probing { probeAntigravity() }
        case .hermesCLI:
            if hermesVersionString == nil && hermesProbeState != .probing { probeHermes() }
        case .copilotCLI:
            if copilotVersionString == nil && copilotProbeState != .probing { probeCopilot() }
        case .droidCLI:
            if droidVersionString == nil && droidProbeState != .probing { probeDroid() }
        case .openClawCLI:
            if openClawVersionString == nil && openClawProbeState != .probing { probeOpenClaw() }
        case .cursor:
            if cursorVersionString == nil && cursorProbeState != .probing { probeCursor() }
        case .pi:
            if piVersionString == nil && piProbeState != .probing { probePi() }
        case .kimi:
            if kimiVersionString == nil && kimiProbeState != .probing { probeKimi() }
        case .grok:
            if grokVersionString == nil && grokProbeState != .probing { probeGrok() }
        case .qwen:
            if qwenVersionString == nil && qwenProbeState != .probing { probeQwen() }
        case .devin:
            if devinVersionString == nil && devinProbeState != .probing { probeDevin() }
        case .fx:
            if fxVersionString == nil && fxProbeState != .probing { probeFx() }
        case .cline:
            if clineVersionString == nil && clineProbeState != .probing { probeCline() }
        case .deepseekHarness:
            break
        case .menuBar, .limitAlerts, .usageProbes, .general, .unified, .advanced, .agentCockpit, .about:
            break
        }
    }

    func scheduleCodexProbe() {
        codexProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeCodex() }
        codexProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleClaudeProbe() {
        claudeProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeClaude() }
        claudeProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleAntigravityProbe() {
        antigravityProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeAntigravity() }
        antigravityProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleCopilotProbe() {
        copilotProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeCopilot() }
        copilotProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleDroidProbe() {
        droidProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeDroid() }
        droidProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleCursorProbe() {
        cursorProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeCursor() }
        cursorProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func schedulePiProbe() {
        piProbeDebounce?.cancel()
        let work = DispatchWorkItem { probePi() }
        piProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleKimiProbe() {
        kimiProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeKimi() }
        kimiProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleGrokProbe() {
        grokProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeGrok() }
        grokProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleQwenProbe() {
        qwenProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeQwen() }
        qwenProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleDevinProbe() {
        devinProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeDevin() }
        devinProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleFxProbe() {
        fxProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeFx() }
        fxProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleClineProbe() {
        clineProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeCline() }
        clineProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func scheduleOpenClawProbe() {
        openClawProbeDebounce?.cancel()
        let work = DispatchWorkItem { probeOpenClaw() }
        openClawProbeDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}

private extension PreferencesView {
    struct OpenClawProbeResult {
        let version: String
        let binary: URL
    }

    func probeOpenClawEnvironment(customPath: String?) -> Result<OpenClawProbeResult, Error> {
        guard let binary = resolveOpenClawBinary(customPath: customPath) else {
            return .failure(OpenClawProbeError.binaryNotFound)
        }
        guard let version = openClawVersionString(for: binary) else {
            return .failure(OpenClawProbeError.versionQueryFailed)
        }
        return .success(OpenClawProbeResult(version: version, binary: binary))
    }

    func resolveOpenClawBinary(customPath: String?) -> URL? {
        if let customPath, !customPath.isEmpty {
            let expanded = (customPath as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }

        if let loginOpenClaw = whichViaLoginShell("openclaw"),
           FileManager.default.isExecutableFile(atPath: loginOpenClaw) {
            return URL(fileURLWithPath: loginOpenClaw)
        }
        if let loginClawdbot = whichViaLoginShell("clawdbot"),
           FileManager.default.isExecutableFile(atPath: loginClawdbot) {
            return URL(fileURLWithPath: loginClawdbot)
        }

        if let openClaw = whichInCurrentPath("openclaw") {
            return URL(fileURLWithPath: openClaw)
        }
        if let clawdbot = whichInCurrentPath("clawdbot") {
            return URL(fileURLWithPath: clawdbot)
        }

        for candidate in ["/opt/homebrew/bin/openclaw", "/usr/local/bin/openclaw", "/opt/homebrew/bin/clawdbot", "/usr/local/bin/clawdbot"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }

        return nil
    }

    func openClawVersionString(for binaryURL: URL) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let escapedBinary = shellEscape(binaryURL.path)
        let versionResult = runOpenClawCommand([shell, "-lic", "\(escapedBinary) --version"])
        if versionResult.status == 0 {
            let text = (versionResult.stdout + "\n" + versionResult.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "unknown" : text
        }
        let fallbackResult = runOpenClawCommand([shell, "-lic", "\(escapedBinary) version"])
        guard fallbackResult.status == 0 else { return nil }
        let fallbackText = (fallbackResult.stdout + "\n" + fallbackResult.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        return fallbackText.isEmpty ? "unknown" : fallbackText
    }

    func whichInCurrentPath(_ command: String) -> String? {
        guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
        for component in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(component), isDirectory: true).appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        return nil
    }

    func whichViaLoginShell(_ command: String) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let result = runOpenClawCommand([shell, "-lic", "command -v \(command) || true"])
        let resolved = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolved.isEmpty, resolved != command else { return nil }
        return resolved.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    func runOpenClawCommand(_ argv: [String]) -> (status: Int32, stdout: String, stderr: String) {
        guard let executable = argv.first else { return (127, "", "No command provided") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(argv.dropFirst())
        process.environment = ProcessInfo.processInfo.environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (127, "", error.localizedDescription)
        }
        process.waitForExit()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let outString = String(data: outData, encoding: .utf8) ?? ""
        let errString = String(data: errData, encoding: .utf8) ?? ""
        return (process.terminationStatus, outString, errString)
    }

    func shellEscape(_ value: String) -> String {
        if value.isEmpty { return "''" }
        if !value.contains("'") { return "'\(value)'" }
        return "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

private enum OpenClawProbeError: Error {
    case binaryNotFound
    case versionQueryFailed
}
