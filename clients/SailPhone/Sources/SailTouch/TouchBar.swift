import SailDesign
import UIKit

/// The system's navigation bar in the Sail look: its glass and its motion are the system's own; its
/// title is the serif page title on a screen that heads a tab, and the strong label, centred, on a
/// pushed screen, whose way back is the system's chevron alone. Its controls are ink, never the
/// accent. Its titles grow with the person's text size as the system's own large title does.
@MainActor
public enum TouchBar {
    /// A stack of screens under one bar, `root` heading it with a large title.
    public static func stack(_ root: UIViewController, type: TouchType) -> UINavigationController {
        let stack = UINavigationController(rootViewController: root)
        let bar = stack.navigationBar
        bar.prefersLargeTitles = true
        bar.tintColor = .ink { $0.text }
        let look = UINavigationBarAppearance()
        look.configureWithDefaultBackground()
        look.largeTitleTextAttributes = [.font: type.font(.pageTitle, scaledAs: .largeTitle), .foregroundColor: UIColor.ink { $0.text }]
        look.titleTextAttributes = [.font: type.font(.labelStrong, scaledAs: .largeTitle), .foregroundColor: UIColor.ink { $0.text }]
        bar.standardAppearance = look
        bar.scrollEdgeAppearance = look
        root.navigationItem.largeTitleDisplayMode = .always
        root.navigationItem.backButtonDisplayMode = .minimal
        return stack
    }

    /// What a tab shows over its title, the icon the Mac's rail shows for the same place: one of
    /// the design's line icons, or the system's symbol of that name where the rail's is a symbol.
    public enum TabIcon: Equatable, Sendable {
        case drawn(LineIcon)
        case symbol(String)

        @MainActor var image: UIImage? {
            switch self {
            case let .drawn(icon): Icon.image(icon, side: LineIcon.side)
            case let .symbol(name): UIImage(systemName: name)
            }
        }
    }

    /// The screens that head the app, a tab each under the system's tab bar: its glass and its
    /// motion are the system's own, the chosen tab is ink and never the accent, and a tab's count
    /// of what needs the person is on the accent, as the state mark of each of them is: a call to
    /// act, not an error.
    public static func tabs(_ screens: [(screen: UIViewController, title: String, icon: TabIcon)]) -> UITabBarController {
        let tabs = UITabBarController()
        tabs.viewControllers = screens.map { tab in
            tab.screen.tabBarItem = UITabBarItem(title: tab.title, image: tab.icon.image, selectedImage: nil)
            tab.screen.tabBarItem.badgeColor = .ground { $0.accent }
            tab.screen.tabBarItem.setBadgeTextAttributes([.foregroundColor: UIColor.ground { $0.onAccent }], for: .normal)
            return tab.screen
        }
        tabs.tabBar.tintColor = .ink { $0.text }
        tabs.tabBar.unselectedItemTintColor = .ink { $0.textSecondary }
        return tabs
    }

    /// `control` as an item of a bar, drawn as it is: the system lays none of its glass under it.
    public static func item(_ control: UIControl) -> UIBarButtonItem {
        let item = UIBarButtonItem(customView: control)
        item.hidesSharedBackground = true
        return item
    }

    /// The person's initial at the trailing end of `screen`'s bar, a tap on it theirs to answer;
    /// none while no one is signed in.
    public static func account(_ initial: String?, on screen: UIViewController, type: TouchType, tapped: @escaping @MainActor () -> Void) -> Avatar? {
        let avatar = initial.map { Avatar($0, type: type, tapped: tapped) }
        screen.navigationItem.rightBarButtonItem = avatar.map { item($0) }
        return avatar
    }

    /// `screen` as one pushed onto a stack: its title small and centred, its own way back the
    /// chevron alone.
    public static func pushed(_ screen: UIViewController) {
        screen.navigationItem.largeTitleDisplayMode = .never
        screen.navigationItem.backButtonDisplayMode = .minimal
    }
}

/// A pushed screen's title where a tap on it goes somewhere: the bar's own title, centred, and the
/// chevron that says it opens. Pressed, it dims.
@MainActor
public final class BarTitle: UIControl {
    private let label: UILabel

    public init(_ words: String, type: TouchType) {
        label = type.words(words, .labelStrong) { $0.text }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = type.font(.labelStrong, scaledAs: .largeTitle)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        let line = UIStackView(arrangedSubviews: [label, Icon(.down, side: RowStyle.disclosure)])
        line.spacing = ButtonSize.markGap
        line.alignment = .center
        line.isUserInteractionEnabled = false
        addSubview(line)
        line.fill(self)
        heightAnchor.constraint(greaterThanOrEqualToConstant: Look.touchTarget).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("BarTitle is made in code")
    }

    public var words: String {
        get { label.text ?? "" }
        set { label.text = newValue }
    }

    override public var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? Look.dim : 1 }
    }
}

/// A sheet that says when it has gone from the screen, however it went: by its own button, or
/// swiped away. A swipe let go before the sheet went says nothing. The system tells whoever is
/// under a sheet nothing of this.
@MainActor
public protocol PartingSheet: UIViewController {
    var onGone: @MainActor () -> Void { get set }
}

/// The system's sheet in the Sail look: it rises to half the screen or all of it, shows its grabber
/// and goes with a swipe down; what is in it is the kit's.
@MainActor
public enum TouchSheet {
    public static func present(_ content: UIViewController, from presenter: UIViewController, animated: Bool = true) {
        content.modalPresentationStyle = .pageSheet
        if let sheet = content.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        content.view.backgroundColor = .ground { $0.surfacePop }
        presenter.present(content, animated: animated)
    }

    /// How tall `heading` and `list` under it are in a sheet `width` wide, the room over and
    /// between them included: measured from the words themselves, so it is right before the list
    /// has scrolled or drawn anything.
    public static func height(of heading: UILabel, over list: TouchList, in width: Double) -> Double {
        let words = CGSize(width: width - 2 * Look.Space.l, height: 0)
        let title = Double(heading.systemLayoutSizeFitting(words, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
        return Look.Space.xxl + title + Look.Space.s + list.height(in: width)
    }

    /// `sheet` rises as tall as what it holds, `height`, and to the whole screen where the
    /// person's text asks for more or they pull it there.
    public static func fit(_ sheet: UISheetPresentationController, to height: Double) {
        let fitted = UISheetPresentationController.Detent.custom(identifier: fitted) { min(height, $0.maximumDetentValue) }
        sheet.animateChanges {
            sheet.detents = [fitted, .large()]
            sheet.invalidateDetents()
        }
    }

    private static let fitted = UISheetPresentationController.Detent.Identifier("fitted")
}
