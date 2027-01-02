import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

extension Notification.Name {
    static let claudeArchiveDidChange = Notification.Name("AgentSessionsClaudeArchiveDidChange")
    static let openSessionsSearchFromMenu = Notification.Name("AgentSessionsOpenSessionsSearchFromMenu")
    static let openTranscriptFindFromMenu = Notification.Name("AgentSessionsOpenTranscriptFindFromMenu")
    static let showOnboardingFromMenu = Notification.Name("AgentSessionsShowOnboardingFromMenu")
    static let showPowerTipsFromMenu = Notification.Name("AgentSessionsShowPowerTipsFromMenu")
    static let showWhatsNewFromMenu = Notification.Name("AgentSessionsShowWhatsNewFromMenu")
    static let navigateToSessionFromImages = Notification.Name("AgentSessionsNavigateToSessionFromImages")
    static let navigateToSessionFromCockpit = Notification.Name("AgentSessionsNavigateToSessionFromCockpit")
    static let navigateToSessionEventFromImages = Notification.Name("AgentSessionsNavigateToSessionEventFromImages")
    static let showImagesFromMenu = Notification.Name("AgentSessionsShowImagesFromMenu")
    static let showImagesForInlineImage = Notification.Name("AgentSessionsShowImagesForInlineImage")
    static let selectImagesBrowserItem = Notification.Name("AgentSessionsSelectImagesBrowserItem")
    static let requestCoreIndexRebuild = Notification.Name("AgentSessionsRequestCoreIndexRebuild")
    static let showPreferencesTab = Notification.Name("AgentSessionsShowPreferencesTab")
}

struct PendingCockpitNavigationRequest {
    let unifiedSessionID: String
    let sourceRawValue: String?
    let runtimeSessionID: String?
    let logPath: String?
    let workingDirectory: String?
    let createdAt: Date
}

enum AppWindowRouter {
    /// Historical SwiftUI scene identifier used by openWindow(id:). Treat the
    /// value as opaque program identity even though it matches the English title.
    static let mainWindowSceneIdentifier = "Agent Sessions"

    /// Stable AppKit window identifier used by routing and close observers.
    /// This is deliberately independent from the localized window title.
    static let mainWindowIdentifier = "AgentSessionsMainWindow"
    static let savedSessionsWindowIdentifier = "PinnedSessions"
    static let cockpitWindowIdentifier = "AgentCockpit"

    @MainActor static var openAgentSessionsWindow: (() -> Void)?
    @MainActor static var openAgentCockpitWindow: (() -> Void)?
    @MainActor private static var didAttemptPinnedCockpitLaunchRestore: Bool = false

    @MainActor private static func existingWindow(identifier: String) -> NSWindow? {
        NSApp.windows.first(where: { $0.identifier?.rawValue == identifier })
    }

    static func isAgentSessionsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == mainWindowIdentifier
    }

    @MainActor static func showAgentSessionsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let main = existingWindow(identifier: mainWindowIdentifier) {
            main.makeKeyAndOrderFront(nil)
            return
        }
        if let openAgentSessionsWindow {
            openAgentSessionsWindow()
            return
        }
    }

    @MainActor static var isAgentSessionsWindowVisible: Bool {
        existingWindow(identifier: mainWindowIdentifier)?.isVisible ?? false
    }

    @MainActor static func closeAgentSessionsWindow() {
        existingWindow(identifier: mainWindowIdentifier)?.close()
    }

    @MainActor static func showAgentCockpitWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let openAgentCockpitWindow {
            openAgentCockpitWindow()
        } else {
            existingWindow(identifier: cockpitWindowIdentifier)?.makeKeyAndOrderFront(nil)
        }
    }

    @MainActor static var isAgentCockpitWindowVisible: Bool {
        existingWindow(identifier: cockpitWindowIdentifier)?.isVisible ?? false
    }

    @MainActor static func closeAgentCockpitWindow() {
        existingWindow(identifier: cockpitWindowIdentifier)?.close()
    }

    @MainActor
    static func shouldRestorePinnedCockpitOnLaunch(defaults: UserDefaults = .standard) -> Bool {
        let liveSessionsEnabled = defaults.object(forKey: PreferencesKey.Cockpit.codexActiveSessionsEnabled) as? Bool ?? true
        guard liveSessionsEnabled else { return false }
        return defaults.object(forKey: PreferencesKey.Cockpit.hudPinned) as? Bool ?? false
    }

    @MainActor
    static func maybeRestorePinnedCockpitOnLaunch(openWindow: () -> Void) {
        guard !didAttemptPinnedCockpitLaunchRestore else { return }
        didAttemptPinnedCockpitLaunchRestore = true
        guard !AppRuntime.isRunningTests else { return }
        guard shouldRestorePinnedCockpitOnLaunch() else { return }
        guard existingWindow(identifier: cockpitWindowIdentifier) == nil else { return }
        // In the menu bar placement the strip is the Quota Meter; no window to restore.
        guard !QuotaMeterPresentationCoordinator.shared.resolvesToStrip() else { return }
        openWindow()
    }
}

enum CockpitNavigationBridge {
    private static let defaultsKey = "AgentSessionsPendingCockpitNavigationRequest"
    private static let unifiedSessionIDKey = "unifiedSessionID"
    private static let sourceRawValueKey = "sourceRawValue"
    private static let runtimeSessionIDKey = "runtimeSessionID"
    private static let logPathKey = "logPath"
    private static let workingDirectoryKey = "workingDirectory"
    private static let createdAtKey = "createdAtEpoch"

    static func store(_ request: PendingCockpitNavigationRequest) {
        let payload: [String: Any] = [
            unifiedSessionIDKey: request.unifiedSessionID,
            sourceRawValueKey: request.sourceRawValue ?? "",
            runtimeSessionIDKey: request.runtimeSessionID ?? "",
            logPathKey: request.logPath ?? "",
            workingDirectoryKey: request.workingDirectory ?? "",
            createdAtKey: request.createdAt.timeIntervalSince1970
        ]
        UserDefaults.standard.set(payload, forKey: defaultsKey)
    }

