import Foundation
import SailAPI

/// The server's recorded wire, read from a folder: `wire/` and `http/` of SailKit's `Tests/Goldens`, which the server's own golden
/// writer produces, so every shape the demo plays is one the server sent. In the app the folder is `Goldens` in the bundle
/// (`ci/bundle` copies it there); a test reads the source tree.
public struct DemoGoldens: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The goldens in `bundle`'s resources, nil when the bundle holds none (a build made without them).
    public static func bundled(in bundle: Bundle = .main) -> DemoGoldens? {
        guard let root = bundle.resourceURL?.appending(path: "Goldens", directoryHint: .isDirectory),
              FileManager.default.fileExists(atPath: root.appending(path: "wire").path)
        else { return nil }
        return DemoGoldens(root: root)
    }

    /// One request the server's test sent and the answer it gave.
    public struct Exchange: Sendable {
        public let name: String
        public let method: String
        public let path: String
        public let status: Int
        public let headers: [String: String]
        public let body: Data

        /// The answer as a transport gives it.
        public var response: HTTPResponse {
            HTTPResponse(status: status, headers: headers, body: body)
        }

        /// The answer's body as a JSON object.
        public func object() throws -> [String: Any] {
            guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw DemoError.notAnObject(name)
            }
            return object
        }

        /// This answer with its body replaced by `object`.
        public func with(body object: [String: Any]) throws -> Exchange {
            Exchange(
                name: name, method: method, path: path, status: status, headers: headers,
                body: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
            )
        }
    }

    /// A frame of the stream as the server sent it.
    public struct Frame: Sendable {
        public let event: String
        public let data: Data
    }

    public enum DemoError: Error, CustomStringConvertible {
        case missing(String)
        case notAnObject(String)
        case notAnExchange(String)

        public var description: String {
            switch self {
            case let .missing(name): "the golden \(name) is missing"
            case let .notAnObject(name): "the golden \(name) does not hold an object"
            case let .notAnExchange(name): "the golden \(name) is not a request and its answer"
            }
        }
    }

    /// The names of the goldens in `folder`, in name order.
    public func names(in folder: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { ($0 as NSString).deletingPathExtension }.sorted()
    }

    /// The exchange `name` of `folder` (`wire` or `http`).
    public func exchange(_ name: String, in folder: String = "wire") throws -> Exchange {
        let file = root.appending(path: folder).appending(path: name + ".json")
        guard let data = try? Data(contentsOf: file) else { throw DemoError.missing("\(folder)/\(name)") }
        guard let golden = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let request = golden["request"] as? [String: Any], let response = golden["response"] as? [String: Any],
              let method = request["method"] as? String, let path = request["path"] as? String, let status = response["status"] as? Int
        else { throw DemoError.notAnExchange("\(folder)/\(name)") }
        let body = try response["body"].map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) } ?? Data()
        return Exchange(
            name: name, method: method, path: path, status: status, headers: response["headers"] as? [String: String] ?? [:], body: body
        )
    }

    /// The stream frame `name`, `stream-<name>` of `wire/`.
    public func frame(_ name: String) throws -> Frame {
        let file = root.appending(path: "wire").appending(path: "stream-" + name + ".json")
        guard let data = try? Data(contentsOf: file) else { throw DemoError.missing("wire/stream-\(name)") }
        guard let golden = try JSONSerialization.jsonObject(with: data) as? [String: Any], let event = golden["event"] as? String else {
            throw DemoError.notAnObject("wire/stream-\(name)")
        }
        return Frame(event: event, data: try JSONSerialization.data(withJSONObject: golden["data"] ?? [:], options: .sortedKeys))
    }

    /// Every success the server recorded, by route: the refusals are left out, and of several answers to one route the shortest
    /// name is kept (`inbox` over `inbox-approval`, `terminals` over `terminals-empty`).
    func successes() -> [Exchange] {
        ["wire", "http"].flatMap { folder in
            names(in: folder).filter { !$0.hasPrefix("refusal-") && !$0.hasPrefix("stream-") }.compactMap { try? exchange($0, in: folder) }
        }
    }
}
