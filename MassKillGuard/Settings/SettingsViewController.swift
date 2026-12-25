import AppKit
import MassKillGuardApp
import os

/// The settings of the guard, which need the password, and below them what only
/// concerns the app and works at once.
///
/// When the screen is too low for everything, the settings scroll. What applies them
/// stays in sight, and so does what is below that.
@Loggable(subsystem: "local.mass-kill-guard")
final class SettingsViewController: XiblessViewController<NSView> {
    /// What the buttons do that has nothing to do with the settings themselves.
    struct Actions {
        /// Shows how to set the guard up.
        var showSetup: () -> Void
        /// Shows where the file with the settings is.
        var showFile: () -> Void
        var setOpensAtLogin: (Bool) -> Void
        var openLoginItemSettings: () -> Void
        var removeExtension: () -> Void
    }

    private static let contentWidth: CGFloat = 500
    /// How far everything is from the edges of the window.
    private static let margin: CGFloat = 20
    /// The space between the settings and what is below them. The first part of it
    /// scrolls along.
    private static let footerSpacing: (scrolling: CGFloat, fixed: CGFloat) = (6, 8)
    private static let cardContentWidth = contentWidth - 2 * CardView.inset
    private static let signalModes: [GuardConfiguration.SignalMode] = [.observe, .enforce]

    @UIBindable private var settingsModel: SettingsModel
    private let actions: Actions
    private let screen: @MainActor (NSWindow) -> SettingsWindowPlacement.Screen?
    /// The screen that the window was made to fit last.
    private var fittedScreen: SettingsWindowPlacement.Screen?
    private var isFittingWindow = false

    private let noticeView = SettingsNoticeView(width: SettingsViewController.cardContentWidth)
    private lazy var noticeCardView = CardView(noticeView)
    private lazy var signalModePopUp = NSPopUpButton(
        selection: $settingsModel.signalMode, options: Self.signalModes, title: { mode in
            switch mode {
            case .observe: "Only record"
            case .enforce: "Stop"
            }
        }
    )
    private lazy var programLimitField = makeTextField(for: .programLimit, label: "Number of programs")
    private lazy var sessionLimitField = makeTextField(for: .agentSessionLimit, label: "Number of agent sessions")
    private lazy var windowField = makeTextField(for: .windowSeconds, label: "Seconds in which signals count together")
    private lazy var agentNamesField = makeTextField(for: .agentProgramNames, label: "Agents")
    private lazy var commandsField = makeTextField(for: .protectedCommands, label: "Commands that never end")
    /// What is wrong with a field, in a row of its own below it.
    private var problemRows: [SettingsModel.Field: (row: NSGridRow, label: NSTextField)] = [:]

