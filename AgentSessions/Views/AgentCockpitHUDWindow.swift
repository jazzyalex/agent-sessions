import SwiftUI
import AppKit

/// Which edge stays put when the Quota Meter window resizes.
///
/// The window is a pinned widget the user parks somewhere deliberate, so a
/// reveal/collapse round trip has to leave it exactly where it started. Growth
/// direction is chosen from the screen room available — near the bottom of the
/// display it grows *upward*, pinning its bottom edge — so the matching shrink
/// cannot simply pin the top: it has to release whichever edge that growth
/// pinned. Deciding independently is what made the window walk up the screen by
/// one toolbar height per right-click.
enum HUDLimitsResizeAnchor {
    /// - Parameters:
    ///   - isGrowing: target height exceeds the current height.
    ///   - growsDown: for a growth, whether there is room to expand downward.
    ///   - lastGrowAnchoredTop: what the most recent growth decided; a shrink
    ///     mirrors it instead of re-deciding.
    /// - Returns: true when the top edge stays fixed and the bottom edge moves.
    static func anchorsTop(isGrowing: Bool, growsDown: Bool, lastGrowAnchoredTop: Bool) -> Bool {
        isGrowing ? growsDown : lastGrowAnchoredTop
    }
}

/// How much measured panel content the fixed-size Quota Meter window shows. The
/// window sets `minSize == maxSize` and clips, so anything past the maximum is
/// cut off. It was 270 pt (9 × 30), which clipped the OpenCode group rendered
/// last; owner decision 2026-10-21 raised it to 500 pt instead of scrolling.
enum HUDLimitsContentHeight {
    static let minimum: CGFloat = 30
    static let maximum: CGFloat = 500
    static let openCodeGoMonthlyRow: CGFloat = 20
    static let openCodeGoMonthlyPadding: CGFloat = 4
    static let openCodeGoSeparatorSpacing: CGFloat = 7
    static let openCodeGoSeparatorRule: CGFloat = 1

    static func openCodeGoRetryHeight(enlarged: Bool) -> CGFloat {
        QuotaMeterTextMetrics.runwayRowHeight(enlarged: enlarged) + 2 * LayoutTokens.xs
    }

    // A saved frame can include the provider row, monthly row, retry caption,
    // and one separator even before the new window has measured any content.
    static let openCodeGoMaximum = QuotaMeterTextMetrics.providerRowHeight(enlarged: true)
        + openCodeGoMonthlyRow + openCodeGoMonthlyPadding + openCodeGoRetryHeight(enlarged: true)
        + openCodeGoSeparatorSpacing + openCodeGoSeparatorRule

    static func clamped(_ contentHeight: CGFloat, openCodeGoHeight: CGFloat = 0) -> CGFloat {
        max(minimum, min(contentHeight, maximum + min(openCodeGoHeight, openCodeGoMaximum)))
    }
}

/// Where a reopened Quota Meter window goes.
///
/// AppKit's frame autosave keeps whatever frame the window last had. A window that ran away
/// in size (it reached 4730 x 3150 pt across two displays) was saved that way, and restoring
/// that frame restarted the same resize loop, so the app crashed every time the Quota Meter
/// window opened. The window's size always comes from its content: only the saved top-left
/// corner is reused, and only when it is on a screen.
enum HUDLimitsSavedFrame {
    /// AppKit autosave name of the Quota Meter window's frame.
    static let autosaveName = "AgentCockpitHUDWindow.limits"
    static let toolbarHeight: CGFloat = 45
    static let disabledCalloutHeight: CGFloat = 56

    /// The frame AppKit saved for the Quota Meter window, if any.
    static func saved(in defaults: UserDefaults = .standard) -> CGRect? {
        parse(defaults.string(forKey: "NSWindow Frame \(autosaveName)"))
    }

