import Foundation
import SailAPI

/// Where a terminal host listens: the unix socket of this machine's own host, a runner's TCP
/// door as a ticket names it, or the binary WebSocket a server behind public HTTPS tunnels it through.
public enum HostAddress: Hashable, Sendable, CustomStringConvertible {
    case unix(path: String)
    case tcp(host: String, port: UInt16)
    /// The `ws` or `wss` URL of a tunnel that carries the same bytes as a TCP door.
    case webSocket(url: URL)

    /// The door a ticket names: its `ws_url` when the server sent one, else its TCP `address`.
    public init(ticket: TerminalTicket) throws(TerminalError) {
        if let wsURL = ticket.wsURL {
            self = try Self.webSocket(wsURL)
        } else {
            try self.init(ticketAddress: ticket.address)
        }
    }

    private static func webSocket(_ text: String) throws(TerminalError) -> HostAddress {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "wss" || scheme == "ws",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw .badAddress("'\(text)' is not a ws or wss URL this client can reach") }
        // A ticket crosses the open network only inside TLS: plain `ws` is for this machine alone.
        guard scheme == "wss" || host.isLoopback else { throw .badAddress("'\(text)' is not wss, and is not on this machine") }
        return .webSocket(url: url)
    }

    /// The door a ticket's `address` names: `host:port`, an IPv6 host in brackets.
    public init(ticketAddress address: String) throws(TerminalError) {
        let host: Substring
        let port: Substring
        if address.hasPrefix("[") {
            guard let close = address.firstIndex(of: "]"), address[address.index(after: close)...].hasPrefix(":") else {
                throw .badAddress("'\(address)' is not [ipv6]:port")
            }
            host = address[address.index(after: address.startIndex) ..< close]
            port = address[address.index(close, offsetBy: 2)...]
            guard host.contains(":"), host.allSatisfy(\.isHexDigitOrSeparator) else {
                throw .badAddress("'\(address)' does not hold an IPv6 address in its brackets")
            }
        } else {
            let parts = address.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw .badAddress("'\(address)' is not host:port") }
            host = parts[0]
            port = parts[1]
            guard !host.isEmpty, host.allSatisfy(\.isHostNameCharacter) else {
                throw .badAddress("'\(address)' names no host this client can reach")
            }
        }
        guard let number = UInt16(port), number > 0, String(number) == String(port) else {
            throw .badAddress("'\(address)' names no port from 1 to 65535")
        }
        self = .tcp(host: String(host), port: number)
    }

    public var description: String {
        switch self {
        case let .unix(path): path
        case let .tcp(host, port): host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        case let .webSocket(url): url.absoluteString
        }
    }
}

private extension String {
    var isLoopback: Bool {
        let octets = split(separator: ".", omittingEmptySubsequences: false)
        let address = octets.count == 4 && octets.allSatisfy { UInt8($0) != nil } && octets[0] == "127"
        return self == "localhost" || self == "::1" || address
    }
}

private extension Character {
    var isHexDigitOrSeparator: Bool {
        isHexDigit || self == ":" || self == "."
    }

    var isHostNameCharacter: Bool {
        isASCII && (isLetter || isNumber || self == "." || self == "-")
    }
}
