/// The first frame of a connection: which server this is.
package struct Hello: Decodable {
    package let serverID: String
    /// The name of this connection, which the focus is told by (WIRE.md section 4s); none from a server that does not name it.
    package let streamID: String?

    private enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
        case streamID = "stream_id"
    }
}

/// The replay is over: what follows is live.
package struct Live: Decodable { package let cursor: Int }

/// An agent's words as they come (WIRE.md section 4): `index` counts a turn's frames from 0.
package struct Words: Decodable {
    package let threadID: String
    package let turnID: String
    package let index: Int
    package let text: String

    private enum CodingKeys: String, CodingKey {
        case index, text
        case threadID = "thread_id"
        case turnID = "turn_id"
    }
}
