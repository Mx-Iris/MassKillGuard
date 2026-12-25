import AppKit
import MassKillGuardApp

/// What the guard does at the moment, in a few words, and what the user can do
/// about it.
final class GuardStatusView: NSView {
    private let guardModel: GuardModel
    private let windowModel: MainWindowModel
    private let requestPresenter: RequestPresenter
    private let requestMenu: RequestMenu
    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let remarkLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var resumeButton = Button(title: "Resume", target: self, action: #selector(resume))
    private lazy var setupButton = Button(title: "Set Up…", target: self, action: #selector(showSetup))
    private lazy var requestButton = Button(
        image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Allow or pause") ?? NSImage(),
        target: self, action: #selector(showRequests)
    )

    init(guardModel: GuardModel, windowModel: MainWindowModel, requestPresenter: RequestPresenter) {
        self.guardModel = guardModel
        self.windowModel = windowModel
        self.requestPresenter = requestPresenter
        requestMenu = RequestMenu(guardModel: guardModel, presenter: requestPresenter)
        super.init(frame: .zero)
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remarkLabel.textColor = .secondaryLabelColor
        remarkLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [resumeButton, setupButton] {
            button.controlSize = .large
            button.borderShape = .capsule
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        }
        requestButton.controlSize = .large
        requestButton.borderShape = .circle
        requestButton.toolTip = "Allow the next mass kill or pause the guard"
        requestButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        requestButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: 10) {
            imageView
            VStackView(alignment: .leading, spacing: 2) {
                titleLabel
                remarkLabel
            }.box.hugging(h: .defaultLow)
            resumeButton
            setupButton
            requestButton
        }
        // Hidden texts and buttons take no room.
        stackView.detachesHiddenViews = true
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.width.equalTo(26) }

        observe { [unowned self] in
            let state = guardModel.state
            let isNextKillAllowed = guardModel.nextKillAllowedUntil != nil
            imageView.image = state.image(isNextKillAllowed: isNextKillAllowed, description: guardModel.summary)
            imageView.contentTintColor = state.color(isNextKillAllowed: isNextKillAllowed)
            titleLabel.stringValue = guardModel.summary
            remarkLabel.stringValue = guardModel.remarks.joined(separator: "\n")
            remarkLabel.isHidden = guardModel.remarks.isEmpty
            resumeButton.isHidden = if case .paused = state { false } else { true }
            setupButton.isHidden = state != .notRunning
            requestButton.isHidden = !requestMenu.isAvailable
            toolTip = [Self.explanation(of: state), guardModel.origin].compactMap(\.self).joined(separator: "\n")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func explanation(of state: GuardModel.State?) -> String? {
        switch state {
        case .protecting: "Commands and signals that would end too many programs or a protected one are stopped."
        case .observing:
            "pkill and killall are stopped when they would end too many programs or a protected one. "
                + "Other signals are only recorded, unless they would end a protected program: those are stopped too."
        case .paused: "Until then nothing is stopped, only recorded."
        case .notRunning: "Nothing is stopped, and nothing is recorded."
        case nil: nil
        }
    }

    @objc private func resume() {
        requestPresenter.resume()
    }

    @objc private func showRequests() {
        requestMenu.popUp(below: requestButton)
    }

    @objc private func showSetup() {
        windowModel.showSetup()
    }
}