    static func load() -> PendingCockpitNavigationRequest? {
        guard let payload = UserDefaults.standard.dictionary(forKey: defaultsKey),
              let unifiedSessionID = payload[unifiedSessionIDKey] as? String,
              !unifiedSessionID.isEmpty,
              let createdAtEpoch = payload[createdAtKey] as? TimeInterval else {
            return nil
        }

        func optionalValue(for key: String) -> String? {
            guard let raw = payload[key] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        return PendingCockpitNavigationRequest(
            unifiedSessionID: unifiedSessionID,
            sourceRawValue: optionalValue(for: sourceRawValueKey),
            runtimeSessionID: optionalValue(for: runtimeSessionIDKey),
            logPath: optionalValue(for: logPathKey),
            workingDirectory: optionalValue(for: workingDirectoryKey),
            createdAt: Date(timeIntervalSince1970: createdAtEpoch)
        )
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    static func clearIfMatching(unifiedSessionID: String) {
        guard let pending = load() else { return }
        guard pending.unifiedSessionID == unifiedSessionID else { return }
        clear()
    }

    static func hasPending(unifiedSessionID: String) -> Bool {
        load()?.unifiedSessionID == unifiedSessionID
    }
}

@main
struct AgentSessionsApp: App {
    @NSApplicationDelegateAdaptor(AgentSessionsApplicationDelegate.self) private var appDelegate
    /// One lifecycle owner for every registered provider, replacing the twelve `@StateObject`
    /// indexers that used to be declared here and threaded positionally into every
    /// downstream consumer (SPEC §3.3).
    ///
    /// K16: the catalog publishes nothing after init, so holding it in a `@StateObject`
    /// costs no invalidation — this scene no longer observes `SessionIndexer` at all, and
    /// `body` reads no `@Published` off any indexer (`indexer.columnVisibility` is a plain
    /// `let`, and the appearance/preferences calls below are inside button actions).
    @StateObject private var catalog = SessionProviderCatalog()
    /// The three concrete indexers this file still names directly: the Quota Meter window
    /// takes Codex/Claude/OpenCode, and Preferences + the appearance menu take Codex.
    /// Everything else now receives the catalog.
    private var indexer: SessionIndexer { catalog.indexer(.codex, as: SessionIndexer.self) }
    private var claudeIndexer: ClaudeSessionIndexer { catalog.indexer(.claude, as: ClaudeSessionIndexer.self) }
    private var opencodeIndexer: OpenCodeSessionIndexer { catalog.indexer(.opencode, as: OpenCodeSessionIndexer.self) }
    private var antigravityIndexer: AntigravitySessionIndexer { catalog.indexer(.antigravity, as: AntigravitySessionIndexer.self) }
    @StateObject private var archiveManager = SessionArchiveManager.shared
    @StateObject private var codexUsageModel = CodexUsageModel.shared
    @StateObject private var claudeUsageModel = ClaudeUsageModel.shared
    @State private var activeCodexSessions = CodexActiveSessionsModel()
    @StateObject private var updaterController = UpdaterController()
    @StateObject private var onboardingCoordinator = OnboardingCoordinator()
    @StateObject private var unifiedIndexerHolder = _UnifiedHolder()
    @FocusedObject private var sessionWindowCommands: SessionWindowCommands?
    @State private var analyticsToggleObserver: NSObjectProtocol?
    @State private var mainWindowCloseObserver: NSObjectProtocol?
    @State private var menuBarDefaultsObserver: NSObjectProtocol?
    @State private var lastObservedMenuBarEnabled: Bool?
    @State private var lastObservedHideDockIcon: Bool?
    @State private var lastObservedPinnedCockpitAvailable: Bool?
    @State private var didRunStartupTasks: Bool = false
    @State private var isDockRecentCleanupScheduled: Bool = false
    private let onboardingWindowPresenter = OnboardingWindowPresenter()
    @AppStorage("MenuBarEnabled") private var menuBarEnabled: Bool = false
    @AppStorage("MenuBarScope") private var menuBarScopeRaw: String = MenuBarScope.both.rawValue
    @AppStorage("MenuBarStyle") private var menuBarStyleRaw: String = MenuBarStyleKind.bars.rawValue
    @AppStorage("TranscriptFontSize") private var transcriptFontSize: Double = 13
    @AppStorage(TranscriptTelemetryPresentation.visibilityKey) private var showSessionInfo = false
    @AppStorage("LayoutMode") private var layoutModeRaw: String = LayoutMode.vertical.rawValue
    @AppStorage("ShowUsageStrip") private var showUsageStrip: Bool = false
    @AppStorage("AppAppearance") private var appAppearanceRaw: String = AppAppearance.system.rawValue
    @AppStorage(PreferencesKey.Unified.showTranscriptWindow) private var showTranscriptWindow: Bool = true
    @AppStorage("CodexUsageEnabled") private var codexUsageEnabledPref: Bool = false
    @AppStorage("ClaudeUsageEnabled") private var claudeUsageEnabledPref: Bool = false
    // No @AppStorage for "ShowClaudeUsageStrip": the property here was never read. The
    // key itself is still live as a LEGACY MIGRATION FALLBACK — read by literal below and
    // in ClaudeStatusService.claudeUsageEnabledPreference, but only when "ClaudeUsageEnabled"
    // has never been set. Don't delete the key on the assumption it's unused.
    @AppStorage(PreferencesKey.Cockpit.codexActiveSessionsEnabled) private var liveSessionsEnabled: Bool = true
    @AppStorage(PreferencesKey.Agents.codexEnabled) private var codexAgentEnabled: Bool = true
    @AppStorage(PreferencesKey.Agents.claudeEnabled) private var claudeAgentEnabled: Bool = true
    // Only Codex and Claude are read directly here; the rest of the per-agent
    // enablement keys are watched via `agentEnablementObserver`, which covers
    // all of SessionSource.allCases. Re-declaring them as @AppStorage would
    // invalidate the App body on every toggle for nothing.
    @AppStorage(PreferencesKey.Advanced.hideDockIcon) private var hideDockIcon: Bool = false
    @AppStorage("UnifiedLegacyNoticeShown") private var unifiedNoticeShown: Bool = false
    @State private var agentEnablementObserver = FilteredDefaultsObserver(keys: AgentEnablement.allEnablementKeys)
    @State private var selectedSessionID: String?
    @State private var selectedEventID: String?
    @State private var focusSearchToggle: Bool = false
    // Legacy first-run prompt removed

    // Analytics
    @State private var analyticsService: AnalyticsService?
    @State private var analyticsWindowController: AnalyticsWindowController?
    @State private var analyticsReady: Bool = false
    @State private var analyticsPhase: AnalyticsIndexPhase = .idle
    @State private var analyticsStale: Bool = false
    @State private var analyticsReadyObserver: AnyCancellable?
    @State private var analyticsPhaseObserver: AnyCancellable?
    @State private var analyticsStaleObserver: AnyCancellable?
    @State private var analyticsProgressObserver: AnyCancellable?
    @State private var analyticsLastBuiltObserver: AnyCancellable?
    @State private var analyticsBuildObserver: NSObjectProtocol?
    @State private var analyticsCancelObserver: NSObjectProtocol?
    @State private var analyticsUpdateObserver: NSObjectProtocol?

    init() {
        guard !AppRuntime.isRunningTests else { return }
        Self.applyQuotaMeterPlacementDefaults()
#if DEBUG
        // Beachball watchdog for the "make every action instant" perf pass (lever #0).
        DispatchQueue.main.async { MainThreadStallMonitor.shared.start() }
        // Self-driving perf harness (no-op unless AS_PERF_BENCH env var is set).
        DispatchQueue.main.async { PerfBench.startIfRequested() }
#endif
        let defaults = UserDefaults.standard
        DockIconPreferenceController.reconcileReachability(defaults: defaults)
        let hideDockIcon = defaults.object(forKey: PreferencesKey.Advanced.hideDockIcon) as? Bool ?? false
        let menuBarEnabled = defaults.object(forKey: PreferencesKey.menuBarEnabled) as? Bool ?? false
        let pinnedCockpitAvailable = DockIconPreferenceController.isPinnedCockpitAvailable(defaults: defaults)
        Self.applyActivationPolicy(
            hideDockIcon: hideDockIcon,
            menuBarEnabled: menuBarEnabled,
            pinnedCockpitAvailable: pinnedCockpitAvailable
        )

        // Fallback: if no window appears within 3 seconds, open the gate anyway
        // so startup tasks are never blocked indefinitely in a windowless launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppReadyGate.markReady() }
    }

    @ViewBuilder
    private var unifiedWindowRoot: some View {
        if AppRuntime.isRunningTests {
            EmptyView()
        } else {
            let unified = unifiedIndexerHolder.makeUnified(catalog: catalog)
            configuredUnifiedWindow(unified: unified)
        }
    }

    @ViewBuilder
    private func configuredUnifiedWindow(unified: UnifiedSessionIndexer) -> some View {
        let layoutMode = LayoutMode(rawValue: layoutModeRaw) ?? .vertical
        UnifiedSessionsView(
            unified: unified,
            catalog: catalog,
            analyticsReady: analyticsReady,
            analyticsPhase: analyticsPhase,
            analyticsIsStale: analyticsStale,
            layoutMode: layoutMode,
            onToggleLayout: {
                let current = LayoutMode(rawValue: layoutModeRaw) ?? .vertical
                layoutModeRaw = (current == .vertical ? LayoutMode.horizontal : .vertical).rawValue
            }
        )
        .environmentObject(codexUsageModel)
        .environmentObject(claudeUsageModel)
        .environment(activeCodexSessions)
        .environmentObject(indexer.columnVisibility)
        .environmentObject(archiveManager)
        .environmentObject(updaterController)
        .environmentObject(onboardingCoordinator)
        .background(WindowAutosave(name: "MainWindow"))
        .background(WindowOpenRegistrationView(windowIdentifier: AppWindowRouter.mainWindowIdentifier))
        .onAppear {
            runSharedLaunchBootstrap(windowLabel: "Unified main window")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            handleAppDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            handleAppDidResignActive()
        }
        .onChange(of: showUsageStrip) { _, _ in
            updateUsageModels()
        }
        .onChange(of: codexUsageEnabledPref) { _, _ in
            updateUsageModels()
        }
        .onChange(of: claudeUsageEnabledPref) { _, _ in
            updateUsageModels()
        }
        .onChange(of: menuBarEnabled) { _, newValue in
            handleMenuBarEnabledChange(newValue)
        }
        .onChange(of: liveSessionsEnabled) { _, _ in
            DockIconPreferenceController.reconcileReachability()
            updateUsageModels()
        }
        .onChange(of: hideDockIcon) { _, newValue in
            applyActivationPolicyAndCleanupIfNeeded(hideDockIcon: newValue, menuBarEnabled: menuBarEnabled)
            updateUsageModels()
        }
        // Derived from SessionSource.allCases rather than one .onChange per
        // agent: that list only ever covered 5 of the 11 providers, so toggling
        // any of the other 6 left analytics readiness and the usage models
        // stale until some unrelated event happened to refresh them.
        .onReceive(agentEnablementObserver.mainPublisher) { handleAgentEnablementChange() }
        .onAppear {
            guard !AppRuntime.isRunningTests else { return }
            applyActivationPolicyAndCleanupIfNeeded(hideDockIcon: hideDockIcon, menuBarEnabled: menuBarEnabled)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showOnboardingFromMenu)) { _ in
            onboardingCoordinator.presentManually()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showPowerTipsFromMenu)) { _ in
            onboardingCoordinator.presentPowerTips()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showWhatsNewFromMenu)) { _ in
            onboardingCoordinator.presentWhatsNewFromMenu()
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestCoreIndexRebuild)) { _ in
            unified.rebuildCoreIndex()
        }
        .onChange(of: onboardingCoordinator.presentation) { _, presentation in
            if let presentation {
                onboardingWindowPresenter.show(
                    presentation: presentation,
                    coordinator: onboardingCoordinator,
                    catalog: catalog,
                    codexUsageModel: codexUsageModel,
                    claudeUsageModel: claudeUsageModel
                )
            } else {
                onboardingWindowPresenter.hide()
            }
        }
    }

    var body: some Scene {
        // Default unified window
        WindowGroup("Agent Sessions", id: AppWindowRouter.mainWindowSceneIdentifier) {
            unifiedWindowRoot
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Agent Sessions") {
                    PreferencesWindowController.shared.show(indexer: indexer, updaterController: updaterController, initialTab: .about)
                    NSApp.activate(ignoringOtherApps: true)
                }
                Divider()
                Button("Check for Updates…") {
                    updaterController.checkForUpdates(nil)
                }
            }
            CommandGroup(after: .newItem) {
                Button("Refresh") { unifiedIndexerHolder.unified?.refresh() }.keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { PreferencesWindowController.shared.show(indexer: indexer, updaterController: updaterController) }.keyboardShortcut(",", modifiers: .command) }
            CommandMenu("Search") {
                Button("Search Sessions…") {
                    NotificationCenter.default.post(name: .openSessionsSearchFromMenu, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command, .option])

                Button("Find in Transcript…") {
                    NotificationCenter.default.post(name: .openTranscriptFindFromMenu, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!showTranscriptWindow)
            }
            CommandMenu("Session") {
                Button("Resume") { sessionWindowCommands?.resume?() }
                    .keyboardShortcut("r", modifiers: [.command, .control])
                    .disabled(sessionWindowCommands?.availability.resume != true)
                Button("Continue in Codex Desktop") { sessionWindowCommands?.openInCodexDesktop?() }
                    .disabled(sessionWindowCommands?.availability.openInCodexDesktop != true)
                Button("Copy Resume Command") { sessionWindowCommands?.copyResumeCommand?() }
                    .disabled(sessionWindowCommands?.availability.copyResumeCommand != true)
            }
            CommandMenu("View") {
                AgentCockpitMenu()
                Button("Image Browser") {
                    NotificationCenter.default.post(name: .showImagesFromMenu, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .option, .shift])
                OpenPinnedSessionsWindowButton()
                Divider()
                // Bind through UserDefaults so it persists; also forward to unified when it changes
                FavoritesOnlyToggle(unifiedHolder: unifiedIndexerHolder)
                Menu("Archived") {
                    if let unified = sessionWindowCommands?.archiveIndexer {
                        ArchivedScopeActions(unified: unified)
                    }
                }
                .disabled(sessionWindowCommands?.archiveIndexer == nil)
                Toggle("Transcript Window", isOn: $showTranscriptWindow)
                Toggle("Session info", isOn: $showSessionInfo)
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(!showTranscriptWindow)
                Divider()
                ViewColumnsMenu(columnVisibility: indexer.columnVisibility)
                ViewUnhideProjectsMenu()
                Menu("Group folding") {
                    Button("Standard") { sessionWindowCommands?.setFolding?(.standard) }
                    Button("Collapse All") { sessionWindowCommands?.setFolding?(.collapsed) }
                    Button("Expand All") { sessionWindowCommands?.setFolding?(.expanded) }
                }
                .disabled(sessionWindowCommands?.availability.setFolding != true)
                Button("Toggle Dark/Light") { indexer.toggleDarkLightUsingSystemAppearance() }
                Button("Use System Appearance") { indexer.useSystemAppearance() }
                    .disabled((AppAppearance(rawValue: appAppearanceRaw) ?? .system) == .system)
            }
            CommandGroup(after: .help) {
                Button("Power Tips") {
                    NotificationCenter.default.post(name: .showPowerTipsFromMenu, object: nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("What's New") {
                    NotificationCenter.default.post(name: .showWhatsNewFromMenu, object: nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Show Onboarding") {
                    NotificationCenter.default.post(name: .showOnboardingFromMenu, object: nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }

        WindowGroup("Saved Sessions", id: AppWindowRouter.savedSessionsWindowIdentifier) {
            if AppRuntime.isRunningTests {
                EmptyView()
            } else {
                PinnedSessionsView(
                    unified: unifiedIndexerHolder.makeUnified(catalog: catalog)
                )
                .environmentObject(archiveManager)
                .background(WindowOpenRegistrationView(windowIdentifier: AppWindowRouter.savedSessionsWindowIdentifier))
                .onAppear {
                    runSharedLaunchBootstrap(windowLabel: "Saved Sessions window")
                }
            }
        }
        // The floating Quota Meter is an AppKit window (`QuotaMeterWindowController`), not a
        // scene: see there.
    }
}

/// One focused object per Sessions window. Changing a view's layout must not
/// publish freshly allocated action closures as new scene focus preferences.
@MainActor
final class SessionWindowCommands: ObservableObject {
    struct Availability: Equatable {
        var resume = false
        var copyResumeCommand = false
        var openInCodexDesktop = false
        var setFolding = false
    }

    let archiveIndexer: UnifiedSessionIndexer
    @Published private(set) var availability = Availability()
    private(set) var resume: (() -> Void)?
    private(set) var copyResumeCommand: (() -> Void)?
    private(set) var openInCodexDesktop: (() -> Void)?
    private(set) var setFolding: ((SessionGroupFolding) -> Void)?

    init(archiveIndexer: UnifiedSessionIndexer) {
        self.archiveIndexer = archiveIndexer
    }

    func update(_ availability: Availability,
                resume: (() -> Void)?,
                copyResumeCommand: (() -> Void)?,
                openInCodexDesktop: (() -> Void)?,
                setFolding: ((SessionGroupFolding) -> Void)?) {
        self.resume = resume
        self.copyResumeCommand = copyResumeCommand
        self.openInCodexDesktop = openInCodexDesktop
        self.setFolding = setFolding
        if self.availability != availability {
            self.availability = availability
        }
    }

    func clear() {
        update(Availability(), resume: nil, copyResumeCommand: nil, openInCodexDesktop: nil, setFolding: nil)
    }
}

private struct ViewColumnsMenu: View {
    @ObservedObject var columnVisibility: ColumnVisibilityStore

    var body: some View {
        Menu("Columns") {
            Toggle("Save", isOn: $columnVisibility.showStarColumn)
                .disabled(!columnVisibility.canToggleOff(.star))
            Toggle("Agent", isOn: $columnVisibility.showSourceColumn)
                .disabled(!columnVisibility.canToggleOff(.source))
            Toggle("Session", isOn: $columnVisibility.showTitleColumn)
                .disabled(!columnVisibility.canToggleOff(.title))
            Toggle("Date", isOn: $columnVisibility.showModifiedColumn)
                .disabled(!columnVisibility.canToggleOff(.modified))
            Toggle("Project", isOn: $columnVisibility.showProjectColumn)
                .disabled(!columnVisibility.canToggleOff(.project))
            Toggle("Recorded cost", isOn: $columnVisibility.showRecordedCostColumn)
                .disabled(!columnVisibility.canToggleOff(.recordedCost))
            Toggle("API-equivalent", isOn: $columnVisibility.showAPIEquivalentCostColumn)
                .disabled(!columnVisibility.canToggleOff(.apiEquivalentCost))
            Toggle("Msgs", isOn: $columnVisibility.showMsgsColumn)
                .disabled(!columnVisibility.canToggleOff(.messages))
            Toggle("Size", isOn: $columnVisibility.showSizeColumn)
                .disabled(!columnVisibility.canToggleOff(.size))
            Divider()
            Button("Reset Columns") {
                columnVisibility.restoreDefaults()
            }
        }
    }
}

private struct ViewUnhideProjectsMenu: View {
    @State private var roots = HiddenProjects.roots()
    @State private var observer = FilteredDefaultsObserver(keys: [HiddenProjects.defaultsKey])

    var body: some View {
        Menu("Unhide Projects") {
            UnhideProjectItems(roots: roots)
        }
        .disabled(roots.isEmpty)
        .onReceive(observer.mainPublisher) { _ in roots = HiddenProjects.roots() }
    }
}

// Helper to hold and lazily build unified indexer once
final class _UnifiedHolder: ObservableObject {
    // Internal cache only; no need to publish during view updates
    var unified: UnifiedSessionIndexer? = nil
    @MainActor
    func makeUnified(catalog: SessionProviderCatalog) -> UnifiedSessionIndexer {
        if let u = unified { return u }
        let u = UnifiedSessionIndexer(catalog: catalog)
        unified = u
        return u
    }
}

// MARK: - View Menu Toggle Wrapper
private struct FavoritesOnlyToggle: View {
    @AppStorage("ShowFavoritesOnly") private var favsOnly: Bool = false
    @ObservedObject var unifiedHolder: _UnifiedHolder

    var body: some View {
        Toggle(isOn: Binding(
            get: { favsOnly },
            set: { newVal in
                favsOnly = newVal
                unifiedHolder.unified?.showFavoritesOnly = newVal
            }
        )) {
            Text("Saved Only")
        }
        .keyboardShortcut("s", modifiers: [.command, .option, .shift])
    }
}

/// Tracks whether the Quota Meter window is on screen so the View menu's toggle
/// can carry an accurate checkmark. Window visibility is AppKit state, not
/// SwiftUI state, so it has to be observed rather than read.
///
/// Deliberately does not observe `didUpdateNotification`, which fires
/// continuously — this window's idle cost is watched closely. Key changes, closes
/// and app activation are enough: the menu is only ever read while the app is
/// active, and activation always refreshes first.
@MainActor
final class CockpitWindowVisibility: ObservableObject {
    static let shared = CockpitWindowVisibility()

    @Published private(set) var isVisible: Bool = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        observe(NSWindow.didBecomeKeyNotification)
        observe(NSWindow.willCloseNotification)
        observe(NSApplication.didBecomeActiveNotification)
        refresh()
    }

    private func observe(_ name: Notification.Name) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            // willClose fires *before* the window leaves the window list, so read
            // on the next turn of the run loop rather than inside the callback.
            Task { @MainActor [weak self] in self?.refresh() }
        }
        observers.append(token)
    }

    func refresh() {
        isVisible = AppWindowRouter.isAgentCockpitWindowVisible
            || QuotaMeterPresentationCoordinator.shared.isStripPresented
    }
}

/// The single View-menu entry for the Quota Meter: a show/hide toggle, which is
/// the standard macOS pattern for a window (compare "Show Sidebar").
///
/// This replaced a mode radio group when Full and Compact Agent Cockpit were
/// retired — a submenu holding one mode is not a choice. One deliberate
/// behavior change came with it: ⌘⌥⇧C on an already-visible Quota Meter now
/// hides it, where it used to bring it to front. That only mattered for an
/// unpinned window buried under other apps, and the Quota Meter's normal state
/// is pinned at `.statusBar` level.
///
/// ⌘⇧M ("Cycle Cockpit View") was retired with the modes rather than
/// repurposed: rebinding a chord that meant "next view" to "hide the window"
/// would silently invert it under existing users' fingers.
///
/// The toggle matters beyond tidiness: compact chrome strips `.titled` and
/// disables the standard window buttons, so the Quota Meter has no titlebar
/// close button at all. This is the discoverable way out (⌘W also works,
/// handled in the HUD).
private struct AgentCockpitMenu: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var visibility = CockpitWindowVisibility.shared
    @AppStorage(PreferencesKey.Cockpit.codexActiveSessionsEnabled) private var liveSessionsFeatureEnabled: Bool = true

    var body: some View {
        Toggle("Quota Meter", isOn: Binding(
            get: { visibility.isVisible },
            set: { shouldShow in
                QuotaMeterPresentationCoordinator.shared.setQuotaMeterVisible(shouldShow)
                visibility.refresh()
            }
        ))
        .keyboardShortcut("c", modifiers: [.command, .option, .shift])
        .disabled(!liveSessionsFeatureEnabled)
        .help(
            liveSessionsFeatureEnabled
                ? "Show or hide the Quota Meter."
                : "Enable live session detection (Beta) in Settings → Quota Meter."
        )

        Picker("Show Quota Meter in", selection: Binding(
            get: { QuotaMeterPlacement.current(raw: placementRaw) },
            set: { placementRaw = $0.rawValue }
        )) {
            ForEach(QuotaMeterPlacement.allCases) { placement in
                Text(placement.title).tag(placement)
            }
        }
        .disabled(!liveSessionsFeatureEnabled)
    }

    @AppStorage(PreferencesKey.quotaMeterPlacement) private var placementRaw: String = QuotaMeterPlacement.floating.rawValue
}