    private lazy var settingsCardView = CardView(makeSettingsView())
    private(set) lazy var protectedAppsViewController = ProtectedAppsViewController(
        settingsModel: settingsModel, width: Self.cardContentWidth
    )
    private lazy var protectedAppsCardView = CardView(protectedAppsViewController.view)
    private let progressIndicator = NSProgressIndicator()
    private let passwordLabel = NSTextField(labelWithString: "")
    private lazy var revertButton = Button(title: "Revert", target: self, action: #selector(revert))
    private(set) lazy var applyButton = Button(title: "Apply…", target: self, action: #selector(apply))
    private lazy var applyView = HStackView(distribution: .fill, spacing: 8) {
        progressIndicator
        passwordLabel
        revertButton
        applyButton
    }

    private lazy var launchAtLoginBox = Button(checkboxWithTitle: "Open at login", target: self, action: #selector(changeLoginItem))
    private let loginItemLabel = NSTextField(labelWithString: "It is turned off in System Settings.")
    private lazy var loginItemButton = Button(title: "Open System Settings", target: self, action: #selector(openLoginItemSettings))
    private lazy var removeButton = Button(title: "Remove Extension…", target: self, action: #selector(removeExtension))

    /// What scrolls when there is not enough room.
    private lazy var settingsStackView = VStackView(alignment: .leading, spacing: 14) {
        noticeCardView.stackView.fill()
        settingsCardView.stackView.fill()
        protectedAppsCardView.stackView.fill()
    }
    private lazy var footerStackView = VStackView(alignment: .leading, spacing: 24) {
        applyView.stackView.fill()
        CardView(makeAppView()).stackView.fill()
    }
    private let scrollViewController = NSScrollViewController<NSView>(documentView: nil)
    /// Shows where the settings are cut off.
    private let separatorView = NSBox()

    /// What was logged last.
    private var loggedContents: String?

    /// - Parameter screen: Returns the screen that a window has to fit, or `nil` when
    ///   nothing limits it.
    init(
        settingsModel: SettingsModel, actions: Actions, screen: @escaping @MainActor (NSWindow) -> SettingsWindowPlacement.Screen?
    ) {
        self.settingsModel = settingsModel
        self.actions = actions
        self.screen = screen
        super.init(viewGenerator: NSView())
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        passwordLabel.textColor = .secondaryLabelColor
        passwordLabel.lineBreakMode = .byTruncatingTail
        passwordLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        passwordLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [revertButton, applyButton, loginItemButton, removeButton] {
            button.controlSize = .large
            button.borderShape = .capsule
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        }
        applyButton.keyEquivalent = "\r"
        applyView.detachesHiddenViews = true

        addChild(protectedAppsViewController)
        layoutViews()

        observeSettings()
        observe { [unowned self] in showLoginItem() }
        observe { [unowned self] in
            removeButton.isEnabled = settingsModel.canRemoveExtension
            removeButton.title = settingsModel.isRemovingExtension ? "Removing…" : "Remove Extension…"
        }
        // The window can move to a lower screen, and the Dock can get larger.
        for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(screenHasChanged), name: name, object: nil)
        }
        // The system only tells when most of the window is on another screen. By then
        // its title bar may not be there yet.
        NotificationCenter.default.addObserver(self, selector: #selector(windowHasMoved), name: NSWindow.didMoveNotification, object: nil)
    }

    private func layoutViews() {
        // Hidden views take no room.
        settingsStackView.detachesHiddenViews = true
        footerStackView.detachesHiddenViews = true

        let documentView = NSView()
        // Otherwise the controller would leave its size alone.
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(settingsStackView)
        settingsStackView.snp.makeConstraints { make in
            make.top.leading.equalToSuperview().inset(Self.margin)
            make.width.equalTo(Self.contentWidth)
            // Not up to the margin: a scroller that is always there takes some of it.
            make.trailing.lessThanOrEqualToSuperview()
            make.bottom.lessThanOrEqualToSuperview().inset(Self.footerSpacing.scrolling)
            // Too weak to stretch anything.
            make.bottom.equalToSuperview().inset(Self.footerSpacing.scrolling).priority(1)
        }
        scrollViewController.documentView = documentView
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        separatorView.boxType = .separator

        addChild(scrollViewController)
        contentView.addSubview(scrollViewController.view)
        contentView.addSubview(footerStackView)
        contentView.addSubview(separatorView)
        scrollViewController.view.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.width.equalTo(Self.contentWidth + 2 * Self.margin)
        }
        footerStackView.snp.makeConstraints { make in
            make.top.equalTo(scrollViewController.view.snp.bottom).offset(Self.footerSpacing.fixed)
            make.leading.bottom.equalToSuperview().inset(Self.margin)
            make.width.equalTo(Self.contentWidth)
        }
        separatorView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.bottom.equalTo(scrollViewController.view)
            make.height.equalTo(1)
        }
    }

    var scrollView: NSScrollView {
        scrollViewController.scrollView
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        fitWindow()
    }

    /// The size in which everything shows at once.
    var fullSize: NSSize {
        // A scroll view does not say how large its content is.
        let settingsHeight = Self.margin + settingsStackView.fittingSize.height + Self.footerSpacing.scrolling
        let footerHeight = Self.footerSpacing.fixed + footerStackView.fittingSize.height + Self.margin
        return NSSize(width: Self.contentWidth + 2 * Self.margin, height: (settingsHeight + footerHeight).rounded(.up))
    }

    /// The size for what the view shows now, as far as a window has room for it.
    func fittingSize(in window: NSWindow) -> NSSize {
        let fullSize = self.fullSize
        let fullHeight = window.frameRect(forContentRect: NSRect(origin: .zero, size: fullSize)).height
        let height = SettingsWindowPlacement(windowFrame: window.frame, screen: screen(window)).frame(forFullHeight: fullHeight).height
        return NSSize(width: fullSize.width, height: fullSize.height - (fullHeight - height))
    }

    /// Makes the window as large as what it shows now. Its constraints alone would
    /// leave it as it is.
    func fitWindow() {
        // The window tells that it has moved, or is on another screen, while this
        // changes it.
        guard let window = view.window, !isFittingWindow else {
            return
        }
        isFittingWindow = true
        defer { isFittingWindow = false }
        let screen = self.screen(window)
        fittedScreen = screen
        let size = fittingSize(in: window)
        let isScrolling = size.height < fullSize.height
        separatorView.isHidden = !isScrolling
        // It would bounce although there is nothing more to see.
        scrollView.verticalScrollElasticity = isScrolling ? .automatic : .none
        guard size != view.frame.size else {
            return
        }
        let height = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).height
        let frame = SettingsWindowPlacement(windowFrame: window.frame, screen: screen).frame(forFullHeight: height)
        window.setContentSize(size)
        window.setFrameOrigin(frame.origin)
    }

    @objc private func screenHasChanged(_ notification: Notification) {
        if let window = view.window, notification.object as? NSWindow === window || notification.object is NSApplication {
            fitWindow()
        }
    }

    @objc private func windowHasMoved(_ notification: Notification) {
        // This comes all the time while the user drags the window.
        if let window = view.window, notification.object as? NSWindow === window, screen(window) != fittedScreen {
            fitWindow()
        }
    }

    /// Escape closes the window. What was entered is still there the next time.
    override func cancelOperation(_ sender: Any?) {
        view.window?.performClose(sender)
    }

    // MARK: - Views

    private func makeTextField(for field: SettingsModel.Field, label: String) -> NSTextField {
        let textField = LiteralTextField(bezelStyle: .roundedBezel)
        textField.usesSingleLineMode = true
        textField.cell?.wraps = false
        textField.cell?.isScrollable = true
        textField.lineBreakMode = .byTruncatingTail
        textField.setAccessibilityLabel(label)
        textField.bind($settingsModel[field], to: \.stringValue) { textField, text, _ in
            // Setting the same text again would move the insertion point.
            if textField.stringValue != text {
                textField.stringValue = text
            }
        }
        return textField
    }

    private func makeSettingsView() -> NSView {
        let titles = ["Other signals:", "Stop at:", "Within:", "Agents:", "Never end:"]
        let titleWidth = titles.map { NSTextField(labelWithString: $0).fittingSize.width.rounded(.up) }.max() ?? 0
        let gridView = NSGridView(numberOfColumns: 3, rows: 0)
        gridView.rowSpacing = 8
        gridView.columnSpacing = 10
        gridView.rowAlignment = .firstBaseline
        gridView.column(at: 0).xPlacement = .trailing
        gridView.column(at: 0).width = titleWidth
        gridView.column(at: 1).width = 64
        gridView.column(at: 1).xPlacement = .fill
        gridView.column(at: 2).xPlacement = .leading
        let textWidth = Self.cardContentWidth - titleWidth - gridView.columnSpacing

        /// Adds a control that has all the room next to its title.
        func addRow(_ title: String?, _ view: NSView, placement: NSGridCell.Placement = .fill) -> NSGridRow {
            let titleView = title.map { NSTextField(labelWithString: $0) } ?? NSGridCell.emptyContentView
            let row = gridView.addRow(with: [titleView, view])
            row.mergeCells(in: NSRange(location: 1, length: 2))
            row.cell(at: 1).xPlacement = placement
            return row
        }
        func addText(_ text: String, color: NSColor) -> (row: NSGridRow, label: NSTextField) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.textColor = color
            label.isSelectable = false
            label.preferredMaxLayoutWidth = textWidth
            return (addRow(nil, label, placement: .leading), label)
        }
        func addProblem(of field: SettingsModel.Field) {
            problemRows[field] = addText("", color: .systemRed)
        }
        /// Adds a number with what it counts.
        func addNumber(_ title: String?, _ textField: NSTextField, unit: String, field: SettingsModel.Field) {
            let titleView = title.map { NSTextField(labelWithString: $0) } ?? NSGridCell.emptyContentView
            gridView.addRow(with: [titleView, textField, NSTextField(labelWithString: unit)])
            addProblem(of: field)
        }
        /// Adds space above the row that comes next.
        func endGroup() {
            gridView.row(at: gridView.numberOfRows - 1).bottomPadding = 8
        }

        signalModePopUp.setAccessibilityLabel("Other signals")
        _ = addRow(titles[0], signalModePopUp, placement: .leading)
        _ = addText(
            "Always stopped: a pkill or killall that goes too far, and whatever is sent to end a protected program.",
            color: .secondaryLabelColor
        )
        endGroup()
        addNumber(titles[1], programLimitField, unit: "programs", field: .programLimit)
        addNumber(nil, sessionLimitField, unit: "agent sessions", field: .agentSessionLimit)
        addNumber(titles[2], windowField, unit: "seconds", field: .windowSeconds)
        _ = addText("Signals that come this close together count as one kill. 0 programs or sessions means no limit.", color: .secondaryLabelColor)
        endGroup()
        _ = addRow(titles[3], agentNamesField)
        addProblem(of: .agentProgramNames)
        _ = addText("The names of their programs, with commas between them.", color: .secondaryLabelColor)
        endGroup()
        _ = addRow(titles[4], commandsField)
        addProblem(of: .protectedCommands)
        _ = addText("Commands with commas between them. A word with spaces needs quotation marks: 'my program' run", color: .secondaryLabelColor)
        return gridView
    }

