import AppKit
import MassKillGuardApp

/// The events on the left, with what the guard does at the moment above them, and
/// the details of the selected one on the right.
final class MainSplitViewController: XiblessSplitViewController {
    let eventListViewController: EventListViewController
    private let guardModel: GuardModel
    private let setupModel: SetupModel
    private let eventDetailViewController: EventDetailViewController
    private let guardStatusView: GuardStatusView
    private let stepView: SetupStepView

    /// - Parameter perform: Does what the button of a step says.
    init(
        guardModel: GuardModel, setupModel: SetupModel, eventListModel: EventListModel, windowModel: MainWindowModel,
        requestPresenter: RequestPresenter, perform: @escaping (SetupModel.Step.Action) -> Void
    ) {
        self.guardModel = guardModel
        self.setupModel = setupModel
        eventListViewController = EventListViewController(guardModel: guardModel, eventListModel: eventListModel)
        eventDetailViewController = EventDetailViewController(eventListModel: eventListModel)
        guardStatusView = GuardStatusView(
            guardModel: guardModel, windowModel: windowModel, requestPresenter: requestPresenter
        )
        stepView = SetupStepView(perform: perform)
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let stepAccessory = Self.makeAccessory(for: Self.makeBottomBar(containing: stepView))

        let listItem = NSSplitViewItem(contentListWithViewController: eventListViewController)
        listItem.minimumThickness = 300
        listItem.maximumThickness = 560
        listItem.preferredThicknessFraction = 0.37
        listItem.canCollapse = false
        listItem.titlebarSeparatorStyle = .none
        listItem.addTopAlignedAccessoryViewController(Self.makeAccessory(for: Self.makeTopBar(containing: guardStatusView)))
        listItem.addBottomAlignedAccessoryViewController(stepAccessory)
        addSplitViewItem(listItem)

        let detailItem = NSSplitViewItem(viewController: eventDetailViewController)
        detailItem.minimumThickness = 380
        detailItem.titlebarSeparatorStyle = .none
        addSplitViewItem(detailItem)
        splitView.autosaveName = "Main"

        observe { [unowned self] in
            // Without the guard there is something else to do first.
            let step = guardModel.state == .notRunning ? nil : setupModel.remainingStep
            stepView.step = step
            stepAccessory.isHidden = step == nil
        }
    }

    private static func makeTopBar(containing content: NSView) -> NSView {
        let view = NSView()
        view.addSubview(content)
        content.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(16)
            make.top.bottom.equalToSuperview().inset(10)
        }
        return view
    }

    /// The events go behind the bars. macOS 26 only puts something between them and
    /// the bar at the top, so this one brings the same background along.
    private static func makeBottomBar(containing content: NSView) -> NSView {
        let view = NSVisualEffectView()
        view.material = .contentBackground
        view.blendingMode = .withinWindow
        let cardView = CardView(content, inset: 12)
        view.addSubview(cardView)
        // As far from the edges as the selected row.
        cardView.snp.makeConstraints { $0.edges.equalToSuperview().inset(10) }
        return view
    }

    private static func makeAccessory(for view: NSView) -> NSSplitViewItemAccessoryViewController {
        let accessory = NSSplitViewItemAccessoryViewController()
        accessory.view = view
        // The view has insets of its own.
        accessory.automaticallyAppliesContentInsets = false
        if #available(macOS 26.1, *) {
            // The automatic style can draw a line.
            accessory.preferredScrollEdgeEffectStyle = .soft
        }
        return accessory
    }
}
