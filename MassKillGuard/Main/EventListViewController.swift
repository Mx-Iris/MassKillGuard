import AppKit
import MassKillGuardApp
import os

/// The events that the guard has written down, the newest first.
///
/// The log can have tens of thousands of them, so the rows come straight from the
/// model, and no data source compares them all with each other.
@Loggable(subsystem: "local.mass-kill-guard")
final class EventListViewController: NSTableViewController {
    /// Something in the list that stays where it is on the screen.
    private struct Anchor {
        var identifier: Int
        /// How far the row reaches above what is visible.
        var distance: CGFloat
    }

    private let guardModel: GuardModel
    private let eventListModel: EventListModel
    /// What the table shows.
    private var entries: [EventStore.Entry] = []
    /// Whether the selection changes because of the model and not because of the
    /// user.
    private var isUpdating = false
    private var lastRevealCount = 0
    /// Whether the selected row has to come into view once there is room for it.
    private var needsReveal = false
    /// What was logged last.
    private var loggedContents: (latestIdentifier: Int?, isComplete: Bool)?

    init(guardModel: GuardModel, eventListModel: EventListModel) {
        self.guardModel = guardModel
        self.eventListModel = eventListModel
        super.init(style: .inset)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.rowHeight = 46
        tableView.allowsMultipleSelection = false
        tableView.setAccessibilityLabel("Events")
        observe { [unowned self] in
            show(
                eventListModel.entries, selectedIdentifier: eventListModel.selectedEntry?.identifier,
                revealCount: eventListModel.revealCount
            )
            logContents(isComplete: eventListModel.isComplete)
        }
        observe { [unowned self] in
            contentUnavailableConfiguration = eventListModel.emptiness.map { Self.configuration(for: $0, filter: eventListModel.filter) }
        }
        // Events of today do not say which day it was.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimes() }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        updateTimes()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        revealSelectionIfNeeded()
    }

    // MARK: - What the model says

    private func show(_ newEntries: [EventStore.Entry], selectedIdentifier: Int?, revealCount: Int) {
        isUpdating = true
        defer { isUpdating = false }
        let isLonger = newEntries.count >= entries.count
            && zip(entries, newEntries).allSatisfy { $0.identifier == $1.identifier }
        if !isLonger {
            let anchor = anchor
            entries = newEntries
            tableView.reloadData()
            // The table is as high as it has to be right after this.
            tableView.noteNumberOfRowsChanged()
            keep(anchor)
        } else if newEntries.count > entries.count {
            entries = newEntries
            tableView.noteNumberOfRowsChanged()
        }

        let selectedRow = selectedIdentifier.flatMap(eventListModel.row(of:))
        let selectedRowIndexes = selectedRow.map { IndexSet(integer: $0) } ?? []
        if tableView.selectedRowIndexes != selectedRowIndexes {
            tableView.selectRowIndexes(selectedRowIndexes, byExtendingSelection: false)
        }
        if revealCount != lastRevealCount {
            lastRevealCount = revealCount
            needsReveal = true
            revealSelectionIfNeeded()
            logSelection()
        }
    }

    /// What should not move when rows come or go, or `nil` when the list is at its
    /// top, where new events should show.
    private var anchor: Anchor? {
        guard let scrollView = tableView.enclosingScrollView else {
            return nil
        }
        // Bars cover the top of the list.
        let top = scrollView.contentView.bounds.minY + scrollView.contentInsets.top
        let row = tableView.rows(in: NSRect(x: 0, y: top, width: tableView.bounds.width, height: tableView.rowHeight)).location
        guard top > 1, entries.indices.contains(row) else {
            return nil
        }
        return Anchor(identifier: entries[row].identifier, distance: top - tableView.rect(ofRow: row).minY)
    }

    private func keep(_ anchor: Anchor?) {
        guard let anchor, let scrollView = tableView.enclosingScrollView, let row = eventListModel.row(of: anchor.identifier) else {
            return
        }
        let top = tableView.rect(ofRow: row).minY + anchor.distance
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: top - scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func revealSelectionIfNeeded() {
        // Without a height, a bar would cover the row later on.
        guard needsReveal, tableView.selectedRow >= 0, let scrollView = tableView.enclosingScrollView,
              view.window != nil, scrollView.contentView.bounds.height > 0 else {
            return
        }
        needsReveal = false
        // The scroll view only learns there about the bars over it.
        scrollView.tile()
        tableView.scrollRowToVisible(tableView.selectedRow)
    }

    private func updateTimes() {
        tableView.reconfigureRows(at: tableView.box.visibleRowIndexes)
    }

    /// Says which event somebody has asked for in a notification or in the menu.
    private func logSelection() {
        guard entries.indices.contains(tableView.selectedRow) else {
            return
        }
        let event = entries[tableView.selectedRow].event
        // Scripts/check-app.zsh reads this.
        #log(.default, """
        app: list selected=\(event.outcome.rawValue, privacy: .public) command=\(event.shortCommand, privacy: .public)
        """)
    }

    private func logContents(isComplete: Bool) {
        let latestEntry = entries.first
        // Not for each part of a long log.
        guard loggedContents.map({ $0 != (latestEntry?.identifier, isComplete) }) ?? true else {
            return
        }
        loggedContents = (latestEntry?.identifier, isComplete)
        // Scripts/check-app.zsh reads this.
        #log(.default, """
        app: list events=\(self.entries.count, privacy: .public) complete=\(isComplete, privacy: .public) \
        latest=\(latestEntry?.event.outcome.rawValue ?? "-", privacy: .public) \
        command=\(latestEntry?.event.shortCommand ?? "-", privacy: .public)
        """)
    }

    private static func configuration(
        for emptiness: EventListModel.Emptiness, filter: EventListModel.Filter
    ) -> NSContentUnavailableConfiguration {
        guard emptiness != .reading else {
            return .loading()
        }
        var configuration = NSContentUnavailableConfiguration.empty()
        guard emptiness == .noMatches else {
            configuration.image = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: nil)
            configuration.text = "Nothing was stopped yet"
            configuration.secondaryText = "What would end too many programs or a protected one shows up here."
            return configuration
        }
        configuration.image = NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: nil)
        configuration.text = switch filter {
        case .all, .stopped: "Nothing was stopped"
        case .recorded: "Nothing was only recorded"
        case .letGo: "Nothing was let go"
        }
        configuration.secondaryText = "Choose All to see the other events."
        return configuration
    }

    // MARK: - The table

    override func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    override func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cellView = tableView.box.makeView(ofClass: EventCellView.self)
        cellView.show(entries[row].event, time: guardModel.time(of: entries[row].event))
        return cellView
    }

    override func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else {
            return
        }
        let row = tableView.selectedRow
        eventListModel.select(entries.indices.contains(row) ? entries[row] : nil)
    }
}

// Command-C copies the whole command of the selected event.
extension EventListViewController: NSUserInterfaceValidations {
    @objc func copy(_ sender: Any?) {
        if let event = eventListModel.selectedEntry?.event {
            NSPasteboard.general.string = event.command
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action != #selector(copy(_:)) || eventListModel.selectedEntry != nil
    }
}