private struct OpenPinnedSessionsWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Saved Sessions") {
            openWindow(id: "PinnedSessions")
        }
        .keyboardShortcut("p", modifiers: [.command, .option, .shift])
    }
}

@MainActor
final class AgentSessionsApplicationDelegate: NSObject, NSApplicationDelegate {

    /// The only launch hook that always runs.
    ///
    /// The cloud poll was previously started from `rebuildIfReady` (gated by a weak
    /// `activeCodex` and the HUD rebuild gate), then from `runStartupTasksIfNeeded`
    /// (which fires on a *window appearing*). Both are invisible to a menu-bar-only
    /// launch with the Quota Meter pinned, so the fetch never ran and the source sat
    /// at its initial state forever. `applicationDidFinishLaunching` has no such
    /// precondition. `startIfNeeded()` is idempotent and a no-op while the feature
    /// toggle is off.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !AppRuntime.isRunningTests else { return }
        Task { @MainActor in ClaudeCloudLiveModel.shared.startIfNeeded() }
        OpenCodePresenceIntegrationModel.shared.start()
        OpenCodeRateSampler.startShared()
    }

    func applicationWillTerminate(_ notification: Notification) {
        SessionInfoMetrics.shared.emitSnapshot(label: "application_terminate")
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(
            title: String(
                localized: "Hide Dock Icon",
                comment: "Dock menu action that hides the app icon while leaving the menu bar item available."
            ),
            action: #selector(toggleDockIconHiddenFromDockMenu),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func toggleDockIconHiddenFromDockMenu() {
        DockIconPreferenceController.setDockIconHidden(true)
    }
}


