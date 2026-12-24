import AppKit
import MassKillGuardApp

/// What the guard does and what happened last, while the extension runs.
final class StatusViewController: XiblessViewController<NSView> {
    private let guardModel: GuardModel
    private let setupModel: SetupModel
    private let headerView = PageHeaderView()
    private lazy var resumeButton = Button(title: "Resume", target: self, action: #selector(resume))
    private let emptyLabel = NSTextField(labelWithString: "Nothing was stopped yet")
    private let eventStackView = VStackView(alignment: .leading, spacing: 12) {}
    private let stepView: SetupStepView
    private lazy var stepCardView = CardView(stepView)
    private let originLabel = NSTextField(labelWithString: "")

    /// - Parameter perform: Does what the button of a step says.
    init(guardModel: GuardModel, setupModel: SetupModel, perform: @escaping (SetupModel.Step.Action) -> Void) {
        self.guardModel = guardModel
        self.setupModel = setupModel
        stepView = SetupStepView(perform: perform)
        super.init(viewGenerator: NSView(frame: NSRect(origin: .zero, size: MainWindowController.contentSize)))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        resumeButton.controlSize = .large
        resumeButton.borderShape = .capsule
        resumeButton.keyEquivalent = "\r"
        emptyLabel.textColor = .secondaryLabelColor
        originLabel.textColor = .secondaryLabelColor
        originLabel.font = .preferredFont(forTextStyle: .subheadline)
        originLabel.isSelectable = true

        let stackView = VStackView(spacing: 20) {
            headerView.stackView.fill()
            resumeButton
            CardView(eventStackView).stackView.fill()
            stepCardView.stackView.fill()
        }
        stackView.detachesHiddenViews = true
        contentView.addSubview(stackView)
        contentView.addSubview(originLabel)
        stackView.snp.makeConstraints { make in
            make.top.equalTo(contentView.safeAreaLayoutGuide).offset(16)
            make.leading.trailing.equalToSuperview().inset(28)
        }
        originLabel.snp.makeConstraints { make in
            make.top.greaterThanOrEqualTo(stackView.snp.bottom).offset(12)
            make.centerX.equalToSuperview()
            make.bottom.equalToSuperview().inset(16)
        }

        observe { [unowned self] in
            let state = guardModel.state
            headerView.imageView.image = state.image(description: guardModel.summary)
            headerView.imageView.contentTintColor = state.color
            headerView.titleLabel.stringValue = guardModel.summary
            headerView.subtitleLabel.stringValue = [Self.explanation(of: state), guardModel.settingsProblem]
                .compactMap(\.self).joined(separator: "\n")
            resumeButton.isHidden = if case .paused = state { false } else { true }
            originLabel.stringValue = guardModel.origin ?? ""
        }
        observe { [unowned self] in
            let rows = guardModel.recentEvents.map { EventRowView($0, time: guardModel.time(of: $0)) }
            eventStackView.setViews(rows.isEmpty ? [emptyLabel] : rows, in: .leading)
            for row in rows {
                row.snp.makeConstraints { $0.width.equalToSuperview() }
            }
        }
        observe { [unowned self] in
            stepView.step = setupModel.remainingStep
            stepCardView.isHidden = setupModel.remainingStep == nil
        }
    }

    private static func explanation(of state: GuardModel.State?) -> String {
        switch state {
        case .protecting: "Commands and signals that would end too many programs are stopped."
        case .observing: "pkill and killall are stopped when they would end too many programs. Other signals are only recorded."
        case .paused: "Until then nothing is stopped, only recorded."
        case .notRunning, nil: ""
        }
    }

    @objc private func resume() {
        Task {
            do {
                try await guardModel.resumeGuard()
            } catch {
                presentError(error)
            }
        }
    }
}

/// One event in a line: how it ended, the command, how much it aimed at, and when.
private final class EventRowView: NSView {
    init(_ event: LoggedEvent, time: String) {
        super.init(frame: .zero)
        let imageView = NSImageView()
        imageView.image = event.outcome.image
        imageView.contentTintColor = event.outcome.color
        let commandLabel = NSTextField(labelWithString: event.shortCommand)
        commandLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        commandLabel.lineBreakMode = .byTruncatingTail
        commandLabel.toolTip = event.explanation
        commandLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let summaryLabel = NSTextField(labelWithString: event.summary)
        summaryLabel.font = .preferredFont(forTextStyle: .subheadline)
        let timeLabel = NSTextField(labelWithString: time)
        for label in [summaryLabel, timeLabel] {
            label.textColor = .secondaryLabelColor
        }
        timeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: 10) {
            imageView
            VStackView(alignment: .leading, spacing: 1) {
                commandLabel
                summaryLabel
            }.box.hugging(h: .defaultLow)
            timeLabel
        }
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.width.equalTo(20) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
