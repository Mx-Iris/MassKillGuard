import AppKit
import MassKillGuardApp

/// An event in the list: how it ended, the command, how much it aimed at, and when.
final class EventCellView: NSTableCellView {
    private let outcomeImageView = NSImageView()
    private let commandLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private var outcomeColor = NSColor.secondaryLabelColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        commandLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        for label in [summaryLabel, timeLabel] {
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.textColor = .secondaryLabelColor
        }
        for label in [commandLabel, summaryLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let stackView = HStackView(distribution: .fill, spacing: 8) {
            outcomeImageView
            VStackView(alignment: .leading, spacing: 2) {
                commandLabel.stackView.fill()
                HStackView(distribution: .fill, spacing: 8) {
                    summaryLabel
                    timeLabel
                }.stackView.fill()
            }.box.hugging(h: .defaultLow)
        }
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(4)
            make.centerY.equalToSuperview()
        }
        outcomeImageView.snp.makeConstraints { $0.width.equalTo(20) }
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

    func show(_ event: LoggedEvent, time: String) {
        outcomeImageView.image = event.outcome.image
        outcomeColor = event.outcome.color
        updateColor()
        commandLabel.stringValue = event.shortCommand
        summaryLabel.stringValue = event.summary
        timeLabel.stringValue = time
        toolTip = event.explanation
    }

    private func updateColor() {
        outcomeImageView.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : outcomeColor
    }
}