extension AgentSessionsApp {
    private static let crashSupportRecipient = "jazzyalex@gmail.com"
    private static let crashIssueURL = URL(string: "https://github.com/jazzyalex/agent-sessions/issues/new?title=Crash%20Report&body=Please%20attach%20the%20exported%20crash%20report%20JSON%20file%20and%20steps%20to%20reproduce.")!

    private static func applyActivationPolicy(
        hideDockIcon: Bool,
        menuBarEnabled: Bool,
        pinnedCockpitAvailable: Bool = DockIconPreferenceController.isPinnedCockpitAvailable()
    ) {
        let apply: () -> Void = {
            let policy = ActivationPolicyDecider.policy(
                hideDockIcon: hideDockIcon,
                menuBarEnabled: menuBarEnabled,
                pinnedCockpitAvailable: pinnedCockpitAvailable
            )
            NSApplication.shared.setActivationPolicy(policy)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    @MainActor
    private func applyActivationPolicyAndCleanupIfNeeded(hideDockIcon: Bool, menuBarEnabled: Bool) {
        let pinnedCockpitAvailable = DockIconPreferenceController.isPinnedCockpitAvailable()
        Self.applyActivationPolicy(
            hideDockIcon: hideDockIcon,
            menuBarEnabled: menuBarEnabled,
            pinnedCockpitAvailable: pinnedCockpitAvailable
        )
        let policy = ActivationPolicyDecider.policy(
            hideDockIcon: hideDockIcon,
            menuBarEnabled: menuBarEnabled,
            pinnedCockpitAvailable: pinnedCockpitAvailable
        )
        if policy == .accessory {
            scheduleDockRecentCleanup()
        }
    }

    @MainActor
    private func scheduleDockRecentCleanup() {
        guard !isDockRecentCleanupScheduled else { return }
        isDockRecentCleanupScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            DockRecentAppCleaner.removeCurrentAppIfPresent()
            isDockRecentCleanupScheduled = false
        }
    }

    @MainActor
    private func unifiedIndexer() -> UnifiedSessionIndexer {
        unifiedIndexerHolder.makeUnified(catalog: catalog)
    }

    @MainActor
    private func runSharedLaunchBootstrap(windowLabel: String) {
        guard !AppRuntime.isRunningTests else { return }
        DispatchQueue.main.async { AppReadyGate.markReady() }
        if UpdaterController.shared == nil || UpdaterController.shared !== updaterController {
            UpdaterController.shared = updaterController
        }
        DeprecatedCockpitDefaultsCleanup.run()
        setupMenuBarDefaultsObserverIfNeeded()
        updateUsageModels()
        startQuotaMeterPresentation()
        // NOTE: the runway $-burn price list is deliberately NOT fetched here. It
        // refreshes lazily, only once the $ presentation is actually used, so the
        // app makes no network call for a feature you never open — which is what
        // README/PRIVACY promise ("optional read-only fetch"). See the
        // `.dollarsPerHour` branch in the runway loaders.
        setupMainWindowCloseObserverIfNeeded()

        let unified = unifiedIndexer()
        runStartupTasksIfNeeded(unified: unified, windowLabel: windowLabel)
        synchronizeLiveModelsWithCurrentAppActiveState(unified: unified)
    }

    @MainActor
    private func runStartupTasksIfNeeded(unified: UnifiedSessionIndexer, windowLabel: String) {
        guard !didRunStartupTasks else { return }
        didRunStartupTasks = true
        LaunchProfiler.reset(windowLabel)
        LaunchProfiler.log("Window appeared")
        LaunchProfiler.log("UnifiedSessionIndexer.refresh() invoked")
        // Cloud rows must not depend on which window is open, nor on the app ever
        // becoming frontmost — a menu-bar-only launch never posts didBecomeActive.
        // Idempotent, and a no-op while the feature toggle is off.
        ClaudeCloudLiveModel.shared.startIfNeeded()
        onboardingCoordinator.checkAndPresentIfNeeded()
        Task {
            await AppReadyGate.waitUntilReady()
            AgentEnablement.seedIfNeeded()
            AgentEnablement.migrateKnownAvailableProvidersIfNeeded()
            unified.detectNewlyAvailableProviders()
            migrateAnalyticsCacheIfNeeded()
            unified.syncAgentEnablementFromDefaults()
            unified.refresh(trigger: .launch)
            setupAnalytics()
            presentAnalyticsOnDemandNoticeIfNeeded()
        }
        Task.detached(priority: .utility) {
            await AppReadyGate.waitUntilReady()
            await CodexStatusService.cleanupOrphansOnLaunch()
            await ClaudeStatusService.cleanupOrphansOnLaunch()
        }
        Task {
            await AppReadyGate.waitUntilReady()
            let detectedCount = await CrashReportingService.shared.detectAndQueueOnLaunch()
            if detectedCount > 0 {
                await presentCrashRecoveryPrompt(newCrashCount: detectedCount)
            }
        }
    }

    @MainActor
    private func synchronizeLiveModelsWithCurrentAppActiveState(unified: UnifiedSessionIndexer) {
        let isAppActive = NSApp?.isActive ?? true
        unified.setAppActive(isAppActive)
        activeCodexSessions.setAppActive(isAppActive)
        codexUsageModel.setAppActive(isAppActive)
        claudeUsageModel.setAppActive(isAppActive)
    }

    private func migrateAnalyticsCacheIfNeeded() {
        let defaults = UserDefaults.standard
        let key = "AnalyticsOnDemandCacheReset_v1"
        if defaults.bool(forKey: key) { return }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let dir = appSupport.appendingPathComponent("AgentSessions", isDirectory: true)
        let db = dir.appendingPathComponent("index.db", isDirectory: false)
        let wal = dir.appendingPathComponent("index.db-wal", isDirectory: false)
        let shm = dir.appendingPathComponent("index.db-shm", isDirectory: false)
        try? FileManager.default.removeItem(at: db)
        try? FileManager.default.removeItem(at: wal)
        try? FileManager.default.removeItem(at: shm)
        defaults.set(true, forKey: key)
    }

    @MainActor
    private func presentAnalyticsOnDemandNoticeIfNeeded() {
        let defaults = UserDefaults.standard
        let key = "AnalyticsOnDemandNoticeShown_v1"
        if defaults.bool(forKey: key) { return }
        defaults.set(true, forKey: key)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(
            localized: "Analytics Is Now On Demand",
            comment: "Informational alert title shown once after analytics became explicitly user-triggered."
        )
        alert.informativeText = String(
            localized: "Agent Sessions now prioritizes Unified and Quota Meter responsiveness.\nAnalytics indexing starts only when you open Analytics.",
            comment: "Informational alert body. Keep the two sentences and line break together."
        )
        alert.addButton(withTitle: String(localized: "OK", comment: "Confirmation button in an informational alert."))
        _ = alert.runModal()
    }

    @MainActor
    private func handleAppDidBecomeActive() {
        guard !AppRuntime.isRunningTests else { return }
        unifiedIndexerHolder.unified?.setAppActive(true)
        activeCodexSessions.setAppActive(true)
        codexUsageModel.setAppActive(true)
        claudeUsageModel.setAppActive(true)
        // Started here, not from the Quota Meter view: cloud rows must not depend on
        // which window happens to be open. Idempotent, and a no-op while the
        // feature toggle is off.
        ClaudeCloudLiveModel.shared.startIfNeeded()
        archiveManager.syncPinnedSessionsNow()
    }

    @MainActor
    private func handleAppDidResignActive() {
        guard !AppRuntime.isRunningTests else { return }
        unifiedIndexerHolder.unified?.setAppActive(false)
        activeCodexSessions.setAppActive(false)
        codexUsageModel.setAppActive(false)
        claudeUsageModel.setAppActive(false)
    }

    private func setupMainWindowCloseObserverIfNeeded() {
        guard !AppRuntime.isRunningTests else { return }
        guard mainWindowCloseObserver == nil else { return }

        let unifiedHolder = unifiedIndexerHolder
        let isMainUnifiedWindow: (NSWindow) -> Bool = { window in
            AppWindowRouter.isAgentSessionsWindow(window)
        }

        mainWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let closingWindow = note.object as? NSWindow else { return }
            guard isMainUnifiedWindow(closingWindow) else { return }

            DispatchQueue.main.async {
                let hasRemainingMainWindow = NSApp.windows.contains { window in
                    window !== closingWindow && isMainUnifiedWindow(window)
                }
                guard !hasRemainingMainWindow else { return }
                unifiedHolder.unified?.setFocusedSession(nil)
                unifiedHolder.unified?.setAppActive(false)
            }
        }
    }

