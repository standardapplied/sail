import AppKit
import SailControls
import SwiftUI

/// A sheet's window that holds a SwiftUI view, sized as tall as what it holds; Escape and ⌘. put it away as its Cancel does
/// (``cancels``).
@MainActor
package class HostedSheet: NSPanel {
    let host: NSHostingController<AnyView>
    var cancels: @MainActor () -> Void = {}

    init(root: AnyView, title: String) {
        host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        super.init(contentRect: NSRect(x: 0, y: 0, width: Sheet.width, height: 1), styleMask: [.titled], backing: .buffered, defer: true)
        self.title = title
        contentViewController = host
    }

    override package func cancelOperation(_: Any?) {
        cancels()
    }
}