    /// Reads AppKit's saved frame string: "x y width height", then the screen's frame.
    static func parse(_ saved: String?) -> CGRect? {
        guard let saved else { return nil }
        let fields = saved.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 4,
              let x = Double(fields[0]), x.isFinite,
              let y = Double(fields[1]), y.isFinite,
              let width = Double(fields[2]), width.isFinite, width > 0,
              let height = Double(fields[3]), height.isFinite, height > 0,
              (y + height).isFinite else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func restoredFrame(saved: CGRect, size: CGSize) -> CGRect? {
        guard let screen = QuotaMeterPlacementResolver.targetScreen(
            for: placementFrame(saved), screens: NSScreen.screens, frame: \.frame
        ) else { return nil }
        return restoredFrame(saved: saved, size: size, visibleFrame: screen.visibleFrame)
    }

    static func placementFrame(_ saved: CGRect) -> QuotaMeterPlacementResolver.SavedFrame {
        let maxWidth = HUDLimitsColumnLayout.compactContentWidth(enlarged: true)
        let maxHeight = HUDLimitsContentHeight.maximum + HUDLimitsContentHeight.openCodeGoMaximum
            + toolbarHeight + disabledCalloutHeight
        // AppKit serializes the autosaved frame in whole points.
        if saved.width > ceil(maxWidth) || saved.height > ceil(maxHeight) {
            return .oversized(saved)
        }
        return .window(saved)
    }

    static func restoredFrame(saved: CGRect, size: CGSize, visibleFrame: CGRect) -> CGRect {
        let x = max(visibleFrame.minX, min(saved.minX, visibleFrame.maxX - size.width))
        let clampedTop = min(visibleFrame.maxY, max(saved.maxY, visibleFrame.minY + size.height))
        return CGRect(x: x, y: clampedTop - size.height, width: size.width, height: size.height)
    }
}

/// The configurator's view; reports when SwiftUI puts it in (or takes it out of) a window.
private final class HUDWindowAttachmentView: NSView {
    var onMoveToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?()
    }
}

/// The floating Quota Meter window. AppKit owns it, as `QuotaStripController` owns the strip,
/// so SwiftUI never sizes it; `AgentCockpitHUDWindowConfigurator` does.
///
/// It used to be a SwiftUI `Window` scene. The scene kept switching its hosting view's sizing
/// options back on and, on every layout pass, resized the window by the gap between the
/// scene's default size (644 x 320) and the meter's own size. The window grew from its top-left
/// corner (to 4730 x 3150 pt on 2026-11-25) within one display cycle until AppKit threw "more
/// Update Constraints in Window passes than there are views in the window". Switching the
/// Quota Meter back to Desktop, opening it at launch and restoring it after a relaunch all
/// crashed that way.
@MainActor
final class QuotaMeterWindowController: NSObject, NSWindowDelegate {
    static let shared = QuotaMeterWindowController()
    /// Whether the window was open when the app last quit, so launch can reopen it (window
    /// restoration reopened the scene).
    static let openAtQuitKey = "QuotaMeterWindowOpenAtQuit"

    private var makeRootView: (() -> AnyView)?
    private var window: NSWindow?
    private let pollingSurfaceID = UUID()
    private var terminationObserver: NSObjectProtocol?
    private var appVisibilityObservers: [NSObjectProtocol] = []

    func configure(rootView: @escaping () -> AnyView) {
        makeRootView = rootView
        guard terminationObserver == nil else { return }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                UserDefaults.standard.set(self?.window?.isVisible ?? false, forKey: Self.openAtQuitKey)
            }
        }
        appVisibilityObservers = [NSApplication.didHideNotification, NSApplication.didUnhideNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePollingVisibility() }
            }
        }
    }

    func show() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            updatePollingVisibility()
            return
        }
        guard let makeRootView else { return }
        let window = QuotaMeterWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 120),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(AppWindowRouter.cockpitWindowIdentifier)
        window.title = "Quota Meter"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        if #unavailable(macOS 15.0) {
            window.isMovableByWindowBackground = true
        }
        // The hosting view sits inside a plain container: as the window's content view it
        // resizes the window itself (`updateAnimatedWindowSize`), even with `sizingOptions`
        // empty, and that is the loop above.
        let host = NSHostingView(rootView: draggableContent(makeRootView()))
        host.sizingOptions = []
        let container = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        // Start at the saved corner; the configurator sets the size once the content is laid out.
        if let saved = HUDLimitsSavedFrame.saved(),
           let frame = HUDLimitsSavedFrame.restoredFrame(
               saved: saved,
               size: window.frame.size
           ) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        updatePollingVisibility()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let minimized = notification.object as? NSWindow, minimized === window else { return }
        updatePollingVisibility()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let restored = notification.object as? NSWindow, restored === window else { return }
        updatePollingVisibility()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        QuotaMeterPollingRegistry.set(pollingSurfaceID, nil)
        // Removing the content runs SwiftUI's onDisappear, as closing the scene window did.
        closing.contentView = nil
        window = nil
    }

    private func updatePollingVisibility() {
        guard let window else { return }
        let isVisible = window.isVisible && !window.isMiniaturized && !NSApp.isHidden
        QuotaMeterPollingRegistry.set(pollingSurfaceID, .window(isVisible: isVisible))
    }

    @ViewBuilder
    private func draggableContent(_ content: AnyView) -> some View {
        // The titleless window's background is covered by the hosting view.
        if #available(macOS 15.0, *) {
            content
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents()
        } else {
            content.overlay(alignment: .leading) {
                // Use the meter's existing left padding so controls keep their clicks.
                QuotaMeterDragMargin().frame(width: 10)
            }
        }
    }
}

