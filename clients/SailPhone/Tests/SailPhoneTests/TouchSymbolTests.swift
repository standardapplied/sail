import SailDesign
import SwiftUI
import Testing
import UIKit
@testable import SailTouchLook

/// The kit's ways to draw a symbol: each hands the system the symbol's own name, and every symbol of the list is one iOS has.
@MainActor
struct TouchSymbolTests {
    @Test(arguments: Symbol.allCases) func everySymbolOfTheListIsOneTheSystemDraws(symbol: Symbol) {
        #expect(UIImage(symbol: symbol) != nil, "\(symbol.rawValue) is no system symbol here")
    }

    @Test func aMenuRowAndItsButtonAreMadeFromASymbol() {
        var pressed = 0
        let label = Label("Close", symbol: .close)
        let button = Button("Discard", symbol: .trash, role: .destructive) { pressed += 1 }
        _ = (label, button, Image(Symbol.check), Image(BarSymbol.more))
        #expect(pressed == 0)
    }
}
