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

    /// `control` as an item of a bar, drawn as it is: the system lays none of its glass under it.
    public static func item(_ control: UIControl) -> UIBarButtonItem {
        let item = UIBarButtonItem(customView: control)
        item.hidesSharedBackground = true
        return item
    }

    /// `screen` as one pushed onto a stack: its title small and centred, its own way back the
    /// chevron alone.
    public static func pushed(_ screen: UIViewController) {
        screen.navigationItem.largeTitleDisplayMode = .never
        screen.navigationItem.backButtonDisplayMode = .minimal
    }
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
}
