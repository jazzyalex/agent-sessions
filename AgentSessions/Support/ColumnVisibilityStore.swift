import Foundation
import Combine
import SwiftUI

/// Tracks visibility, ordering, and widths for session table columns and persists preferences.
final class ColumnVisibilityStore: ObservableObject {
    enum Column: String, CaseIterable, Identifiable {
        case star
        case source
        case title
        case modified
        case project
        case recordedCost
        case apiEquivalentCost
        case messages
        case size

        struct WidthSpec: Equatable {
            let min: CGFloat
            let ideal: CGFloat
            let max: CGFloat
        }

        var id: String { rawValue }
        var customizationID: String { rawValue }

        /// Primary UserDefaults key persisted for backward compatibility.
        var defaultsKey: String {
            switch self {
            case .star: return PreferencesKey.Unified.showStarColumn
            case .source: return PreferencesKey.Unified.showSourceColumn
            case .title: return "ShowTitleColumn"
            case .modified: return "ShowModifiedColumn"
            case .project: return "ShowProjectColumn"
            case .recordedCost: return "ShowRecordedCostColumn"
            case .apiEquivalentCost: return "ShowAPIEquivalentCostColumn"
            case .messages: return "ShowMsgsColumn"
            case .size: return PreferencesKey.Unified.showSizeColumn
            }
        }

        /// Legacy keys consulted on migration if `defaultsKey` is unset, and mirrored on write.
        var legacyDefaultsKeys: [String] {
            switch self {
            case .size: return ["ShowSizeColumn"]
            default: return []
            }
        }

        /// Localized header text matching `TableColumn` titles in `UnifiedSessionsView`.
        var headerTitle: String {
            switch self {
            case .star: return "★"
            case .source: return String(localized: "Agent")
            case .title: return String(localized: "Session")
            case .modified: return String(localized: "Date")
            case .project: return String(localized: "Project")
            case .recordedCost: return String(localized: "Recorded cost")
            case .apiEquivalentCost: return String(localized: "API-equivalent")
            case .messages: return String(localized: "Msgs")
            case .size: return String(localized: "Size")
            }
        }

        func widthSpec(modifiedDisplay: SessionIndexer.ModifiedDisplay = .relative) -> WidthSpec {
            switch self {
            case .star:
                return WidthSpec(min: 24, ideal: 36, max: 64)
            case .source:
                return WidthSpec(min: 24, ideal: 100, max: 240)
            case .title:
                return WidthSpec(min: 60, ideal: 320, max: 2000)
            case .modified:
                switch modifiedDisplay {
                case .relative:
                    return WidthSpec(min: 24, ideal: 96, max: 280)
                case .absolute:
                    return WidthSpec(min: 24, ideal: 140, max: 280)
                }
            case .project:
                return WidthSpec(min: 24, ideal: 150, max: 500)
            case .recordedCost:
                return WidthSpec(min: 24, ideal: 112, max: 260)
            case .apiEquivalentCost:
                return WidthSpec(min: 24, ideal: 116, max: 260)
            case .messages:
                return WidthSpec(min: 24, ideal: 56, max: 160)
            case .size:
                return WidthSpec(min: 24, ideal: 72, max: 180)
            }
        }

        static func fromHeaderTitle(_ title: String) -> Column? {
            allCases.first { $0.headerTitle == title }
        }
    }

    private let defaults: UserDefaults
    private var isApplyingState = false
    private var lastPersistedCustomizationData: Data?
    private var savedWidths: [Column: CGFloat]

    /// Native SwiftUI column order/visibility customization. Stored non-`@Published` so
    /// live width drags never trigger full view-tree recomputation; external programmatic
    /// mutations bump `customizationRevision` instead.
    private(set) var tableCustomization: TableColumnCustomization<Session>