    private func handleAgentEnablementChange() {
        guard !AppRuntime.isRunningTests else { return }
        // No recomputeNow() here. UnifiedSessionIndexer watches the same
        // enablement keys, and syncAgentEnablementFromDefaults() updates the
        // @Published flags that feed its own filter pipeline — so it recomputes
        // itself. Worse, this observer registers at App init, i.e. before the
        // indexer's, so calling it here ran a full recompute against flags that
        // had not been synced yet: wasted work whose correctness rested on the
        // second, correct recompute arriving afterwards. These two are the part
        // nothing else covers.
        analyticsService?.refreshReadiness()
        updateUsageModels()
    }

    private func handleMenuBarEnabledChange(_ enabled: Bool) {
        guard !AppRuntime.isRunningTests else { return }
        // `MenuBarEnabled` follows the strip (written by the placement coordinator). Losing it
        // changes only the effective policy below, never the stored "Hide Dock icon" choice.
        let pinnedCockpitAvailable = DockIconPreferenceController.isPinnedCockpitAvailable()
        let effectiveHideDockIcon = (enabled || pinnedCockpitAvailable) ? hideDockIcon : false
        lastObservedMenuBarEnabled = enabled
        lastObservedHideDockIcon = effectiveHideDockIcon
        lastObservedPinnedCockpitAvailable = pinnedCockpitAvailable
        updateUsageModels(menuBarEnabledOverride: enabled)
        applyActivationPolicyAndCleanupIfNeeded(hideDockIcon: effectiveHideDockIcon, menuBarEnabled: enabled)
    }

