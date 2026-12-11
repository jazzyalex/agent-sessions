import AppKit
import Combine
import SwiftUI

// Only the collapsed wings are replaced. The checked-in expanded view and
// shape are compiled from Agent Sessions source in the run script.
struct QuotaStripWings: View {
    @ObservedObject var model: QuotaStripModel
    var body: some View { Color.clear }
}

@MainActor
final class QuotaFixture: ObservableObject {
    enum Stage { case loading, loaded, hidden }
    @Published var stage: Stage = .loading
}

struct DelayedQuotaRows: View {
    @ObservedObject var fixture: QuotaFixture
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Codex quota")
                .frame(minHeight: 28, alignment: .leading)
            switch fixture.stage {
            case .loading:
                Divider()
                Text("Reading quota…").frame(minHeight: 28)
            case .loaded:
                Divider()
                Text("Gemini      5h 76%     Weekly 62%").frame(minHeight: 28)
                Text("Other       5h 54%     Weekly 38%").frame(minHeight: 28)
            case .hidden:
                EmptyView()
            }
        }
        .font(.system(size: 14, weight: .medium, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(width: 365, alignment: .leading)
    }
}

@main
@MainActor
final class NativeNotch: NSObject, NSApplicationDelegate {
    private let model = QuotaStripModel(notchWidth: QuotaStripGeometry.virtualNotchWidth,
                                       notchHeight: QuotaStripGeometry.fallbackMenuBarHeight)
    private let fixture = QuotaFixture()
    private var panel: NSPanel?
    private var subscription: AnyCancellable?
    private var heights: [CGFloat] = []

    static func main() {
        let application = NSApplication.shared
        let delegate = NativeNotch()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main else { exit(4) }
        let frame = screen.frame
        model.contentMounted = true
        model.expanded = true
        let panel = NSPanel(contentRect: rect(size: model.panelSize, screen: frame),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let root = QuotaStripRootView(model: model, expandedContent: DelayedQuotaRows(fixture: fixture))
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        subscription = model.$expandedContentSize.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let panel = self.panel else { return }
                panel.setFrame(self.rect(size: self.model.panelSize, screen: frame), display: true)
            }
        }
        panel.orderFrontRegardless()
        print("Native panel uses \(ProcessInfo.processInfo.operatingSystemVersionString)")
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(1200))
            try capture("01-quota-loading")
            fixture.stage = .loaded
            try await Task.sleep(for: .milliseconds(1200))
            try capture("02-quota-loaded")
            fixture.stage = .hidden
            try await Task.sleep(for: .milliseconds(1200))
            try capture("03-provider-hidden")
            let grew = heights[1] - heights[0] >= 12
            let shrank = heights[1] - heights[2] >= 12
            print("grow=\(grew) shrink=\(shrank)")
            exit(grew && shrank ? 0 : 1)
        }
    }

    private func rect(size: CGSize, screen: CGRect) -> CGRect {
        CGRect(x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - size.height,
               width: size.width, height: size.height)
    }

    private func capture(_ name: String) throws {
        guard let panel, let view = panel.contentView else { exit(5) }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(6) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(7) }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try png.write(to: output.appendingPathComponent(name + ".png"))
        heights.append(panel.frame.height)
        print("\(name): panel=\(Int(panel.frame.width))x\(Int(panel.frame.height))")
    }
}
