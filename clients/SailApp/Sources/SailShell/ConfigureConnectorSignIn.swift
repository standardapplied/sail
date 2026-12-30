import AppKit
import AuthenticationServices
import SailPanels

/// A provider's sign-in page as the system shows it on the Mac (`ASWebAuthenticationSession`), in a browser window of its own over
/// the window `anchor` names: it ends at the first load of an address of the callback's scheme, which the session catches itself
/// (`callback: .customScheme`; the app registers no URL scheme, so no other app or page can send it one), and hands it back; the
/// person closing it ends it as cancelled, saying nothing; one the system could not show ends in its words. The one page shown and
/// how its end is told are the phone's too (``WebSignInWait``). It shares the browser's sign-ins only where the model says (the
/// person's own connector); otherwise the page is private. Nothing it sees is logged.
@MainActor
package final class MacWebSignIn: NSObject, WebSignInPresenter, ASWebAuthenticationPresentationContextProviding {
    private let wait = WebSignInWait()
    private let anchor: @MainActor () -> NSWindow?

    package init(anchor: @escaping @MainActor () -> NSWindow?) {
        self.anchor = anchor
    }

    package func present(_ page: URL, callbackScheme: String, sharesBrowser: Bool) async -> WebSignInEnd {
        await wait.show { (turn: Int) -> (@MainActor () -> Void)? in
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(callbackScheme)) { [weak self] (url: URL?, error: (any Error)?) in
                let failure = error.map { WebSignInFailure(cancelled: ($0 as? ASWebAuthenticationSessionError)?.code == .canceledLogin, words: $0.localizedDescription) }
                Task { @MainActor in self?.wait.ended(turn, callback: url, failure: failure) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = !sharesBrowser
            guard session.start() else { return nil }
            return { session.cancel() }
        }
    }

    package func cancel() {
        wait.cancel()
    }

    nonisolated package func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { anchor() ?? NSApp.keyWindow ?? ASPresentationAnchor() }
    }
}