    @MainActor
    private func setupMenuBarDefaultsObserverIfNeeded() {
        guard !AppRuntime.isRunningTests else { return }
        guard menuBarDefaultsObserver == nil else { return }
        let defaults = UserDefaults.standard
        lastObservedMenuBarEnabled = defaults.object(forKey: PreferencesKey.menuBarEnabled) as? Bool ?? false
        lastObservedHideDockIcon = defaults.object(forKey: PreferencesKey.Advanced.hideDockIcon) as? Bool ?? false
        lastObservedPinnedCockpitAvailable = DockIconPreferenceController.isPinnedCockpitAvailable(defaults: defaults)

        menuBarDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [self] _ in
            let nextMenuBarEnabled = defaults.object(forKey: PreferencesKey.menuBarEnabled) as? Bool ?? false
            // Effective, not stored: without the strip or a pinned window the Dock icon shows,
            // but the user's choice is kept for when the strip returns (e.g. lid reopened).
            let nextHideDockIcon = (defaults.object(forKey: PreferencesKey.Advanced.hideDockIcon) as? Bool ?? false)
                && DockIconPreferenceController.hasDockHiddenReachability(defaults: defaults)
            let nextPinnedCockpitAvailable = DockIconPreferenceController.isPinnedCockpitAvailable(defaults: defaults)

            guard nextMenuBarEnabled != self.lastObservedMenuBarEnabled
                || nextHideDockIcon != self.lastObservedHideDockIcon
                || nextPinnedCockpitAvailable != self.lastObservedPinnedCockpitAvailable else { return }

            self.lastObservedMenuBarEnabled = nextMenuBarEnabled
            self.lastObservedHideDockIcon = nextHideDockIcon
            self.lastObservedPinnedCockpitAvailable = nextPinnedCockpitAvailable
            self.updateUsageModels(menuBarEnabledOverride: nextMenuBarEnabled)
            Task { @MainActor in
                self.applyActivationPolicyAndCleanupIfNeeded(
                    hideDockIcon: nextHideDockIcon,
                    menuBarEnabled: nextMenuBarEnabled
                )
            }
        }
    }

    private func updateUsageModels(menuBarEnabledOverride: Bool? = nil) {
        guard !AppRuntime.isRunningTests else { return }
        let d = UserDefaults.standard
        let effectiveMenuBarEnabled = menuBarEnabledOverride ?? menuBarEnabled
        // Migration defaults on first run of new toggles
        let codexEnabled: Bool = {
            if d.object(forKey: "CodexUsageEnabled") == nil {
                // default to previous implicit behavior: on when either strip or menu bar shown
                let def = effectiveMenuBarEnabled || showUsageStrip
                d.set(def, forKey: "CodexUsageEnabled")
                return def
            }
            return d.bool(forKey: "CodexUsageEnabled")
        }()
        let codexTrackingEnabled = codexEnabled && codexAgentEnabled
        codexUsageModel.setEnabled(codexTrackingEnabled)

        let claudeEnabled: Bool = {
            if d.object(forKey: "ClaudeUsageEnabled") == nil {
                // default to previous behavior tied to ShowClaudeUsageStrip
                let def = d.bool(forKey: "ShowClaudeUsageStrip")
                d.set(def, forKey: "ClaudeUsageEnabled")
                return def
            }
            return d.bool(forKey: "ClaudeUsageEnabled")
        }()
        let claudeTrackingEnabled = claudeEnabled && claudeAgentEnabled
        claudeUsageModel.setEnabled(claudeTrackingEnabled)
    }

    /// Creates the menu bar strip and hands it to the placement coordinator (idempotent).
    private func startQuotaMeterPresentation() {
        guard !AppRuntime.isRunningTests else { return }
        let coordinator = QuotaMeterPresentationCoordinator.shared
        guard !coordinator.isStarted else { return }
        let meterWindow = QuotaMeterWindowController.shared
        meterWindow.configure { AnyView(self.quotaMeterWindowRoot()) }
        AppWindowRouter.openAgentCockpitWindow = { meterWindow.show() }
        let strip = QuotaStripController(codexIndexer: indexer,
                                         claudeIndexer: claudeIndexer,
                                         opencodeIndexer: opencodeIndexer,
                                         antigravityIndexer: antigravityIndexer,
                                         activeCodex: activeCodexSessions,
                                         codexUsage: codexUsageModel,
                                         claudeUsage: claudeUsageModel)
        // The old status item's menu, now opened by clicking the strip (held by the closure).
        let menuController = StatusItemController(indexer: indexer,
                                                  claudeIndexer: claudeIndexer,
                                                  opencodeIndexer: opencodeIndexer,
                                                  activeSessions: activeCodexSessions,
                                                  codexStatus: codexUsageModel,
                                                  claudeStatus: claudeUsageModel)
        strip.menuProvider = { menuController.makeMenu() }
        coordinator.onDecisionChange = { [weak coordinator] userInitiated in
            // `MenuBarEnabled` now means "the strip is on screen": the app's existing
            // activation-policy logic reads it as menu bar reachability.
            let presented = coordinator?.isStripPresented ?? false
            if UserDefaults.standard.bool(forKey: PreferencesKey.menuBarEnabled) != presented {
                UserDefaults.standard.set(presented, forKey: PreferencesKey.menuBarEnabled)
            }
            // Only a user's own change may clear their stored "Hide Dock icon" choice. A display
            // or lid change only changes the effective policy, so the Dock icon hides again
            // when the strip comes back.
            if userInitiated {
                DockIconPreferenceController.reconcileReachability()
            }
        }
        coordinator.start(stripController: strip, openWindow: {
            AppWindowRouter.openAgentCockpitWindow?()
        })
        // Window restoration used to reopen the meter; the app does it now.
        AppWindowRouter.maybeRestorePinnedCockpitOnLaunch(openWindow: { meterWindow.show() })
        if UserDefaults.standard.bool(forKey: QuotaMeterWindowController.openAtQuitKey),
           !coordinator.resolvesToStrip() {
            meterWindow.show()
        }
    }

    /// The floating Quota Meter's content (`QuotaMeterWindowController` hosts it).
    private func quotaMeterWindowRoot() -> some View {
        AgentCockpitHUDView(
            codexIndexer: indexer,
            claudeIndexer: claudeIndexer,
            opencodeIndexer: opencodeIndexer,
            antigravityIndexer: antigravityIndexer
        )
        .environment(activeCodexSessions)
        .environmentObject(codexUsageModel)
        .environmentObject(claudeUsageModel)
        .onAppear {
            runSharedLaunchBootstrap(windowLabel: "Agent Cockpit window")
            // Retires the Quota Meter card's audience test: usage
            // tracking being on is not the same as having ever seen the
            // window, and this is the only place that difference is known.
            onboardingCoordinator.noteCockpitOpened()
            CockpitWindowVisibility.shared.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            handleAppDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            handleAppDidResignActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showPreferencesTab)) { note in
            let raw = note.userInfo?["tab"] as? String
            let tab = raw.flatMap(PreferencesTab.init(rawValue:)) ?? .general
            PreferencesWindowController.shared.show(
                indexer: indexer,
                updaterController: updaterController,
                initialTab: tab
            )
        }
    }

    private func setupAnalytics() {
        if AppRuntime.isRunningTests { return }
        guard analyticsService == nil else { return }
        if let observer = analyticsToggleObserver {
            NotificationCenter.default.removeObserver(observer)
            analyticsToggleObserver = nil
        }
        if let observer = analyticsBuildObserver {
            NotificationCenter.default.removeObserver(observer)
            analyticsBuildObserver = nil
        }
        if let observer = analyticsCancelObserver {
            NotificationCenter.default.removeObserver(observer)
            analyticsCancelObserver = nil
        }
        if let observer = analyticsUpdateObserver {
            NotificationCenter.default.removeObserver(observer)
            analyticsUpdateObserver = nil
        }

        // Create analytics service with indexers
        let service = AnalyticsService(catalog: catalog)
        analyticsService = service

        // Relay readiness and analytics phase from unified indexer to the service.
        if let unified = unifiedIndexerHolder.unified {
            analyticsReady = service.isReady
            analyticsReadyObserver = service.$isReady
                .receive(on: RunLoop.main)
                .sink { ready in
                    self.analyticsReady = ready
                }
            // Phase relay — keeps service.analyticsPhase in sync with unified indexer.
            analyticsPhaseObserver = unified.$analyticsPhase
                .receive(on: RunLoop.main)
                .sink { phase in
                    self.analyticsPhase = phase
                    service.analyticsPhase = phase
                    if phase == .ready {
                        service.refreshReadiness()
                    }
                }
            analyticsStaleObserver = unified.$analyticsIsStale
                .receive(on: RunLoop.main)
                .sink { stale in
                    self.analyticsStale = stale
                    service.setAnalyticsStale(stale)
                }
            analyticsProgressObserver = unified.$analyticsBuildProgress
                .receive(on: RunLoop.main)
                .sink { progress in
                    service.setBuildProgress(progress)
                }
            analyticsLastBuiltObserver = unified.$analyticsLastBuiltAt
                .receive(on: RunLoop.main)
                .sink { date in
                    service.setLastBuiltAt(date)
                }
        } else {
            analyticsReady = service.isReady
            analyticsReadyObserver = service.$isReady
                .receive(on: RunLoop.main)
                .sink { ready in
                    self.analyticsReady = ready
                }
        }

        // Create window controller
        let controller = AnalyticsWindowController(service: service)
        analyticsWindowController = controller

        // Observe toggle notifications — always opens the window, regardless of readiness.
        let holder = unifiedIndexerHolder
        analyticsToggleObserver = NotificationCenter.default.addObserver(
            forName: .toggleAnalyticsWindow,
            object: nil,
            queue: .main
        ) { [weak controller] _ in
            Task { @MainActor in
                guard let controller else { return }
                controller.toggle()
            }
        }

        // Observe build requests from AnalyticsView.
        analyticsBuildObserver = NotificationCenter.default.addObserver(
            forName: .requestAnalyticsBuild,
            object: nil,
            queue: .main
        ) { [weak holder] _ in
            Task { @MainActor in
                holder?.unified?.startAnalyticsBuild()
            }
        }

        analyticsCancelObserver = NotificationCenter.default.addObserver(
            forName: .cancelAnalyticsBuild,
            object: nil,
            queue: .main
        ) { [weak holder] _ in
            Task { @MainActor in
                holder?.unified?.cancelAnalyticsBuild()
            }
        }

        analyticsUpdateObserver = NotificationCenter.default.addObserver(
            forName: .requestAnalyticsUpdate,
            object: nil,
            queue: .main
        ) { [weak holder] _ in
            Task { @MainActor in
                holder?.unified?.updateAnalyticsNow()
            }
        }
    }

    @MainActor
    private func presentCrashRecoveryPrompt(newCrashCount: Int) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Crash report detected", comment: "Title of the crash recovery alert.")
        alert.informativeText = String(
            localized: "Agent Sessions detected \(newCrashCount) new crash reports from a prior run. You can email the report directly or export it and open a GitHub issue: https://github.com/jazzyalex/agent-sessions/issues/new",
            comment: "Crash recovery explanation. The count needs plural variants; the product name and URL remain verbatim."
        )
        alert.addButton(withTitle: String(localized: "Email Crash Report", comment: "Button that opens an email draft for a crash report."))
        alert.addButton(withTitle: String(localized: "Export + Open GitHub Issue", comment: "Button that exports a crash report and opens the issue tracker."))
        alert.addButton(withTitle: String(localized: "Later", comment: "Button that postpones handling a crash report."))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let didOpen = await openCrashReportEmailDraft()
            if didOpen {
                await CrashReportingService.shared.clearPendingReports()
            }
        case .alertSecondButtonReturn:
            let didExport = await exportCrashReportAndOpenIssue()
            if didExport {
                await CrashReportingService.shared.clearPendingReports()
            }
        default:
            await CrashReportingService.shared.deferPendingReports()
        }
    }

    @MainActor
    private func openCrashReportEmailDraft() async -> Bool {
        let maybeURL = await CrashReportingService.shared.supportEmailDraftURL(recipient: Self.crashSupportRecipient)
        guard let url = maybeURL else {
            await CrashReportingService.shared.setLastEmailError("Failed to build email draft URL.")
            showCrashPromptError(title: String(localized: "Unable to Prepare Email", comment: "Title of a crash-report email error."), message: String(localized: "The crash email draft could not be prepared.", comment: "Explanation when a crash-report email draft cannot be prepared."))
            return false
        }

        if NSWorkspace.shared.open(url) {
            await CrashReportingService.shared.markEmailDraftOpened()
            return true
        } else {
            await CrashReportingService.shared.setLastEmailError("Could not open the default email app.")
            showCrashPromptError(title: String(localized: "Unable to Open Email App", comment: "Title of an error opening the email app."), message: String(localized: "Please ensure a default email app is configured, or export the report and file a GitHub issue.", comment: "Recovery instructions when the email app cannot be opened."))
            return false
        }
    }

    @MainActor
    private func exportCrashReportAndOpenIssue() async -> Bool {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "agent-sessions-crash-report-\(Int(Date().timeIntervalSince1970)).json"

        guard panel.runModal() == .OK, let url = panel.url else { return false }

        do {
            try await CrashReportingService.shared.exportLatestPendingReport(to: url)
            _ = NSWorkspace.shared.open(Self.crashIssueURL)
            return true
        } catch {
            showCrashPromptError(title: String(localized: "Export Failed", comment: "Title of a crash-report export error."), message: error.localizedDescription)
            return false
        }
    }

    @MainActor
    private func showCrashPromptError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK", comment: "Confirmation button in an alert."))
        _ = alert.runModal()
    }
}

