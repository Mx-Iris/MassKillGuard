import AppKit
import MassKillGuardApp

/// What the guard does at the moment, in a few words, and what the user can do
/// about it.
final class GuardStatusView: NSView {
    private let guardModel: GuardModel
    private let windowModel: MainWindowModel
    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let remarkLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var resumeButton = Button(title: "Resume", target: self, action: #selector(resume))
    private lazy var setupButton = Button(title: "Set Up…", target: self, action: #selector(showSetup))

    init(guardModel: GuardModel, windowModel: MainWindowModel) {
        self.guardModel = guardModel
        self.windowModel = windowModel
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
        let stackView = HStackView(distribution: .fill, spacing: 10) {
            imageView
            VStackView(alignment: .leading, spacing: 2) {
                titleLabel
                remarkLabel
            }.box.hugging(h: .defaultLow)
            resumeButton
            setupButton
        }
        // Hidden texts and buttons take no room.
        stackView.detachesHiddenViews = true
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.width.equalTo(26) }

        observe { [unowned self] in
            let state = guardModel.state
            imageView.image = state.image(description: guardModel.summary)
            imageView.contentTintColor = state.color
            titleLabel.stringValue = guardModel.summary
            remarkLabel.stringValue = guardModel.remarks.joined(separator: "\n")
            remarkLabel.isHidden = guardModel.remarks.isEmpty
            resumeButton.isHidden = if case .paused = state { false } else { true }
            setupButton.isHidden = state != .notRunning
            toolTip = [Self.explanation(of: state), guardModel.origin].compactMap(\.self).joined(separator: "\n")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func explanation(of state: GuardModel.State?) -> String? {
        switch state {
        case .protecting: "Commands and signals that would end too many programs are stopped."
        case .observing: "pkill and killall are stopped when they would end too many programs. Other signals are only recorded."
        case .paused: "Until then nothing is stopped, only recorded."
        case .notRunning: "Nothing is stopped, and nothing is recorded."
        case nil: nil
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

    @objc private func showSetup() {
        windowModel.showSetup()
    }
}
