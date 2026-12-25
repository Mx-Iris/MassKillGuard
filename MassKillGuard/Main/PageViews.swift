import AppKit
import MassKillGuardApp

/// The top of a page: a picture, a title and a few words about it.
final class PageHeaderView: NSView {
    let imageView = NSImageView()
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .title2).withWeight(.semibold)
        subtitleLabel.textColor = .secondaryLabelColor
        for label in [titleLabel, subtitleLabel] {
            label.alignment = .center
            label.isSelectable = false
        }
        imageView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 48, weight: .medium)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        let stackView = VStackView(spacing: 6) {
            imageView.stackView.customSpacing(12)
            titleLabel.stackView.fill()
            subtitleLabel.stackView.fill()
        }
        addSubview(stackView)
        stackView.snp.makeConstraints { $0.edges.equalToSuperview() }
        imageView.snp.makeConstraints { $0.size.equalTo(64) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Things that belong together, on a surface of their own.
final class CardView: LayerBackedView {
    /// How far the content is from the edges.
    static let inset: CGFloat = 16

    /// - Parameter content: Decides how high the card is.
    init(_ content: NSView, inset: CGFloat = CardView.inset) {
        super.init(frame: .zero)
        backgroundColor = .quaternarySystemFill
        cornerRadius = 14
        cornerCurve = .continuous
        addSubview(content)
        content.snp.makeConstraints { $0.edges.equalToSuperview().inset(inset) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

extension NSFont {
    fileprivate func withWeight(_ weight: NSFont.Weight) -> NSFont {
        .systemFont(ofSize: pointSize, weight: weight)
    }
}
