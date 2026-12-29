import SailDesign
import SwiftUI
import UIKit

// A symbol on the phone is one of the kit's list (``Symbol``, and ``BarSymbol`` in a bar): a screen names the case and never a
// symbol's own name, so the one outline family holds and a symbol is renamed in one place (DESIGN-SYSTEM.md section 9, `symbols`).

public extension Image {
    /// One of the kit's symbols.
    init(_ symbol: Symbol) {
        self.init(systemName: symbol.rawValue)
    }

    /// A bar's symbol outside its bar, undressed: ``BarSymbol/image`` is the one a bar draws.
    init(_ symbol: BarSymbol) {
        self.init(systemName: symbol.rawValue)
    }
}

public extension Label where Title == Text, Icon == Image {
    /// A system menu's row: its words and one of the kit's symbols.
    init(_ title: some StringProtocol, symbol: Symbol) {
        self.init(title, systemImage: symbol.rawValue)
    }
}

public extension Button where Label == SwiftUI.Label<Text, Image> {
    /// A system menu's button: its words and one of the kit's symbols.
    init(_ title: some StringProtocol, symbol: Symbol, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(title, systemImage: symbol.rawValue, role: role, action: action)
    }
}

public extension UIImage {
    /// One of the kit's symbols as UIKit draws it.
    convenience init?(symbol: Symbol, withConfiguration configuration: UIImage.Configuration? = nil) {
        self.init(systemName: symbol.rawValue, withConfiguration: configuration)
    }
}
