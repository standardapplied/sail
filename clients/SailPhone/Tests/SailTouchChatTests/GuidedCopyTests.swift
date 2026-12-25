import Foundation
import Testing
import UIKit
@testable import SailTouchChat

/// A device code copied from a sign-in's sheet stays on this phone (never Universal Clipboard) and on the pasteboard no longer than
/// the sign-in lasts, where its end is known.
@MainActor
@Suite struct GuidedCopyTests {
    @Test func aCodeCopiedStaysOnThisPhoneAndGoesWithTheSignIn() throws {
        let end = Date(timeIntervalSince1970: 900)
        let timed = GuidedSignInSheet.pasteboardOptions(until: end)
        #expect(timed[.localOnly] as? Bool == true && timed[.expirationDate] as? Date == end)
        let open = GuidedSignInSheet.pasteboardOptions(until: nil)
        #expect(open[.localOnly] as? Bool == true && open[.expirationDate] == nil && open.count == 1)
    }
}
