import AppKit
import SwiftUI
import XCTest
@testable import AgentSessions

final class ColumnVisibilityStoreTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "ColumnVisibilityStoreTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Unable to create UserDefaults suite \(suiteName)")
        }
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    func testDefaultsLoadAsEnabled() {
        let (defaults, suite) = makeDefaults()
        let store = ColumnVisibilityStore(defaults: defaults)
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(store.showStarColumn)
        XCTAssertTrue(store.showSourceColumn)
        XCTAssertTrue(store.showTitleColumn)
        XCTAssertTrue(store.showModifiedColumn)
        XCTAssertTrue(store.showProjectColumn)
        XCTAssertTrue(store.showMsgsColumn)
        XCTAssertTrue(store.showSizeColumn)
        XCTAssertTrue(store.showRecordedCostColumn)
        XCTAssertTrue(store.showAPIEquivalentCostColumn)
        XCTAssertEqual(store.visibleColumnCount, ColumnVisibilityStore.Column.allCases.count)
    }

    func testPersistsChanges() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var store: ColumnVisibilityStore? = ColumnVisibilityStore(defaults: defaults)
        let initialToken = store?.changeToken
        store?.showTitleColumn = false
        let toggledToken = store?.changeToken
        store?.showProjectColumn = false
        store?.showSourceColumn = false
        store?.showStarColumn = false
        store?.showSizeColumn = false
        XCTAssertNotEqual(initialToken, toggledToken)
        store = nil // release to simulate app restart

        let rehydrated = ColumnVisibilityStore(defaults: defaults)
        XCTAssertFalse(rehydrated.showTitleColumn)
        XCTAssertFalse(rehydrated.showProjectColumn)
        XCTAssertFalse(rehydrated.showSourceColumn)
        XCTAssertFalse(rehydrated.showStarColumn)
        XCTAssertFalse(rehydrated.showSizeColumn)
        XCTAssertTrue(rehydrated.showMsgsColumn)
    }

    func testCostColumnsCanBeHiddenIndependentlyAndRestored() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ColumnVisibilityStore(defaults: defaults)
        store.showRecordedCostColumn = false
        let rehydrated = ColumnVisibilityStore(defaults: defaults)
        XCTAssertFalse(rehydrated.showRecordedCostColumn)
        XCTAssertTrue(rehydrated.showAPIEquivalentCostColumn)

        rehydrated.showAPIEquivalentCostColumn = false
        XCTAssertFalse(ColumnVisibilityStore(defaults: defaults).showAPIEquivalentCostColumn)

        rehydrated.restoreDefaults()
        let restored = ColumnVisibilityStore(defaults: defaults)
        XCTAssertTrue(restored.showRecordedCostColumn)
        XCTAssertTrue(restored.showAPIEquivalentCostColumn)
    }

    func testMigratesLegacyVisibilityKeysIncludingUnifiedAndFallbackSizeKeys() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: PreferencesKey.Unified.showSourceColumn)
        defaults.set(false, forKey: PreferencesKey.Unified.showStarColumn)
        defaults.set(false, forKey: "ShowSizeColumn")
        defaults.set(false, forKey: "ShowModifiedColumn")

        let store = ColumnVisibilityStore(defaults: defaults)
        XCTAssertFalse(store.showSourceColumn)
        XCTAssertFalse(store.showStarColumn)
        XCTAssertFalse(store.showSizeColumn)
        XCTAssertFalse(store.showModifiedColumn)
        XCTAssertEqual(store.tableCustomization[visibility: ColumnVisibilityStore.Column.source.customizationID], .hidden)
        XCTAssertEqual(store.tableCustomization[visibility: ColumnVisibilityStore.Column.star.customizationID], .hidden)
        XCTAssertEqual(store.tableCustomization[visibility: ColumnVisibilityStore.Column.size.customizationID], .hidden)
        XCTAssertEqual(store.tableCustomization[visibility: ColumnVisibilityStore.Column.modified.customizationID], .hidden)
        XCTAssertTrue(store.showTitleColumn)
    }

    func testCannotHideLastVisibleColumnViaPropertyOrTableCustomization() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ColumnVisibilityStore(defaults: defaults)
        for column in ColumnVisibilityStore.Column.allCases where column != .title {
            store.setVisible(false, for: column)
        }
        XCTAssertEqual(store.visibleColumnCount, 1)
        XCTAssertFalse(store.canToggleOff(.title))
        XCTAssertTrue(store.canToggleOff(.modified))

        // Direct property attempt must revert synchronously.
        store.showTitleColumn = false
        XCTAssertTrue(store.showTitleColumn)
        XCTAssertEqual(store.visibleColumnCount, 1)

        // Header-menu customization hiding the last column must also be reverted.
        var allHidden = store.tableCustomization
        allHidden[visibility: ColumnVisibilityStore.Column.title.customizationID] = .hidden
        let beforeRevision = store.customizationRevision
        store.applyTableCustomization(allHidden)
        XCTAssertTrue(store.showTitleColumn)
        XCTAssertEqual(store.tableCustomization[visibility: ColumnVisibilityStore.Column.title.customizationID], .visible)
        XCTAssertNotEqual(store.customizationRevision, beforeRevision)
    }

    func testTableCustomizationTwoWaySyncAndWidthPersistence() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ColumnVisibilityStore(defaults: defaults)

        // Header-menu hide updates @Published visibility and persists.
        var next = store.tableCustomization
        next[visibility: ColumnVisibilityStore.Column.modified.customizationID] = .hidden
        store.applyTableCustomization(next)
        XCTAssertFalse(store.showModifiedColumn)

        // User-resized widths persist clamped within [min, max] and allow shrinking narrower than text.
        let dateTextWidth = ("2 days ago" as NSString).size(
            withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]
        ).width
        let relativeSpec = ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .relative)
        let absoluteSpec = ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .absolute)
        XCTAssertLessThan(relativeSpec.min, dateTextWidth)
        XCTAssertLessThan(relativeSpec.ideal, 120)
        XCTAssertGreaterThan(absoluteSpec.ideal, relativeSpec.ideal)
        XCTAssertGreaterThanOrEqual(absoluteSpec.max, 240)

        store.recordUserWidth(44, for: .modified)
        store.recordUserWidth(5, for: .project) // below min -> clamped to min
        store.recordUserWidth(9999, for: .size) // above max -> clamped to max

        let rehydrated = ColumnVisibilityStore(defaults: defaults)
        XCTAssertFalse(rehydrated.showModifiedColumn)
        XCTAssertEqual(rehydrated.savedWidth(for: .modified), 44)
        XCTAssertEqual(rehydrated.savedWidth(for: .project), ColumnVisibilityStore.Column.project.widthSpec().min)
        XCTAssertEqual(rehydrated.savedWidth(for: .size), ColumnVisibilityStore.Column.size.widthSpec().max)

        // restoreDefaults clears saved widths, resets customization, and restores all columns.
        let beforeResetToken = rehydrated.layoutResetToken
        rehydrated.restoreDefaults()
        XCTAssertNotEqual(rehydrated.layoutResetToken, beforeResetToken)
        XCTAssertNil(rehydrated.savedWidth(for: .modified))
        XCTAssertTrue(rehydrated.showModifiedColumn)

        let afterReset = ColumnVisibilityStore(defaults: defaults)
        XCTAssertNil(afterReset.savedWidth(for: .modified))
        XCTAssertTrue(afterReset.showModifiedColumn)
        XCTAssertEqual(afterReset.visibleColumnCount, ColumnVisibilityStore.Column.allCases.count)
    }

    @MainActor
    func testSessionTableColumnBridgePreservesOrderWidthsAndInPlaceHiding() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ColumnVisibilityStore(defaults: defaults)
        let rows = [
            Session(
                id: "s1",
                source: .codex,
                startTime: Date(timeIntervalSinceNow: -7200),
                endTime: Date(timeIntervalSinceNow: -3600),
                model: nil,
                filePath: "/tmp/s1.jsonl",
                eventCount: 4,
                events: [],
                cwd: "/tmp/DemoRepo",
                repoName: "DemoRepo",
                lightweightTitle: "Column management check"
            )
        ]

        struct HarnessView: View {
            @ObservedObject var store: ColumnVisibilityStore
            let rows: [Session]
            let reorderGeneration: Int
            let modifiedDisplay: SessionIndexer.ModifiedDisplay

            private var customizationBinding: Binding<TableColumnCustomization<Session>> {
                Binding(
                    get: {
                        _ = store.customizationRevision
                        return store.tableCustomization
                    },
                    set: { store.applyTableCustomization($0) }
                )
            }

            var body: some View {
                let titleW = ColumnVisibilityStore.Column.title.widthSpec()
                let dateW = ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: modifiedDisplay)
                let projectW = ColumnVisibilityStore.Column.project.widthSpec()
                let tableIdentity = UnifiedTableIdentityPolicy.tableIdentity(
                    columnLayoutID: store.layoutResetToken,
                    reorderGeneration: reorderGeneration
                )
                Table(rows, columnCustomization: customizationBinding) {
                    TableColumn("Session") { (s: Session) in Text(s.listTitle).lineLimit(1) }
                        .width(min: titleW.min, ideal: titleW.ideal, max: titleW.max)
                        .customizationID(ColumnVisibilityStore.Column.title.customizationID)
                    TableColumn("Date") { (s: Session) in Text(s.modifiedRelative).lineLimit(1) }
                        .width(min: dateW.min, ideal: dateW.ideal, max: dateW.max)
                        .customizationID(ColumnVisibilityStore.Column.modified.customizationID)
                    TableColumn("Project") { (s: Session) in Text(s.rowRepoDisplay).lineLimit(1) }
                        .width(min: projectW.min, ideal: projectW.ideal, max: projectW.max)
                        .customizationID(ColumnVisibilityStore.Column.project.customizationID)
                }
                .id(tableIdentity)
                .background(
                    SessionTableColumnBridge(
                        columnVisibility: store,
                        modifiedDisplay: modifiedDisplay,
                        tableIdentity: tableIdentity
                    )
                )
                .tableStyle(.inset(alternatesRowBackgrounds: false))
            }
        }

        func pump(_ seconds: TimeInterval = 0.15) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        }

        func findTable(in root: NSView) -> NSTableView? {
            var queue: [NSView] = [root]
            while !queue.isEmpty {
                let node = queue.removeFirst()
                if let tv = node as? NSTableView { return tv }
                queue.append(contentsOf: node.subviews)
            }
            return nil
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 180),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: HarnessView(store: store, rows: rows, reorderGeneration: 0, modifiedDisplay: .relative))
        host.frame = window.contentView!.bounds
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        pump(0.25)

        guard let tableView = findTable(in: host) else {
            return XCTFail("Expected SwiftUI Table to create an NSTableView")
        }

        // 1. Native reordering enabled, Finder-style noColumnAutoresizing active, crisp initial Date width.
        XCTAssertTrue(tableView.allowsColumnReordering)
        XCTAssertEqual(tableView.columnAutoresizingStyle, .noColumnAutoresizing)
        let dateIndex = tableView.tableColumns.firstIndex { ColumnVisibilityStore.Column.fromHeaderTitle($0.title) == .modified }!
        let dateCol = tableView.tableColumns[dateIndex]
        XCTAssertEqual(dateCol.width, ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .relative).ideal, accuracy: 0.5)

        // 1b. Switching ModifiedDisplay to absolute auto-widens an unresized Date column in place.
        host.rootView = HarnessView(store: store, rows: rows, reorderGeneration: 0, modifiedDisplay: .absolute)
        host.layoutSubtreeIfNeeded()
        pump()
        XCTAssertEqual(dateCol.width, ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .absolute).ideal, accuracy: 0.5)
        XCTAssertNil(store.savedWidth(for: .modified))
        host.rootView = HarnessView(store: store, rows: rows, reorderGeneration: 0, modifiedDisplay: .relative)
        host.layoutSubtreeIfNeeded()
        pump()
        XCTAssertEqual(dateCol.width, ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .relative).ideal, accuracy: 0.5)

        // 2. Shrink Date smaller than text (42 pt) and reorder Date before Session.
        dateCol.width = 42
        NotificationCenter.default.post(
            name: NSTableView.columnDidResizeNotification,
            object: tableView,
            userInfo: ["NSTableColumn": dateCol, "NSOldWidth": 96.0]
        )
        pump()
        tableView.moveColumn(dateIndex, toColumn: 0)
        pump()
        XCTAssertEqual(store.savedWidth(for: .modified), 42)

        // 2b. Once manually resized, switching ModifiedDisplay keeps the user's 42 pt width.
        host.rootView = HarnessView(store: store, rows: rows, reorderGeneration: 0, modifiedDisplay: .absolute)
        host.layoutSubtreeIfNeeded()
        pump()
        XCTAssertEqual(dateCol.width, 42, accuracy: 0.5)
        host.rootView = HarnessView(store: store, rows: rows, reorderGeneration: 0, modifiedDisplay: .relative)
        host.layoutSubtreeIfNeeded()
        pump()

        // 3. Widening the window and hiding Project in-place must NOT stretch Date back up.
        window.setContentSize(NSSize(width: 1050, height: 180))
        host.frame = window.contentView!.bounds
        host.layoutSubtreeIfNeeded()
        pump()
        let tablePtrBeforeHide = Unmanaged.passUnretained(tableView).toOpaque()
        store.showProjectColumn = false
        pump()
        let tableAfterHide = findTable(in: host)!
        XCTAssertEqual(Unmanaged.passUnretained(tableAfterHide).toOpaque(), tablePtrBeforeHide)
        XCTAssertEqual(tableAfterHide.tableColumns.first?.width ?? 0, 42, accuracy: 0.5)
        XCTAssertTrue(tableAfterHide.tableColumns.first { ColumnVisibilityStore.Column.fromHeaderTitle($0.title) == .project }?.isHidden == true)

        // 4. Simulating a sort .id rebuild preserves exact order, visibility, AND 42 pt Date width.
        host.rootView = HarnessView(store: store, rows: rows, reorderGeneration: 1, modifiedDisplay: .relative)
        host.layoutSubtreeIfNeeded()
        pump(0.25)
        let rebuiltTable = findTable(in: host)!
        XCTAssertEqual(ColumnVisibilityStore.Column.fromHeaderTitle(rebuiltTable.tableColumns[0].title), .modified)
        XCTAssertEqual(rebuiltTable.tableColumns[0].width, 42, accuracy: 0.5)
        XCTAssertTrue(rebuiltTable.tableColumns.first { ColumnVisibilityStore.Column.fromHeaderTitle($0.title) == .project }?.isHidden == true)

        // 5. Simulating app relaunch with a fresh store + fresh Table preserves everything.
        let relaunchedStore = ColumnVisibilityStore(defaults: defaults)
        let host2 = NSHostingView(rootView: HarnessView(store: relaunchedStore, rows: rows, reorderGeneration: 0, modifiedDisplay: .relative))
        host2.frame = window.contentView!.bounds
        window.contentView = host2
        host2.layoutSubtreeIfNeeded()
        pump(0.25)
        let relaunchedTable = findTable(in: host2)!
        XCTAssertEqual(ColumnVisibilityStore.Column.fromHeaderTitle(relaunchedTable.tableColumns[0].title), .modified)
        XCTAssertEqual(relaunchedTable.tableColumns[0].width, 42, accuracy: 0.5)
        XCTAssertTrue(relaunchedTable.tableColumns.first { ColumnVisibilityStore.Column.fromHeaderTitle($0.title) == .project }?.isHidden == true)

        // 6. Reset Columns restores default order, visibility, AND default widths without saving stale widths.
        relaunchedStore.restoreDefaults()
        pump(0.25)
        let resetTable = findTable(in: host2)!
        XCTAssertEqual(ColumnVisibilityStore.Column.fromHeaderTitle(resetTable.tableColumns[0].title), .title)
        XCTAssertEqual(ColumnVisibilityStore.Column.fromHeaderTitle(resetTable.tableColumns[1].title), .modified)
        XCTAssertEqual(resetTable.tableColumns[1].width, ColumnVisibilityStore.Column.modified.widthSpec(modifiedDisplay: .relative).ideal, accuracy: 0.5)
        XCTAssertFalse(resetTable.tableColumns.contains(where: \.isHidden))
        XCTAssertNil(relaunchedStore.savedWidth(for: .modified))
    }
}