private struct QuotaMeterDragMargin: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            // Let the meter's right-click catcher receive secondary clicks.
            guard let event = NSApp.currentEvent,
                  event.type == .leftMouseDown,
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Keeps taking key once the configurator removes the title bar (the toolbar's popovers need it).
private final class QuotaMeterWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

struct AgentCockpitHUDWindowConfigurator: NSViewRepresentable {
    let isPinned: Bool
    let limitsContentHeight: CGFloat
    let limitsContentWidth: CGFloat
    let activeEnabled: Bool
    let compactToolbarVisible: Bool

    private var styleInputs: Coordinator.StyleInputs {
        Coordinator.StyleInputs(
            isPinned: isPinned,
            limitsContentHeight: limitsContentHeight,
            limitsContentWidth: limitsContentWidth,
            activeEnabled: activeEnabled,
            compactToolbarVisible: compactToolbarVisible
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = HUDWindowAttachmentView()
        let coordinator = context.coordinator
        view.onMoveToWindow = { [weak coordinator] in coordinator?.scheduleStyleApply() }
        context.coordinator.scheduleStyle(styleInputs, hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.scheduleStyle(styleInputs, hostView: nsView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
#if DEBUG
        private struct DebugAttachmentState {
            var activeConfiguratorCount: Int = 0
            var maxActiveConfiguratorCount: Int = 0
        }
        private static let debugAttachmentLock = NSLock()
        private static var debugAttachmentState = DebugAttachmentState()

        static func debugAttachmentSnapshot() -> (activeConfigurators: Int, maxActiveConfigurators: Int) {
            debugAttachmentLock.lock()
            let state = debugAttachmentState
            debugAttachmentLock.unlock()
            return (
                activeConfigurators: state.activeConfiguratorCount,
                maxActiveConfigurators: state.maxActiveConfiguratorCount
            )
        }

        private static func recordAttach() {
            debugAttachmentLock.lock()
            debugAttachmentState.activeConfiguratorCount += 1
            debugAttachmentState.maxActiveConfiguratorCount = max(
                debugAttachmentState.maxActiveConfiguratorCount,
                debugAttachmentState.activeConfiguratorCount
            )
            debugAttachmentLock.unlock()
        }

        private static func recordDetach() {
            debugAttachmentLock.lock()
            debugAttachmentState.activeConfiguratorCount = max(0, debugAttachmentState.activeConfiguratorCount - 1)
            debugAttachmentLock.unlock()
        }
#endif
        struct StyleInputs: Equatable {
            let isPinned: Bool
            let limitsContentHeight: CGFloat
            let limitsContentWidth: CGFloat
            let activeEnabled: Bool
            let compactToolbarVisible: Bool
        }

        private weak var window: NSWindow?
        private var baselineLevel: NSWindow.Level = .normal
        private var baselineCollectionBehavior: NSWindow.CollectionBehavior = []
        private var baselineHidesOnDeactivate: Bool = false
        private var baselineHasShadow: Bool = true
        private var baselineHasShadowCaptured = false
        private var baselineMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        private var baselineMaxSizeCaptured = false
        private var pendingFrameWorkItem: DispatchWorkItem?
        private var isApplyingFrame = false
        private var hasRestoredLimitsFrame = false
        // Keep pinned cockpit above regular windows without covering system tooltip windows.
        private static let pinnedWindowLevel: NSWindow.Level = .statusBar
        private static let pinnedCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        private let limitsAutosaveName = HUDLimitsSavedFrame.autosaveName
        private let limitsMinimumWidth: CGFloat = 220
        private let limitsDefaultFrameWidth: CGFloat = 380
        /// Which edge the last Quota Meter *growth* pinned, so the matching
        /// shrink can release the same one. See `HUDLimitsResizeAnchor`.
        private var lastLimitsGrowAnchoredTop: Bool = true
        private var lastAppliedCompactToolbarVisibility: Bool?
        private var lastAppliedStyleInputs: StyleInputs?
        private var pendingStyleInputs: StyleInputs?
        private weak var pendingHostView: NSView?
        private var styleApplyScheduled = false

        /// SwiftUI calls make/update while it renders the Quota Meter. Restyling, resizing or
        /// restoring the window inside that pass makes the hosting view lay out reentrantly
        /// (SwiftUI logs it), and the resize loop that crashed the app began right after those
        /// warnings. The window changes run on the next main-queue turn, with the latest inputs.
        func scheduleStyle(_ inputs: StyleInputs, hostView: NSView) {
            pendingStyleInputs = inputs
            pendingHostView = hostView
            scheduleStyleApply()
        }

        /// Also called when the configurator's view lands in a window: the first update can
        /// run before SwiftUI has put the view in the window it creates.
        func scheduleStyleApply() {
            guard !styleApplyScheduled else { return }
            styleApplyScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.styleApplyScheduled = false
                guard let inputs = self.pendingStyleInputs,
                      let window = self.pendingHostView?.window else { return }
                self.attach(to: window)
                self.applyStyleIfNeeded(inputs)
            }
        }

        func attach(to newWindow: NSWindow) {
            guard window !== newWindow else { return }
            if window != nil {
#if DEBUG
                Self.recordDetach()
#endif
            }
            window = newWindow
#if DEBUG
            Self.recordAttach()
#endif
            lastAppliedStyleInputs = nil
            hasRestoredLimitsFrame = false
            captureBaselineWindowStateIfSafe(from: newWindow)
        }

        deinit {
            pendingFrameWorkItem?.cancel()
            if window != nil {
#if DEBUG
                Self.recordDetach()
#endif
            }
        }

        func applyStyleIfNeeded(_ inputs: StyleInputs) {
            guard lastAppliedStyleInputs != inputs else { return }
            applyStyle(
                isPinned: inputs.isPinned,
                limitsContentHeight: inputs.limitsContentHeight,
                limitsContentWidth: inputs.limitsContentWidth,
                activeEnabled: inputs.activeEnabled,
                compactToolbarVisible: inputs.compactToolbarVisible
            )
            lastAppliedStyleInputs = inputs
        }

        func applyStyle(isPinned: Bool,
                        limitsContentHeight: CGFloat,
                        limitsContentWidth: CGFloat,
                        activeEnabled: Bool,
                        compactToolbarVisible: Bool) {
            guard let window else { return }
            captureBaselineWindowStateIfSafe(from: window)
            // The Quota Meter's chrome mode decides whether the toolbar is part
            // of the window at all, so unlike the retired Compact mode its
            // height does follow toolbar visibility.
            let includesToolbarForStableSizing = compactToolbarVisible

            if window.identifier?.rawValue != "AgentCockpit" {
                window.identifier = NSUserInterfaceItemIdentifier("AgentCockpit")
            }

            window.resizeIncrements = NSSize(width: 1, height: 1)
            window.contentResizeIncrements = NSSize(width: 1, height: 1)

            let previousCompactToolbarVisibility = lastAppliedCompactToolbarVisibility
            applyCompactChrome(to: window)

            let targetHeight = limitsWindowHeight(
                for: window,
                contentHeight: limitsContentHeight,
                includesDisabledCallout: !activeEnabled,
                includesToolbar: includesToolbarForStableSizing
            )
            // Hug the content width: fix the window to the limits row's natural
            // width so it never tucks wider than its content (no dead space on
            // the right). Resizes once when the Enlarged font toggles.
            let limitsWidth = max(limitsMinimumWidth, limitsContentWidth)
            window.minSize = NSSize(width: limitsWidth, height: targetHeight)
            window.maxSize = NSSize(width: limitsWidth, height: targetHeight)

            restoreLimitsFrameOnFirstAttach(
                window: window,
                activeEnabled: activeEnabled,
                compactToolbarVisible: includesToolbarForStableSizing,
                limitsContentHeight: limitsContentHeight
            )

            applyLimitsDefaultSize(
                to: window,
                contentHeight: limitsContentHeight,
                activeEnabled: activeEnabled,
                includesToolbar: compactToolbarVisible,
                appliesDefaultWidth: false,
                animated: previousCompactToolbarVisibility != compactToolbarVisible
            )
            lastAppliedCompactToolbarVisibility = compactToolbarVisible
            window.title = ""
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true

            if isPinned {
                window.level = Self.pinnedWindowLevel
                window.collectionBehavior = baselineCollectionBehavior.union(Self.pinnedCollectionBehavior)
                window.hidesOnDeactivate = false
            } else {
                // Restore non-pinned behavior to the window's baseline values.
                window.level = Self.sanitizedUnpinnedLevel(from: baselineLevel)
                window.collectionBehavior = Self.sanitizedUnpinnedCollectionBehavior(from: baselineCollectionBehavior)
                window.hidesOnDeactivate = baselineHidesOnDeactivate
            }
        }

        static func sanitizedUnpinnedLevel(from baselineLevel: NSWindow.Level) -> NSWindow.Level {
            if baselineLevel == .screenSaver || baselineLevel == pinnedWindowLevel {
                return .normal
            }
            return baselineLevel
        }

        static func sanitizedUnpinnedCollectionBehavior(from baselineCollectionBehavior: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
            baselineCollectionBehavior.subtracting(pinnedCollectionBehavior)
        }

        private func captureBaselineWindowStateIfSafe(from window: NSWindow) {
            // If the window is currently pinned, preserve the previous baseline so unpin restores
            // regular behavior instead of re-capturing pinned state as the baseline.
            guard window.level != .screenSaver,
                  window.level != Self.pinnedWindowLevel else { return }
            baselineLevel = window.level
            baselineCollectionBehavior = Self.sanitizedUnpinnedCollectionBehavior(from: window.collectionBehavior)
            baselineHidesOnDeactivate = window.hidesOnDeactivate
            if !baselineHasShadowCaptured {
                baselineHasShadow = window.hasShadow
                baselineHasShadowCaptured = true
            }
            if !baselineMaxSizeCaptured {
                baselineMaxSize = window.maxSize
                baselineMaxSizeCaptured = true
            }
        }

        private func applyCompactChrome(to window: NSWindow) {
            var compactMask = window.styleMask
            compactMask.remove(.titled)
            compactMask.insert(.fullSizeContentView)
            window.styleMask = compactMask
            window.title = ""
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            // Make the window transparent so the SwiftUI clipShape's rounded corners
            // are the only visible boundary — eliminates the double-corner artifact
            // caused by the NSWindow frame's own corner radius overlapping the view clip.
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            applyClearHostingBackground(to: window)
            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for buttonType in buttons {
                guard let button = window.standardWindowButton(buttonType) else { continue }
                button.isHidden = true
                button.isEnabled = false
            }
            if let container = window.standardWindowButton(.closeButton)?.superview {
                container.isHidden = true
            }
        }


        private func applyClearHostingBackground(to window: NSWindow) {
            for view in [window.contentView, window.contentView?.superview].compactMap({ $0 }) {
                view.wantsLayer = true
                view.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }


        /// Restores the Quota Meter's saved position once per attach, falling back
        /// to a default size when nothing usable was saved.
        ///
        /// This replaced a three-mode transition system when Compact and Full were
        /// retired. With one mode there is nothing to transition *between*, so the
        /// per-mode frame cache and the save-the-outgoing-mode step are gone; AppKit's
        /// own autosave (enabled by `setFrameAutosaveName`) persists moves and resizes.
        /// The saved size is never restored (see `HUDLimitsSavedFrame`): the size is the
        /// one `applyStyle` has just fixed as `minSize == maxSize`.
        private func restoreLimitsFrameOnFirstAttach(window: NSWindow,
                                                     activeEnabled: Bool,
                                                     compactToolbarVisible: Bool,
                                                     limitsContentHeight: CGFloat) {
            guard !hasRestoredLimitsFrame else { return }
            hasRestoredLimitsFrame = true

            let saved = HUDLimitsSavedFrame.saved()
            if window.frameAutosaveName != limitsAutosaveName {
                window.setFrameAutosaveName(limitsAutosaveName)
            }

            if let saved,
               let frame = HUDLimitsSavedFrame.restoredFrame(
                   saved: saved,
                   size: window.minSize
               ) {
                pendingFrameWorkItem?.cancel()
                window.setFrame(frame, display: true)
            } else {
                applyLimitsDefaultSize(
                    to: window,
                    contentHeight: limitsContentHeight,
                    activeEnabled: activeEnabled,
                    includesToolbar: compactToolbarVisible,
                    appliesDefaultWidth: true,
                    animated: false
                )
            }
        }



        private func limitsWindowHeight(for window: NSWindow,
                                        contentHeight: CGFloat,
                                        includesDisabledCallout: Bool,
                                        includesToolbar: Bool) -> CGFloat {
            let chromeHeight = max(window.frame.height - window.contentLayoutRect.height, 0)
            let calloutHeight = includesDisabledCallout ? HUDLimitsSavedFrame.disabledCalloutHeight : 0
            return (includesToolbar ? HUDLimitsSavedFrame.toolbarHeight : 0)
                + contentHeight
                + calloutHeight
                + chromeHeight
        }







        private func applyLimitsDefaultSize(to window: NSWindow,
                                            contentHeight: CGFloat,
                                            activeEnabled: Bool,
                                            includesToolbar: Bool,
                                            appliesDefaultWidth: Bool,
                                            animated: Bool) {
            // Clamp to maxSize.width so the window snaps to the hugged content width
            // even when its saved/previous frame was wider than the content.
            let unclampedWidth = appliesDefaultWidth
                ? max(window.minSize.width, limitsDefaultFrameWidth)
                : max(window.minSize.width, window.frame.width)
            let targetWidth = min(window.maxSize.width, unclampedWidth)
            let targetHeight = max(
                window.minSize.height,
                self.limitsWindowHeight(
                    for: window,
                    contentHeight: contentHeight,
                    includesDisabledCallout: !activeEnabled,
                    includesToolbar: includesToolbar
                )
            )

            var frame = window.frame
            let oldHeight = frame.height
            guard abs(frame.width - targetWidth) > 1 || abs(frame.height - targetHeight) > 1 else {
                return
            }

            frame.size.width = targetWidth
            frame.size.height = targetHeight

            // Reveal and collapse must pin the same edge, or the window walks.
            // Growth picks its direction from available screen room; the shrink
            // mirrors that choice rather than deciding for itself.
            let isGrowing = targetHeight > oldHeight
            let growsDown = isGrowing
                ? shouldGrowLimitsWindowDown(window: window, targetHeight: targetHeight)
                : false
            let anchorsTop = HUDLimitsResizeAnchor.anchorsTop(
                isGrowing: isGrowing,
                growsDown: growsDown,
                lastGrowAnchoredTop: lastLimitsGrowAnchoredTop
            )
            if isGrowing {
                lastLimitsGrowAnchoredTop = anchorsTop
            }
            if anchorsTop {
                frame.origin.y += oldHeight - targetHeight
            }
            // Animate only when the toolbar is toggling, so the window resize
            // moves with the toolbar reveal/hide instead of snapping. Other
            // limits resizes (content height changes) stay instant.
            setWindowFrame(frame, display: true, animate: animated)
        }

        /// Whether the window grows downward (top edge pinned) given the room
        /// available on screen. Only meaningful while growing — the caller must
        /// not consult it on a shrink, where its `guard` would answer `true`
        /// unconditionally and pin the top regardless of which edge the matching
        /// growth actually pinned.
        private func shouldGrowLimitsWindowDown(window: NSWindow, targetHeight: CGFloat) -> Bool {
            guard targetHeight > window.frame.height,
                  let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else {
                return true
            }
            let frame = window.frame
            let extraHeight = targetHeight - frame.height
            let roomBelow = max(0, frame.minY - visibleFrame.minY)
            let roomAbove = max(0, visibleFrame.maxY - frame.maxY)
            if roomBelow >= extraHeight { return true }
            if roomAbove >= extraHeight { return false }
            return roomBelow >= roomAbove
        }

        private func setWindowFrame(_ frame: NSRect, display: Bool, animate: Bool) {
            guard let window else { return }
            let current = window.frame
            guard abs(current.origin.x - frame.origin.x) > 1 ||
                    abs(current.origin.y - frame.origin.y) > 1 ||
                    abs(current.width - frame.width) > 1 ||
                    abs(current.height - frame.height) > 1 else {
                return
            }

            pendingFrameWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self, weak window] in
                guard let self, let window, !self.isApplyingFrame else { return }
                let current = window.frame
                guard abs(current.origin.x - frame.origin.x) > 1 ||
                        abs(current.origin.y - frame.origin.y) > 1 ||
                        abs(current.width - frame.width) > 1 ||
                        abs(current.height - frame.height) > 1 else {
                    return
                }
                self.isApplyingFrame = true
                window.setFrame(frame, display: display, animate: animate)
                self.isApplyingFrame = false
            }
            pendingFrameWorkItem = work
            DispatchQueue.main.async(execute: work)
        }
    }
}