private struct WindowIdentifierRegistration: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> WindowIdentifierView {
        WindowIdentifierView(identifier: identifier)
    }

    func updateNSView(_ nsView: WindowIdentifierView, context: Context) {
        nsView.applyIdentifier(identifier)
    }
}

final class WindowIdentifierView: NSView {
    private var identifierValue: String

    init(identifier: String) {
        identifierValue = identifier
        super.init(frame: .zero)
        applyIdentifier(identifier)
    }

    required init?(coder: NSCoder) {
        identifierValue = ""
        super.init(coder: coder)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyIdentifier(identifierValue)
    }

    func applyIdentifier(_ identifier: String) {
        identifierValue = identifier
        window?.identifier = NSUserInterfaceItemIdentifier(identifier)
    }
}

private struct WindowOpenRegistrationView: View {
    let windowIdentifier: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .background(WindowIdentifierRegistration(identifier: windowIdentifier))
            .onAppear {
                AppWindowRouter.openAgentSessionsWindow = {
                    openWindow(id: AppWindowRouter.mainWindowSceneIdentifier)
                }
            }
    }
}
// MARK: - Onboarding window presentation

@MainActor
final class OnboardingWindowPresenter: NSObject, NSWindowDelegate {
    private weak var coordinator: OnboardingCoordinator?
    private var windowController: NSWindowController?
    private var hostingView: AppearanceHostingView?
    private var window: NSWindow?
    private var distributedObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var lastAppAppearanceRaw: String = UserDefaults.standard.string(forKey: "AppAppearance") ?? AppAppearance.system.rawValue
    private var state: OnboardingWindowState?

