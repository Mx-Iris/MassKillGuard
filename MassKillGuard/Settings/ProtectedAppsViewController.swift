import AppKit
import MassKillGuardApp
import System

/// The apps that nobody should end, with everything that is needed to edit them.
final class ProtectedAppsViewController: XiblessViewController<NSView>, NSTableViewDataSource, NSTableViewDelegate {
    private let settingsModel: SettingsModel
    private let width: CGFloat

    private let listView = ProtectedAppListView(frame: .zero)
    private lazy var addButton = Button(title: "Add…", target: self, action: #selector(addApps))
    private lazy var removeButton = Button(title: "Remove", target: self, action: #selector(removeSelectedApps))

    /// What the table shows. Reading it from the model again would search the disk.
    private var rows: [ProtectedAppRow] = []
    private var isEditable = false

    /// - Parameter width: How wide the view is going to be.
    init(settingsModel: SettingsModel, width: CGFloat) {
        self.settingsModel = settingsModel
        self.width = width
        super.init(viewGenerator: NSView())
    }

    var tableView: NSTableView {
        listView.tableView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let titleLabel = NSTextField(labelWithString: "Protected Apps")
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        let captionLabel = NSTextField(
            wrappingLabelWithString: "No command can end these, not even one at a time. You still can."
        )
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.isSelectable = false
        captionLabel.preferredMaxLayoutWidth = width
        for button in [addButton, removeButton] {
            button.borderShape = .capsule
        }
        addButton.setAccessibilityLabel("Add protected apps")
        removeButton.setAccessibilityLabel("Remove the selected apps")

        listView.tableView.dataSource = self
        listView.tableView.delegate = self
        listView.tableView.deleteSelection = { [unowned self] in removeSelectedApps() }
        listView.appCount = { [unowned self] urls in
            settingsModel.isEditable ? urls.count(where: { ProtectedApp(at: $0) != nil }) : 0
        }
        listView.takeApps = { [unowned self] urls in add(urls) }

        let stackView = VStackView(alignment: .leading, spacing: 8) {
            titleLabel.stackView.customSpacing(2)
            captionLabel.stackView.fill()
            listView.stackView.fill()
            HStackView(distribution: .fill, spacing: 8) {
                addButton
                removeButton
            }
        }
        contentView.addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }

        observe { [unowned self] in refresh() }
        // Nobody says when an app is moved away or put back.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowHasBecomeKey), name: NSWindow.didBecomeKeyNotification, object: nil
        )
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // Without this, nothing tells that there are more than fit.
        listView.scrollView.flashScrollers()
    }

    @objc private func windowHasBecomeKey(_ notification: Notification) {
        if let window = view.window, notification.object as? NSWindow === window {
            refresh()
        }
    }

    // MARK: - What the model says

    /// Shows the apps as the model has them now, and looks for them on the disk.
    func refresh() {
        let oldRows = rows
        rows = settingsModel.protectedAppRows
        isEditable = settingsModel.isEditable
        if rows.map(\.id) == oldRows.map(\.id) {
            // The cells stay, and with them the keyboard focus of a pop-up button.
            tableView.reconfigureRows(at: IndexSet(integersIn: rows.indices))
        } else {
            reload(from: oldRows)
        }
        listView.isEmpty = rows.isEmpty
        addButton.isEnabled = isEditable
        updateRemoveButton()
    }

    /// Shows other rows than before, without scrolling and with the same apps
    /// selected.
    private func reload(from oldRows: [ProtectedAppRow]) {
        let oldSelection = tableView.selectedRowIndexes.filter { oldRows.indices.contains($0) }
        let selectedIdentifiers = Set(oldSelection.map { oldRows[$0].id })
        tableView.reloadData()
        // The table is as high as it has to be right after this.
        tableView.noteNumberOfRowsChanged()
        // When somebody else has removed them all, nothing is selected: the user has
        // not chosen any other.
        let selection = IndexSet(rows.indices.filter { selectedIdentifiers.contains(rows[$0].id) })
        tableView.selectRowIndexes(selection, byExtendingSelection: false)
    }

    private func updateRemoveButton() {
        removeButton.isEnabled = isEditable && !tableView.selectedRowIndexes.isEmpty
    }

    // MARK: - Actions

    @objc private func addApps() {
        guard let window = view.window else {
            return
        }
        var configuration = NSOpenPanel.Configuration.application()
        configuration.allowsMultipleSelection = true
        configuration.prompt = "Add"
        configuration.message = "Choose the apps that no command may end."
        let panel = configuration.makePanel()
        Task {
            if await panel.beginSheetModal(for: window) == .OK {
                add(panel.urls)
            }
        }
    }

