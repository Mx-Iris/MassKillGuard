import AppKit
import MassKillGuardApp

/// Leads through everything that is needed until the extension runs.
final class SetupViewController: XiblessViewController<NSView> {
    /// Wider texts would be hard to read.
    private static let contentWidth: CGFloat = 484

    private let setupModel: SetupModel
    private let eventListModel: EventListModel
    private let windowModel: MainWindowModel
    private let perform: (SetupModel.Step.Action) -> Void
    private let headerView = PageHeaderView()
    private lazy var eventsButton = Button(title: "Show Recorded Events", target: self, action: #selector(showEvents))
    private lazy var stepViews = setupModel.steps.map { _ in SetupStepView(perform: perform) }

    /// - Parameter perform: Does what the button of a step says.
    init(
        setupModel: SetupModel, eventListModel: EventListModel, windowModel: MainWindowModel,
        perform: @escaping (SetupModel.Step.Action) -> Void
    ) {
        self.setupModel = setupModel
        self.eventListModel = eventListModel
        self.windowModel = windowModel
        self.perform = perform
        super.init(viewGenerator: NSView(frame: NSRect(origin: .zero, size: MainWindowController.contentSize)))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        headerView.imageView.image = NSApp.applicationIconImage
        headerView.titleLabel.stringValue = "MassKillGuard is not protecting this Mac"
        headerView.subtitleLabel.stringValue =
            "Its extension stops commands that would end a large part of what is running. macOS wants you to allow that once."
        eventsButton.controlSize = .large
        eventsButton.borderShape = .capsule
        let stackView = VStackView(spacing: 24) {
            headerView.stackView.fill()
            CardView(VStackView(alignment: .leading, spacing: 20) {
                for stepView in stepViews {
                    stepView.stackView.fill()
                }
            }).stackView.fill()
            eventsButton
        }
        stackView.detachesHiddenViews = true
        contentView.addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.top.equalTo(contentView.safeAreaLayoutGuide).offset(16)
            make.centerX.equalToSuperview()
            make.width.equalTo(Self.contentWidth)
            make.bottom.lessThanOrEqualToSuperview().inset(28)
        }
        observe { [unowned self] in
            for (stepView, step) in zip(stepViews, setupModel.steps) {
                stepView.step = step
            }
        }
        observe { [unowned self] in
            eventsButton.isHidden = !eventListModel.hasEvents
        }
    }

    @objc private func showEvents() {
        windowModel.showEvents()
    }
}
