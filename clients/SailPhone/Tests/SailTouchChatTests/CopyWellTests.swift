import Foundation
@testable import SailTouchChat
import SwiftUI
import Testing
import UIKit

/// The one rule for a credential a sheet shows once (a machine's runner token, a webhook's secret), wherever it is shown.
@MainActor
struct CopyWellTests {
    /// A credential copied stays on this phone, leaves the pasteboard after five minutes (the stricter of the two the slices had), and
    /// is marked concealed and transient, so clipboard managers neither show nor keep it.
    @Test func aCredentialCopiedStaysOnThePhoneHiddenAndEnds() {
        let now = Date(timeIntervalSince1970: 1_000)
        let options = CredentialCopy.options(now: now)
        #expect(options[.localOnly] as? Bool == true)
        #expect(options[.expirationDate] as? Date == now.addingTimeInterval(300))
        let item = CredentialCopy.item("secret-value")
        #expect(Set(item.keys) == [UIPasteboard.typeAutomatic, "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"])
        #expect(item[UIPasteboard.typeAutomatic] as? String == "secret-value")
    }

    /// While Sail is not in front a secret is covered (the app switcher's snapshot); an address is not a secret.
    @Test func aSecretIsCoveredWhileSailIsNotInFront() {
        let token = "sail_run_00000000000000000000000000000001"
        #expect(CopyWell.drawn(token, secret: true, phase: .inactive) == String(repeating: "•", count: 24))
        #expect(CopyWell.drawn(token, secret: true, phase: .background) == String(repeating: "•", count: 24))
        #expect(CopyWell.drawn("abc", secret: true, phase: .background) == "•••", "never longer than what it covers")
        #expect(CopyWell.drawn(token, secret: true, phase: .active) == token)
        #expect(CopyWell.drawn("wss://a", secret: false, phase: .background) == "wss://a")
    }
}
