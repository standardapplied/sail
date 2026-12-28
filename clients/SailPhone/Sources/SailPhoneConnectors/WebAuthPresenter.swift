import AuthenticationServices
import SailPanels
import UIKit

/// A provider's sign-in page as the system shows it (`ASWebAuthenticationSession`), over the app's key window: it ends at the first
/// load of an address of the callback's scheme, which it hands back; the person putting it away ends it as cancelled, saying nothing;
/// one the system could not show ends in its words. It shares the browser's cookies, so a person signed in to the provider there is
/// not asked again. Nothing it sees is logged.
@MainActor
public final class WebAuthPresenter: NSObject, WebSignInPresenter, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var waiting: CheckedContinuation<WebSignInEnd, Never>?

    override public init() {}

    public func present(_ page: URL, callbackScheme: String) async -> WebSignInEnd {
        cancel()
        return await withCheckedContinuation { (waiting: CheckedContinuation<WebSignInEnd, Never>) in
            self.waiting = waiting
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(callbackScheme)) { [weak self] (url: URL?, error: (any Error)?) in
                Task { @MainActor in self?.ended(url: url, error: error) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() { ended(url: nil, error: nil) }
        }
    }

    public func cancel() {
        session?.cancel()
        finish(.cancelled)
    }

    private func ended(url: URL?, error: (any Error)?) {
        if let url {
            finish(.callback(url))
        } else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
            finish(.failed(error.localizedDescription))
        } else if error == nil {
            finish(.failed(WebAuthWords.couldNotOpen))
        } else {
            finish(.cancelled)
        }
    }

    private func finish(_ end: WebSignInEnd) {
        session = nil
        waiting?.resume(returning: end)
        waiting = nil
    }

    nonisolated public func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}

enum WebAuthWords {
    static let couldNotOpen = "The sign-in page could not be opened."
}
