import Foundation

extension Route {
    package static let stream = ["v1", "stream"]
}

/// What opening the stream met: the stream, or an answer of another status read whole.
package enum OpenedStream: Sendable {
    case streaming(HTTPStream)
    case answered(HTTPResponse)
}

extension HTTPStream {
    package static let eventStream = "text/event-stream"

    /// Fails with ``SailError/notAnEventStream(route:contentType:)`` unless the answer says it is an event stream.
    package func requireEventStream(route: String) throws(SailError) {
        let contentType = headers["content-type"]
        let media = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard media == Self.eventStream else { throw .notAnEventStream(route: route, contentType: contentType) }
    }

    /// The body read to its end or `limit` bytes, whichever comes first; what it had when the
    /// connection broke.
    package func collected(upTo limit: Int) async -> Data {
        var data = Data()
        do {
            for try await chunk in body {
                data.append(contentsOf: chunk.prefix(limit - data.count))
                if data.count >= limit { break }
            }
        } catch {
            return data
        }
        return data
    }
}

extension SailClient {
    /// The request for the one stream, opened after `cursor`, or from now when there is none.
    package func streamRequest(after cursor: Cursor?) -> HTTPRequest {
        var request = authorized(HTTPRequest(.get, Route.stream, query: [("after", cursor.map { String($0.value) })]))
        request.headers["Accept"] = HTTPStream.eventStream
        return request
    }

    /// The stream `request` opens, or the answer of any other status. A refusal that says the
    /// session has ended is, as for every call, ``SignIn/ended`` and tells `ended`.
    package func open(_ request: HTTPRequest) async throws(SailError) -> OpenedStream {
        let stream = try await transport.open(request)
        if stream.status == 200 {
            try stream.requireEventStream(route: request.route)
            return .streaming(stream)
        }
        let answer = HTTPResponse(status: stream.status, headers: stream.headers, body: await stream.collected(upTo: 64 * 1024))
        try sessionEnded(by: SailJSON.refusal(answer, route: request.route))
        return .answered(answer)
    }
}