    private func makeAppView() -> NSView {
        loginItemLabel.textColor = .secondaryLabelColor
        let removeLabel = NSTextField(labelWithString: "Without its extension the app stops nothing.")
        removeLabel.textColor = .secondaryLabelColor
        for view in [loginItemLabel, removeLabel] {
            view.lineBreakMode = .byTruncatingTail
            view.setContentHuggingPriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let loginItemView = HStackView(distribution: .fill, spacing: 10) {
            launchAtLoginBox
            loginItemLabel
            loginItemButton
        }
        loginItemView.detachesHiddenViews = true
        launchAtLoginBox.setContentCompressionResistancePriority(.required, for: .horizontal)
        return VStackView(alignment: .leading, spacing: 12) {
            loginItemView.stackView.fill()
            HStackView(distribution: .fill, spacing: 10) {
                removeLabel
                removeButton
            }.stackView.fill()
        }
    }

    // MARK: - What the model says

    private func observeSettings() {
        observe { [unowned self] in
            showNotice(settingsModel.notice)
            settingsCardView.isHidden = !settingsModel.hasSettings
            protectedAppsCardView.isHidden = !settingsModel.hasSettings
            applyView.isHidden = !settingsModel.hasSettings
            fitWindow()
        }
        observe { [unowned self] in
            for (field, problem) in problemRows {
                let text = settingsModel.problem(of: field)
                problem.label.stringValue = text ?? ""
                problem.row.isHidden = text == nil
            }
            fitWindow()
        }
        observe { [unowned self] in
            let controls = [signalModePopUp, programLimitField, sessionLimitField, windowField, agentNamesField, commandsField]
            for control in controls {
                control.isEnabled = settingsModel.isEditable
            }
        }
        observe { [unowned self] in
            applyButton.isEnabled = settingsModel.canApply
            revertButton.isEnabled = settingsModel.canRevert
            passwordLabel.stringValue = settingsModel.isApplying
                ? "Waiting for the password…" : "Applying needs an administrator’s password."
            progressIndicator.isHidden = !settingsModel.isApplying
            if settingsModel.isApplying {
                progressIndicator.startAnimation(nil)
            } else {
                progressIndicator.stopAnimation(nil)
            }
        }
        observe { [unowned self] in
            // Everything that the line has, so that this is called when it changes.
            _ = (settingsModel.hasSettings, settingsModel.isEdited, settingsModel.signalMode, settingsModel.protectedApps)
            _ = SettingsModel.Field.allCases.map { settingsModel[$0] }
            // By then the controls have it too.
            DispatchQueue.main.async { [weak self] in self?.logContents() }
        }
    }

    private func showNotice(_ notice: SettingsModel.Notice?) {
        noticeCardView.isHidden = notice == nil
        switch notice {
        case .notRunning(isConnecting: true):
            noticeView.show("Waiting for the extension, which has the settings of the guard.", isWarning: false)
        case .notRunning(isConnecting: false):
            noticeView.show(
                "The extension does not run, so nothing is stopped and the guard has no settings to change.", isWarning: true,
                buttonTitle: "Set Up…", action: actions.showSetup
            )
        case .invalidFile(let reason):
            noticeView.show(
                "The standard settings apply, because the file with yours is damaged. Correct or delete it to change anything here. \(reason)",
                isWarning: true, buttonTitle: "Show in Finder", action: actions.showFile
            )
        case .changedElsewhere(let explanation):
            noticeView.show(explanation, isWarning: false)
        case nil:
            break
        }
    }

    private func showLoginItem() {
        let loginItem = settingsModel.loginItem
        launchAtLoginBox.state = loginItem == .on ? .on : .off
        for view in [loginItemLabel, loginItemButton] {
            view.isHidden = loginItem != .needsApproval
        }
    }

    /// Logs what the window really shows.
    private func logContents() {
        guard settingsModel.hasSettings, Self.signalModes.indices.contains(signalModePopUp.indexOfSelectedItem) else {
            loggedContents = nil
            return
        }
        let contents = """
        signals=\(Self.signalModes[signalModePopUp.indexOfSelectedItem].rawValue) programs=\(programLimitField.stringValue) \
        sessions=\(sessionLimitField.stringValue) seconds=\(windowField.stringValue) \
        apps=\(protectedAppsViewController.tableView.numberOfRows) edited=\(settingsModel.isEdited)
        """
        if contents != loggedContents {
            loggedContents = contents
            // Scripts/check-app.zsh reads this.
            #log(.default, "app: settings \(contents, privacy: .public)")
        }
    }

    // MARK: - Actions

    @objc private func apply() {
        Task {
            do throws(GuardServiceError) {
                try await settingsModel.apply()
            } catch {
                await RequestPresenter.show(RequestFailure(ofSettings: error), for: view.window)
            }
        }
    }

    @objc private func revert() {
        settingsModel.revert()
    }

    @objc private func changeLoginItem() {
        actions.setOpensAtLogin(launchAtLoginBox.state == .on)
        // The system may not have done it.
        showLoginItem()
    }

    @objc private func openLoginItemSettings() {
        actions.openLoginItemSettings()
    }

    @objc private func removeExtension() {
        actions.removeExtension()
    }
}

/// Takes everything exactly as it is typed. A command with typographic quotation
/// marks or dashes would be another one.
private final class LiteralTextField: TextField, @unchecked Sendable {
    override func becomeFirstResponder() -> Bool {
        let isFirstResponder = super.becomeFirstResponder()
        if let editor = currentEditor() as? NSTextView {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }
        return isFirstResponder
    }
}
