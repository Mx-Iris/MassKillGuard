import AppKit
import MassKillGuardApp

/// One thing to do: how far it is, what it is, and a button that helps.
final class SetupStepView: NSView {
    /// `nil` before there is anything to show.
    var step: SetupModel.Step? {
        didSet {
            if step != oldValue {
                update()
            }
        }
    }

    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let explanationLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var button = Button(title: "", target: self, action: #selector(performAction))
    private let perform: (SetupModel.Step.Action) -> Void

    /// - Parameter perform: Does what the button says.
    init(perform: @escaping (SetupModel.Step.Action) -> Void) {
        self.perform = perform
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        explanationLabel.textColor = .secondaryLabelColor
        explanationLabel.isSelectable = false
        explanationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        button.controlSize = .large
        button.borderShape = .capsule
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: 12) {
            imageView
            VStackView(alignment: .leading, spacing: 2) {
                titleLabel
                explanationLabel
            }.box.hugging(h: .defaultLow)
            button
        }
        // Hidden texts and buttons take no room.
        stackView.detachesHiddenViews = true
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.width.equalTo(26) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func update() {
        guard let step else {
            return
        }
        let (symbolName, description, color): (String, String, NSColor) = switch step.progress {
        case .done: ("checkmark.circle.fill", "Done", .systemGreen)
        case .underway: ("circle.dotted", "Underway", .controlAccentColor)
        case .pending: ("circle", "To do", .tertiaryLabelColor)
        case .failed: ("exclamationmark.triangle.fill", "Problem", .systemOrange)
        }
        imageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        imageView.contentTintColor = color
        titleLabel.stringValue = step.title
        titleLabel.textColor = step.progress == .pending && step.action == nil ? .secondaryLabelColor : .labelColor
        explanationLabel.stringValue = step.explanation ?? ""
        explanationLabel.isHidden = step.explanation == nil
        button.title = step.action?.title ?? ""
        button.isHidden = step.action == nil
        // Return does what comes next, and notifications can wait.
        button.keyEquivalent = step.action != nil && step.kind != .notifications ? "\r" : ""
    }

    @objc private func performAction() {
        if let action = step?.action {
            perform(action)
        }
    }
}
