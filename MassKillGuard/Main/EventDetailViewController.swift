import AppKit
import MassKillGuardApp

/// Everything about the selected event: the whole command, why it was too much,
/// whom it aimed at, and where it came from.
final class EventDetailViewController: NSScrollViewController<NSView> {
    private let eventListModel: EventListModel
    private let contentView = NSView()
    private let outcomeImageView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let commandLabel = NSTextField(wrappingLabelWithString: "")
    private let explanationLabel = NSTextField(wrappingLabelWithString: "")
    private let programsTitleLabel = NSTextField(labelWithString: "Programs")
    private let programsTableView = SelfSizingTableView()
    private let programsScrollView = SelfSizingScrollView()
    private lazy var programsCardView = CardView(programsScrollView)
    private let sourceView = NSView()
    private var programs: [EventDetails.Program] = []
    private var shownEntry: EventStore.Entry?

    init(eventListModel: EventListModel) {
        self.eventListModel = eventListModel
        contentView.translatesAutoresizingMaskIntoConstraints = false
        super.init(documentView: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleLabel.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold)
        commandLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        programsTitleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        outcomeImageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        for label in [titleLabel, commandLabel, explanationLabel] {
            // Long words must not make the pane wider.
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        prepareProgramsTable()

        let stackView = VStackView(alignment: .leading, spacing: 16) {
            HStackView(distribution: .fill, spacing: 8) {
                outcomeImageView
                titleLabel
            }.stackView.fill()
            CardView(commandLabel).stackView.fill()
            explanationLabel.stackView.fill()
            programsTitleLabel.stackView.customSpacing(8)
            programsCardView.stackView.fill()
            sourceView.stackView.fill()
        }
        // Hidden views take no room.
        stackView.detachesHiddenViews = true
        contentView.addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(12)
            make.leading.trailing.equalToSuperview().inset(24)
            make.bottom.lessThanOrEqualToSuperview().inset(24)
        }
        outcomeImageView.snp.makeConstraints { $0.width.equalTo(24) }

        observe { [unowned self] in
            show(eventListModel.selectedEntry)
        }
        observe { [unowned self] in
            // An empty list says already that there is nothing.
            let isMissing = eventListModel.isWantedEventMissing
            guard eventListModel.selectedEntry == nil, isMissing || !eventListModel.entries.isEmpty else {
                contentUnavailableConfiguration = nil
                return
            }
            var configuration = NSContentUnavailableConfiguration.empty()
            configuration.text = isMissing ? "Not in the Log Any More" : "No Event Selected"
            if isMissing {
                configuration.secondaryText = "The guard only keeps the latest events, and the one you want to see is older."
            }
            contentUnavailableConfiguration = configuration
        }
    }

    private func prepareProgramsTable() {
        programsScrollView.documentView = programsTableView
        programsScrollView.hasVerticalScroller = false
        // It is as high as its rows, so the pane does the scrolling.
        programsScrollView.verticalScrollElasticity = .none
        programsScrollView.forwardsScrollEventsAtEdges = true
        // Otherwise the rows would move when the table gets below the toolbar.
        programsScrollView.automaticallyAdjustsContentInsets = false
        programsScrollView.setContentHuggingPriority(.required, for: .vertical)
        programsScrollView.setContentCompressionResistancePriority(.required, for: .vertical)
        programsTableView.style = .plain
        programsTableView.rowHeight = 38
        programsTableView.selectionHighlightStyle = .none
        programsTableView.refusesFirstResponder = true
        programsTableView.setAccessibilityLabel("Programs")
        programsTableView.dataSource = self
        programsTableView.delegate = self
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        programsTableView.sizeLastColumnToFit()
    }

    private func show(_ entry: EventStore.Entry?) {
        contentView.isHidden = entry == nil
        // This is also called when other events come. A text that somebody has
        // selected must stay selected then.
        guard let entry, entry != shownEntry else {
            return
        }
        shownEntry = entry
        let details = EventDetails(of: entry.event)
        outcomeImageView.image = details.outcome.image
        outcomeImageView.contentTintColor = details.outcome.color
        titleLabel.stringValue = details.title
        commandLabel.stringValue = details.command
        explanationLabel.stringValue = details.explanation
        programs = details.programs
        programsTableView.reloadData()
        programsTitleLabel.isHidden = programs.isEmpty
        programsCardView.isHidden = programs.isEmpty
        show(details.facts)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func show(_ facts: [EventDetails.Fact]) {
        let factLabels = facts.map { NSTextField(labelWithString: $0.title) }
        let gridView = NSGridView(views: zip(factLabels, facts).map { factLabel, fact in
            factLabel.textColor = .secondaryLabelColor
            let valueLabel = NSTextField(wrappingLabelWithString: fact.value)
            valueLabel.toolTip = fact.explanation
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return [factLabel, valueLabel]
        })
        gridView.rowSpacing = 8
        gridView.columnSpacing = 12
        gridView.rowAlignment = .firstBaseline
        gridView.column(at: 0).xPlacement = .trailing
        // The values have no width of their own, so the grid would give half of its
        // width to the short titles.
        gridView.column(at: 0).width = factLabels.map(\.fittingSize.width).max() ?? 0
        gridView.column(at: 1).xPlacement = .fill
        sourceView.subviews.forEach { $0.removeFromSuperview() }
        sourceView.addSubview(gridView)
        gridView.snp.makeConstraints { $0.edges.equalToSuperview() }
    }
}

extension EventDetailViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        programs.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cellView = tableView.box.makeView(ofClass: ProgramCellView.self)
        cellView.show(programs[row])
        return cellView
    }
}

/// A program that was aimed at, with the number of its processes.
private final class ProgramCellView: NSTableCellView {
    private let nameLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        pathLabel.font = .preferredFont(forTextStyle: .subheadline)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.lineBreakMode = .byTruncatingTail
        for label in [nameLabel, pathLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: 12) {
            VStackView(alignment: .leading, spacing: 1) {
                nameLabel.stackView.fill()
                pathLabel.stackView.fill()
            }.box.hugging(h: .defaultLow)
            countLabel
        }
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.centerY.equalToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ program: EventDetails.Program) {
        nameLabel.stringValue = program.name
        pathLabel.stringValue = program.path
        countLabel.stringValue = program.processCount.formatted()
        toolTip = program.path
        countLabel.setAccessibilityLabel("\(program.processCount) process\(program.processCount == 1 ? "" : "es")")
    }
}