    @Published var showStarColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .star, oldValue: oldValue, newValue: showStarColumn) }
    }
    @Published var showSourceColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .source, oldValue: oldValue, newValue: showSourceColumn) }
    }
    @Published var showTitleColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .title, oldValue: oldValue, newValue: showTitleColumn) }
    }
    @Published var showModifiedColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .modified, oldValue: oldValue, newValue: showModifiedColumn) }
    }
    @Published var showProjectColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .project, oldValue: oldValue, newValue: showProjectColumn) }
    }
    @Published var showMsgsColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .messages, oldValue: oldValue, newValue: showMsgsColumn) }
    }
    @Published var showSizeColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .size, oldValue: oldValue, newValue: showSizeColumn) }
    }
    @Published var showRecordedCostColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .recordedCost, oldValue: oldValue, newValue: showRecordedCostColumn) }
    }
    @Published var showAPIEquivalentCostColumn: Bool {
        didSet { handlePublishedVisibilityDidSet(column: .apiEquivalentCost, oldValue: oldValue, newValue: showAPIEquivalentCostColumn) }
    }

    /// Bumped whenever any column's visibility changes.
    @Published private(set) var changeToken: UUID = UUID()
    /// Bumped when `tableCustomization` changes outside the `Table` binding (Settings,
    /// View menu, last-column revert, or reset) so `Table` applies the update in place.
    @Published private(set) var customizationRevision: Int = 0
    /// Bumped only on explicit reset so `UnifiedSessionsView` rebuilds the `Table`
    /// with default column order and default ideal widths.
    @Published private(set) var layoutResetToken: UUID = UUID()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.savedWidths = Self.loadSavedWidths(from: defaults)

        var loadedCustomization: TableColumnCustomization<Session>
        var initialVisibility: [Column: Bool] = [:]

        if let data = defaults.data(forKey: PreferencesKey.Unified.tableColumnCustomization),
           let decoded = try? JSONDecoder().decode(TableColumnCustomization<Session>.self, from: data) {
            loadedCustomization = decoded
            lastPersistedCustomizationData = data
            for column in Column.allCases {
                initialVisibility[column] = (decoded[visibility: column.customizationID] != .hidden)
            }
        } else {
            loadedCustomization = TableColumnCustomization<Session>()
            for column in Column.allCases {
                let visible = Self.initialLegacyValue(for: column, defaults: defaults, fallback: true)
                initialVisibility[column] = visible
                if !visible {
                    loadedCustomization[visibility: column.customizationID] = .hidden
                }
            }
        }

        // Guarantee at least one column is visible even if all persisted keys were false.
        if !initialVisibility.values.contains(true) {
            initialVisibility[.title] = true
            loadedCustomization[visibility: Column.title.customizationID] = .visible
        }

        self.tableCustomization = loadedCustomization
        self.showStarColumn = initialVisibility[.star] ?? true
        self.showSourceColumn = initialVisibility[.source] ?? true
        self.showTitleColumn = initialVisibility[.title] ?? true
        self.showModifiedColumn = initialVisibility[.modified] ?? true
        self.showProjectColumn = initialVisibility[.project] ?? true
        self.showMsgsColumn = initialVisibility[.messages] ?? true
        self.showSizeColumn = initialVisibility[.size] ?? true
        self.showRecordedCostColumn = initialVisibility[.recordedCost] ?? true
        self.showAPIEquivalentCostColumn = initialVisibility[.apiEquivalentCost] ?? true
    }

    var visibleColumnCount: Int {
        Column.allCases.reduce(into: 0) { count, column in
            if isVisible(column) { count += 1 }
        }
    }

    func isVisible(_ column: Column) -> Bool {
        switch column {
        case .star: return showStarColumn
        case .source: return showSourceColumn
        case .title: return showTitleColumn
        case .modified: return showModifiedColumn
        case .project: return showProjectColumn
        case .recordedCost: return showRecordedCostColumn
        case .apiEquivalentCost: return showAPIEquivalentCostColumn
        case .messages: return showMsgsColumn
        case .size: return showSizeColumn
        }
    }

    /// Returns `false` only when `column` is the last remaining visible column.
    func canToggleOff(_ column: Column) -> Bool {
        !isVisible(column) || visibleColumnCount > 1
    }

    func binding(for column: Column) -> Binding<Bool> {
        Binding(
            get: { self.isVisible(column) },
            set: { self.setVisible($0, for: column) }
        )
    }

    func setVisible(_ visible: Bool, for column: Column) {
        switch column {
        case .star: showStarColumn = visible
        case .source: showSourceColumn = visible
        case .title: showTitleColumn = visible
        case .modified: showModifiedColumn = visible
        case .project: showProjectColumn = visible
        case .recordedCost: showRecordedCostColumn = visible
        case .apiEquivalentCost: showAPIEquivalentCostColumn = visible
        case .messages: showMsgsColumn = visible
        case .size: showSizeColumn = visible
        }
    }

    /// Called by the `Table`'s `columnCustomization` binding when the user drags headers,
    /// resizes columns, or toggles visibility from the column header context menu.
    func applyTableCustomization(_ next: TableColumnCustomization<Session>) {
        var adjusted = next
        let nextVisibleCount = Column.allCases.reduce(into: 0) { count, column in
            if adjusted[visibility: column.customizationID] != .hidden { count += 1 }
        }
        var revertedLastColumn = false
        if nextVisibleCount == 0 {
            let keep = Column.allCases.filter { isVisible($0) }
            for column in (keep.isEmpty ? [Column.title] : keep) {
                adjusted[visibility: column.customizationID] = .visible
            }
            revertedLastColumn = true
        }

        tableCustomization = adjusted
        persistTableCustomization()

        var visibilityChanged = false
        isApplyingState = true
        for column in Column.allCases {
            let visible = adjusted[visibility: column.customizationID] != .hidden
            if isVisible(column) != visible {
                setPublishedVisibility(visible, for: column)
                writeLegacyDefaults(visible, for: column)
                visibilityChanged = true
            }
        }
        isApplyingState = false

        if revertedLastColumn {
            customizationRevision &+= 1
        }
        if visibilityChanged {
            notifyChange()
        }
    }

    func savedWidth(for column: Column) -> CGFloat? {
        savedWidths[column]
    }

    func effectiveWidth(
        for column: Column,
        modifiedDisplay: SessionIndexer.ModifiedDisplay = .relative
    ) -> CGFloat {
        let spec = column.widthSpec(modifiedDisplay: modifiedDisplay)
        if let saved = savedWidths[column] {
            return min(max(saved, spec.min), spec.max)
        }
        return spec.ideal
    }

    func recordUserWidth(_ width: CGFloat, for column: Column) {
        guard width.isFinite else { return }
        let spec = column.widthSpec()
        let clamped = min(max(width, spec.min), spec.max)
        if let existing = savedWidths[column], abs(existing - clamped) < 0.5 {
            return
        }
        savedWidths[column] = clamped
        persistSavedWidths()
    }

    /// Reset visibility, order, and widths back to defaults without removing other preferences.
    func restoreDefaults() {
        savedWidths.removeAll()
        defaults.removeObject(forKey: PreferencesKey.Unified.tableColumnWidths)
        defaults.removeObject(forKey: PreferencesKey.Unified.tableColumnCustomization)
        lastPersistedCustomizationData = nil
        tableCustomization = TableColumnCustomization<Session>()

        isApplyingState = true
        for column in Column.allCases {
            setPublishedVisibility(true, for: column)
            writeLegacyDefaults(true, for: column)
        }
        isApplyingState = false

        customizationRevision &+= 1
        layoutResetToken = UUID()
        notifyChange()
    }

    // MARK: - Private helpers

    private func handlePublishedVisibilityDidSet(column: Column, oldValue: Bool, newValue: Bool) {
        guard !isApplyingState, newValue != oldValue else { return }
        if !newValue && visibleColumnCount == 0 {
            isApplyingState = true
            setPublishedVisibility(true, for: column)
            isApplyingState = false
            return
        }
        writeLegacyDefaults(newValue, for: column)
        tableCustomization[visibility: column.customizationID] = newValue ? .visible : .hidden
        persistTableCustomization()
        customizationRevision &+= 1
        notifyChange()
    }

    private func setPublishedVisibility(_ visible: Bool, for column: Column) {
        switch column {
        case .star: showStarColumn = visible
        case .source: showSourceColumn = visible
        case .title: showTitleColumn = visible
        case .modified: showModifiedColumn = visible
        case .project: showProjectColumn = visible
        case .recordedCost: showRecordedCostColumn = visible
        case .apiEquivalentCost: showAPIEquivalentCostColumn = visible
        case .messages: showMsgsColumn = visible
        case .size: showSizeColumn = visible
        }
    }

    private func writeLegacyDefaults(_ visible: Bool, for column: Column) {
        defaults.set(visible, forKey: column.defaultsKey)
        for legacyKey in column.legacyDefaultsKeys {
            defaults.set(visible, forKey: legacyKey)
        }
    }

    private func persistTableCustomization() {
        guard let data = try? JSONEncoder().encode(tableCustomization) else { return }
        if data == lastPersistedCustomizationData { return }
        lastPersistedCustomizationData = data
        defaults.set(data, forKey: PreferencesKey.Unified.tableColumnCustomization)
    }

    private func persistSavedWidths() {
        var encoded: [String: Double] = [:]
        for (column, width) in savedWidths {
            encoded[column.rawValue] = Double(width)
        }
        defaults.set(encoded, forKey: PreferencesKey.Unified.tableColumnWidths)
    }

    private static func initialLegacyValue(
        for column: Column,
        defaults: UserDefaults,
        fallback: Bool
    ) -> Bool {
        if let value = defaults.object(forKey: column.defaultsKey) as? Bool {
            return value
        }
        for legacyKey in column.legacyDefaultsKeys {
            if let value = defaults.object(forKey: legacyKey) as? Bool {
                return value
            }
        }
        return fallback
    }

    private static func loadSavedWidths(from defaults: UserDefaults) -> [Column: CGFloat] {
        guard let raw = defaults.dictionary(forKey: PreferencesKey.Unified.tableColumnWidths) else {
            return [:]
        }
        var result: [Column: CGFloat] = [:]
        for (key, value) in raw {
            guard let column = Column(rawValue: key) else { continue }
            let numeric: CGFloat?
            if let doubleValue = value as? Double {
                numeric = CGFloat(doubleValue)
            } else if let number = value as? NSNumber {
                numeric = CGFloat(number.doubleValue)
            } else {
                numeric = nil
            }
            guard let width = numeric, width.isFinite else { continue }
            let spec = column.widthSpec()
            result[column] = min(max(width, spec.min), spec.max)
        }
        return result
    }

    private func notifyChange() {
        changeToken = UUID()
    }
}
