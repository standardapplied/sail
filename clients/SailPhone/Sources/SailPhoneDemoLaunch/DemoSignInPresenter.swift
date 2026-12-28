import Foundation
import SailPanels

/// The demo's provider page: it shows nothing and ends at once as the launch asks, the provider sending the person back with a code
/// for the state the page names, refusing, or the person putting it away; so a native sign-in can be seen to its end with no provider.
@MainActor
public final class DemoSignInPresenter: WebSignInPresenter {
    public enum End: String, Sendable {
        case code
        case accessDenied = "access_denied"
        case cancel
    }

    private let end: End

    public init(end: End) {
        self.end = end
    }

    public func present(_ page: URL, callbackScheme: String, sharesBrowser _: Bool) async -> WebSignInEnd {
        let state = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        let answer = end == .code ? "code=demo-code" : "error=" + end.rawValue
        guard end != .cancel, let callback = URL(string: callbackScheme + "://oauth/callback?state=" + state + "&" + answer) else { return .cancelled }
        return .callback(callback)
    }

    public func cancel() {}
}
