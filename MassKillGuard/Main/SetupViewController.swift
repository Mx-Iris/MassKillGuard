import AppKit
import MassKillGuardApp

/// Leads through everything that is needed until the extension runs.
final class SetupViewController: XiblessViewController<NSView> {
    private let setupModel: SetupModel
    private let perform: (SetupModel.Step.Action) -> Void
    private let headerView = PageHeaderView()
    private lazy var stepViews = setupModel.steps.map { _ in SetupStepView(perform: perform) }

    /// - Parameter perform: Does what the button of a step says.
    init(setupModel: SetupModel, perform: @escaping (SetupModel.Step.Action) -> Void) {
        self.setupModel = setupModel
        self.perform = perform
        super.init(viewGenerator: NSView(frame: NSRect(origin: .zero, size: MainWindowController.contentSize)))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        headerView.imageView.image = NSApp.applicationIconImage
        headerView.titleLabel.stringValue = "MassKillGuard is not protecting this Mac"
        headerView.subtitleLabel.stringValue =
            "Its extension stops commands that would end a large part of what is running. macOS wants you to allow that once."
        let stackView = VStackView(spacing: 24) {
            headerView.stackView.fill()
            CardView(VStackView(alignment: .leading, spacing: 20) {
                for stepView in stepViews {
                    stepView.stackView.fill()
                }
            }).stackView.fill()
        }
        contentView.addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.top.equalTo(contentView.safeAreaLayoutGuide).offset(16)
            make.leading.trailing.equalToSuperview().inset(28)
            make.bottom.lessThanOrEqualToSuperview().inset(28)
        }
        observe { [unowned self] in
            for (stepView, step) in zip(stepViews, setupModel.steps) {
                stepView.step = step
            }
        }
    }
}
