import Foundation
import SailAPI
import Testing

@Suite struct RequestTests {
    @Test func aReadSendsNoBody() {
        #expect(Endpoint.whoami.request == HTTPRequest(method: .get, path: "/v1/whoami"))
    }

    @Test func aBodyThatCannotBeWrittenAsJSONIsUnsendableNotATrap() {
        do throws(SailError) {
            _ = try SailJSON.encode(Double.nan)
            Issue.record("a number JSON cannot hold was encoded")
        } catch {
            guard case let .unsendable(reason) = error else {
                Issue.record("\(error)")
                return
            }
            #expect(reason.hasPrefix("Double does not encode as JSON: "))
        }
    }

    @Test func theClientSendsItsTokenOnEveryRequest() {
        let client = SailClient(transport: RefusingTransport(), token: "tok-1")
        #expect(client.authorized(Endpoint.whoami.request).headers == ["Authorization": "Bearer tok-1"])
    }
}

struct RefusingTransport: Transport {
    func send(_ request: HTTPRequest) throws(SailError) -> HTTPResponse {
        throw .unreachable(request.route)
    }

    func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
        throw .unreachable(request.route)
    }
}