    func show(
        presentation: OnboardingPresentation,
        coordinator: OnboardingCoordinator,
        catalog: SessionProviderCatalog,
        codexUsageModel: CodexUsageModel,
        claudeUsageModel: ClaudeUsageModel
    ) {
        self.coordinator = coordinator
        state = OnboardingWindowState(
            presentation: presentation,
            coordinator: coordinator,
            catalog: catalog,
            codexUsageModel: codexUsageModel,
            claudeUsageModel: claudeUsageModel
        )

        let wrapped = makeRootView()
        if let wc = windowController, let hv = hostingView, let win = window {
            hv.rootView = wrapped
            applyAppearance(forceRedraw: true)
            wc.showWindow(nil)
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hv = AppearanceHostingView(rootView: wrapped)
        hv.onAppearanceChanged = { [weak self] in
            Task { @MainActor in
                self?.handleEffectiveAppearanceChange()
            }
        }

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentView = hv
        window.title = String(localized: "Onboarding", comment: "Title of the onboarding window.")
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 820, height: 700))
        window.minSize = NSSize(width: 820, height: 700)
        window.center()
        window.delegate = self

        let controller = NSWindowController(window: window)
        self.hostingView = hv
        self.window = window
        windowController = controller
        applyAppearance(forceRedraw: false)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleEffectiveAppearanceChange()
            }
        }

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleAppearancePreferenceChange()
            }
        }
    }

    func hide() {
        teardownObservers()
        windowController?.close()
    }

    func windowWillClose(_ notification: Notification) {
        teardownObservers()
        hostingView?.onAppearanceChanged = nil
        if coordinator?.presentation != nil {
            coordinator?.skip()
        }
        coordinator = nil
        windowController = nil
        hostingView = nil
        window = nil
        state = nil
    }
}
// (Legacy ContentView and FirstRunPrompt removed)

private struct OnboardingWindowState {
    let presentation: OnboardingPresentation
    let coordinator: OnboardingCoordinator
    let catalog: SessionProviderCatalog
    let codexUsageModel: CodexUsageModel
    let claudeUsageModel: ClaudeUsageModel
}

private struct OnboardingWindowRoot: View {
    let state: OnboardingWindowState

    @ViewBuilder
    private var presentedContent: some View {
        switch state.presentation {
        case .firstRunSetup:
            FirstRunSetupView(
                coordinator: state.coordinator,
                catalog: state.catalog
            )
        case .powerTips(let content):
            OnboardingSheetView(
                content: content,
                coordinator: state.coordinator
            )
        }
    }

    var body: some View {
        // Appearance comes only from `window.appearance` (see applyAppearance);
        // a per-theme `preferredColorScheme` switch rebuilds the view and sticks
        // on Dark → System. See PreferencesWindowRoot.
        presentedContent
    }
}

private extension OnboardingWindowPresenter {
    func teardownObservers() {
        if let o = distributedObserver { DistributedNotificationCenter.default().removeObserver(o) }
        distributedObserver = nil
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o) }
        defaultsObserver = nil
    }

    func makeRootView() -> AnyView {
        guard let state else { return AnyView(EmptyView()) }
        return AnyView(OnboardingWindowRoot(state: state))
    }

    func handleEffectiveAppearanceChange() {
        guard window != nil, hostingView != nil else { return }
        let raw = UserDefaults.standard.string(forKey: "AppAppearance") ?? AppAppearance.system.rawValue
        let appAppearance = AppAppearance(rawValue: raw) ?? .system
        guard appAppearance == .system else { return }
        applyAppearance(forceRedraw: true)
    }

    func handleAppearancePreferenceChange() {
        guard window != nil, hostingView != nil else { return }
        let raw = UserDefaults.standard.string(forKey: "AppAppearance") ?? AppAppearance.system.rawValue
        guard raw != lastAppAppearanceRaw else { return }
        lastAppAppearanceRaw = raw
        applyAppearance(forceRedraw: true)
    }

    func applyAppearance(forceRedraw: Bool) {
        let raw = UserDefaults.standard.string(forKey: "AppAppearance") ?? AppAppearance.system.rawValue
        // Keep the change-detection cache in sync (see PreferencesWindowController).
        lastAppAppearanceRaw = raw
        let appAppearance = AppAppearance(rawValue: raw) ?? .system
        switch appAppearance {
        case .system:
            window?.appearance = nil
        case .light:
            window?.appearance = NSAppearance(named: .aqua)
        case .dark:
            window?.appearance = NSAppearance(named: .darkAqua)
        }
        guard forceRedraw, let hv = hostingView else { return }
        hv.needsLayout = true
        hv.setNeedsDisplay(hv.bounds)
        hv.displayIfNeeded()
    }
}

// MARK: - Quota Meter placement defaults

extension AgentSessionsApp {
    /// Runs once per launch, before Sparkle starts (Sparkle writes `SUHasLaunchedBefore`).
    /// Fresh installs get `automatic`; old menu bar item users get `menuBar`; other existing
    /// installs keep `floating`.
    static func applyQuotaMeterPlacementDefaults(defaults: UserDefaults = .standard) {
        let isFreshInstall = defaults.object(forKey: "SUHasLaunchedBefore") == nil
            && defaults.object(forKey: "OnboardingFirstLaunchDate") == nil
        guard let value = QuotaMeterPlacementDefaults.valueToWrite(
            storedRaw: defaults.string(forKey: PreferencesKey.quotaMeterPlacement),
            menuBarEnabled: defaults.bool(forKey: PreferencesKey.menuBarEnabled),
            isFreshInstall: isFreshInstall
        ) else { return }
        defaults.set(value.rawValue, forKey: PreferencesKey.quotaMeterPlacement)
    }
}
