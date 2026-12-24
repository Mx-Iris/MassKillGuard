import AppKit
import MassKillGuardApp

/// Something that the user has to know before the settings, with a button that
/// helps if anything does.
final class SettingsNoticeView: NSView {
    private static let imageWidth: CGFloat = 26
    private static let spacing: CGFloat = 12

    private let width: CGFloat
    private let imageView = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private lazy var button = Button(title: "", target: self, action: #selector(performAction))
    private var action: (() -> Void)?

    /// - Parameter width: How wide the view is going to be.
    init(width: CGFloat) {
        self.width = width
        super.init(frame: .zero)
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        button.borderShape = .capsule
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: Self.spacing) {
            imageView
            label
            button
        }
        // A hidden button takes no room.
        stackView.detachesHiddenViews = true
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.width.equalTo(Self.imageWidth) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// - Parameters:
    ///   - isWarning: Whether something is wrong, and not only different.
    ///   - buttonTitle: `nil` when no button helps.
    func show(_ text: String, isWarning: Bool, buttonTitle: String? = nil, action: (() -> Void)? = nil) {
        imageView.image = NSImage(
            systemSymbolName: isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill",
            accessibilityDescription: isWarning ? "Problem" : "Note"
        )
        imageView.contentTintColor = isWarning ? .systemOrange : .controlAccentColor
        label.stringValue = text
        button.title = buttonTitle ?? ""
        button.isHidden = buttonTitle == nil
        self.action = action
        let buttonWidth = buttonTitle == nil ? 0 : button.fittingSize.width + Self.spacing
        // With this the text knows from the start how many lines it needs.
        label.preferredMaxLayoutWidth = width - Self.imageWidth - Self.spacing - buttonWidth
    }

    @objc private func performAction() {
        action?()
    }
}