    private func add(_ urls: [URL]) {
        // The extension can have gone away while the panel was open.
        guard settingsModel.isEditable else {
            Task {
                await RequestPresenter.show(
                    title: "Nothing was added", explanation: "The settings cannot be changed right now.", for: view.window
                )
            }
            return
        }
        let knownIdentifiers = Set(rows.map(\.id))
        let otherURLs = settingsModel.addProtectedApps(at: urls)
        refresh()
        let addedRows = IndexSet(rows.indices.filter { !knownIdentifiers.contains(rows[$0].id) })
        if let firstRow = addedRows.first {
            tableView.selectRowIndexes(addedRows, byExtendingSelection: false)
            tableView.scrollRowToVisible(firstRow)
        }
        if !otherURLs.isEmpty {
            Task { await tellAboutOtherFiles(otherURLs) }
        }
    }

    private func tellAboutOtherFiles(_ urls: [URL]) async {
        // Whoever makes a file chooses its name.
        var names = urls.map { "“\(LoggedEvent.showingControlCharacters(in: $0.lastPathComponent))”" }
        if names.count > 5 {
            names = Array(names.prefix(4)) + ["and \(names.count - 4) more"]
        }
        await RequestPresenter.show(
            title: "Only apps can be protected", explanation: "Not added: \(names.joined(separator: ", ")).", for: view.window
        )
    }

    /// Removes what is selected, and selects the app that takes its place.
    @objc func removeSelectedApps() {
        // The Delete key comes here too.
        guard removeButton.isEnabled else {
            return
        }
        let selectedRows = tableView.selectedRowIndexes.filter { rows.indices.contains($0) }
        settingsModel.removeProtectedApps(selectedRows.map { rows[$0].app })
        refresh()
        if let firstRow = selectedRows.first, !rows.isEmpty {
            tableView.selectRowIndexes([min(firstRow, rows.count - 1)], byExtendingSelection: false)
        }
    }

    // MARK: - The table

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cellView = tableView.box.makeView(ofClass: ProtectedAppCellView.self)
        let app = rows[row].app
        cellView.show(rows[row], isEditable: isEditable) { [unowned self] scope in
            settingsModel.setScope(scope, of: app)
            refresh()
        }
        return cellView
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        rows[row].name
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateRemoveButton()
    }
}

// MARK: - The list

/// The table with a surface of its own, always three rows high. Takes what is
/// dragged from the Finder.
///
/// The table does not do that itself: a text covers it while it is empty.
private final class ProtectedAppListView: LayerBackedView {
    private static let rowHeight: CGFloat = 34
    private static let visibleRowCount: CGFloat = 3
    private static let borderWidth: CGFloat = 1

    let (scrollView, tableView): (NSScrollView, ProtectedAppTableView) = NSTableView.scrollableSingleColumnTableView()

    /// Returns how many of some files are apps that can be added now.
    var appCount: ([URL]) -> Int = { _ in 0 }
    var takeApps: ([URL]) -> Void = { _ in }

    /// Whether to say what to do instead of showing nothing.
    var isEmpty = false {
        didSet {
            if isEmpty != oldValue {
                updatePlaceholder()
            }
        }
    }

    private var dropOperation: NSDragOperation = [] {
        didSet { updateBorder() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        backgroundColor = .controlBackgroundColor
        cornerRadius = 8
        cornerCurve = .continuous
        clipsToBounds = true
        borderPositions = .all
        updateBorder()

        tableView.style = .fullWidth
        tableView.rowHeight = Self.rowHeight
        tableView.allowsMultipleSelection = true
        tableView.setAccessibilityLabel("Protected Apps")
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        // On a small screen the whole window scrolls too.
        scrollView.forwardsScrollEventsAtEdges = true
        addSubview(scrollView)
        scrollView.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(Self.borderWidth)
            make.height.equalTo(Self.visibleRowCount * Self.rowHeight)
        }
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        // The column begins with a width of its own.
        tableView.sizeLastColumnToFit()
    }

    private func updatePlaceholder() {
        guard isEmpty else {
            scrollView.contentUnavailableConfiguration = nil
            return
        }
        var configuration = NSContentUnavailableConfiguration.empty()
        configuration.text = "No Protected Apps"
        configuration.secondaryText = "Add one, or drag it here from Finder."
        // The usual ones are made for a whole window.
        configuration.textProperties.font = .preferredFont(forTextStyle: .headline)
        configuration.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        scrollView.contentUnavailableConfiguration = configuration
    }

