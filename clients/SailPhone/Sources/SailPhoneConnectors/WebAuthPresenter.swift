import AuthenticationServices
import SailPanels
import UIKit

/// A provider's sign-in page as the system shows it (`ASWebAuthenticationSession`), over the key window of the scene in front: it ends
/// at the first load of an address of the callback's scheme, which the session catches itself (`callback: .customScheme`; the app
/// registers no URL scheme, so no other app or page can send it one), and hands it back; the person putting it away ends it as
/// cancelled, saying nothing; one the system could not show ends in its words. It shares the browser's sign-ins only where the model
/// says (the person's own connector); otherwise the page is private. Nothing it sees is logged.
@MainActor
public final class WebAuthPresenter: NSObject, WebSignInPresenter, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var waiting: CheckedContinuation<WebSignInEnd, Never>?

    override public init() {}

    public func present(_ page: URL, callbackScheme: String, sharesBrowser: Bool) async -> WebSignInEnd {
        cancel()
        return await withCheckedContinuation { (waiting: CheckedContinuation<WebSignInEnd, Never>) in
            self.waiting = waiting
            let made = SessionBox()
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(callbackScheme)) { [weak self] (url: URL?, error: (any Error)?) in
                Task { @MainActor in self?.ended(made.session.map(ObjectIdentifier.init), url: url, error: error) }
            }
            made.session = session
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = !sharesBrowser
            self.session = session
            if !session.start() { ended(ObjectIdentifier(session), url: nil, error: nil) }
        }
    }

    public func cancel() {
        session?.cancel()
        finish(.cancelled)
    }

    /// The session `ending` ended: heard only where it is the one shown, so an older session's late end never ends a newer page.
    private func ended(_ ending: ObjectIdentifier?, url: URL?, error: (any Error)?) {
        guard let session, ending == ObjectIdentifier(session) else { return }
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
            let front = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return front?.keyWindow ?? front?.windows.first ?? ASPresentationAnchor()
        }
    }
}

/// The session a completion handler belongs to, set once it is made, so its end is matched to it.
private final class SessionBox: @unchecked Sendable {
    weak var session: ASWebAuthenticationSession?
}

enum WebAuthWords {
    static let couldNotOpen = "The sign-in page could not be opened."
}
