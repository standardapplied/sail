import AuthenticationServices
import SailPanels
import UIKit

/// A provider's sign-in page as the system shows it (`ASWebAuthenticationSession`), over the key window of the scene in front: it ends
/// at the first load of an address of the callback's scheme, which the session catches itself (`callback: .customScheme`; the app
/// registers no URL scheme, so no other app or page can send it one), and hands it back; the person putting it away ends it as
/// cancelled, saying nothing; one the system could not show ends in its words (``WebSignInWait``, the Mac's too, holds the one page
/// shown and how its end is told). It shares the browser's sign-ins only where the model says (the person's own connector);
/// otherwise the page is private. Nothing it sees is logged.
@MainActor
public final class WebAuthPresenter: NSObject, WebSignInPresenter, ASWebAuthenticationPresentationContextProviding {
    private let wait = WebSignInWait()

    override public init() {}

    public func present(_ page: URL, callbackScheme: String, sharesBrowser: Bool) async -> WebSignInEnd {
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

    public func cancel() {
        wait.cancel()
    }

    nonisolated public func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let front = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return front?.keyWindow ?? front?.windows.first ?? ASPresentationAnchor()
        }
    }
}