    private func updateBorder() {
        borderColor = dropOperation.isEmpty ? .separatorColor : .controlAccentColor
        borderWidth = dropOperation.isEmpty ? Self.borderWidth : 3
    }

    // MARK: - Dragging

    private static func urls(in draggingInfo: any NSDraggingInfo) -> [URL] {
        draggingInfo.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let validItemCount = appCount(Self.urls(in: sender))
        dropOperation = validItemCount > 0 ? sender.draggingSourceOperationMask.intersection(.copy) : []
        if !dropOperation.isEmpty {
            sender.numberOfValidItemsForDrop = validItemCount
        }
        return dropOperation
    }

    /// Does not look at the files again each time the pointer moves.
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropOperation = []
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropOperation = []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = Self.urls(in: sender)
        // By now the settings can be waiting for the password.
        guard appCount(urls) > 0 else {
            return false
        }
        takeApps(urls)
        return true
    }
}

/// A table that lets the Delete key remove what is selected.
private final class ProtectedAppTableView: TableView, @unchecked Sendable {
    var deleteSelection: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        let isDeleteKey = event.specialKey.map { [.delete, .backspace, .deleteForward].contains($0) } ?? false
        if isDeleteKey, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
            deleteSelection()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - A row

/// An app in the list: its icon, its name, why it is not protected if it is not, and
/// which of its processes are.
final class ProtectedAppCellView: NSTableCellView {
    private static let scopes: [ProtectedApp.Scope] = [.mainProcess, .allProcesses]

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let remarkLabel = NSTextField(labelWithString: "")
    private let scopePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var changeScope: (ProtectedApp.Scope) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        remarkLabel.font = .preferredFont(forTextStyle: .subheadline)
        remarkLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        // What to do about it comes after the path, which can be long.
        remarkLabel.lineBreakMode = .byTruncatingMiddle
        for label in [nameLabel, remarkLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        scopePopUp.addItems(withTitles: Self.scopes.map { scope in
            switch scope {
            case .mainProcess: "Main process"
            case .allProcesses: "All processes"
            }
        })
        scopePopUp.target = self
        scopePopUp.action = #selector(scopeWasChosen)
        scopePopUp.toolTip = """
        Main process: the app stays open, but what it has started can be ended.
        All processes: everything inside of the app is protected, such as the compilers in Xcode.
        """
        scopePopUp.setContentCompressionResistancePriority(.required, for: .horizontal)
        scopePopUp.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        let labelView = VStackView(alignment: .leading, spacing: 0) {
            nameLabel.stackView.fill()
            remarkLabel.stackView.fill()
        }
        // Without a remark the name is in the middle.
        labelView.detachesHiddenViews = true
        let stackView = HStackView(distribution: .fill, spacing: 8) {
            iconView
            labelView.box.hugging(h: .defaultLow)
            scopePopUp
        }
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(4)
            make.centerY.equalToSuperview()
        }
        iconView.snp.makeConstraints { $0.size.equalTo(24) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// On the colour of a selected row, only white can be made out. AppKit sees to
    /// that for the texts.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColor() }
    }

    /// - Parameter changeScope: Is called when the user chooses other processes.
    func show(_ row: ProtectedAppRow, isEditable: Bool, changeScope: @escaping (ProtectedApp.Scope) -> Void) {
        self.changeScope = changeScope
        iconView.image = row.isGone
            ? NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: "Missing")
            : NSWorkspace.shared.icon(forFile: row.app.path.string)
        updateColor()
        nameLabel.stringValue = row.name
        remarkLabel.stringValue = row.remark ?? ""
        remarkLabel.toolTip = row.remark
        remarkLabel.isHidden = row.remark == nil
        toolTip = LoggedEvent.showingControlCharacters(in: row.app.path.string)
        scopePopUp.selectItem(at: Self.scopes.firstIndex(of: row.scope) ?? 0)
        scopePopUp.isEnabled = isEditable
        scopePopUp.setAccessibilityLabel("Protected processes of \(row.name)")
    }

    /// Only the symbol takes on a colour, the icon of an app has its own.
    private func updateColor() {
        iconView.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    @objc private func scopeWasChosen() {
        if Self.scopes.indices.contains(scopePopUp.indexOfSelectedItem) {
            changeScope(Self.scopes[scopePopUp.indexOfSelectedItem])
        }
    }
}
