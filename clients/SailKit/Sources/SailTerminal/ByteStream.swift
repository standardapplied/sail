/// What a ``Connection`` speaks over: one connected, ordered stream of bytes to a terminal host, whatever carries it (a unix or TCP
/// ``Socket``, or a WebSocket through public HTTPS). The SAILPT10 framing is the connection's alone; a stream knows only bytes.
/// One thread reads, any thread writes (the connection serialises writes), any thread may shut it down.
protocol ByteStream: Sendable {
    /// Writes every byte of `bytes`, in order, waiting at most ``sendTimeout`` seconds for a peer that takes nothing.
    func send(_ bytes: [UInt8]) throws(TerminalError)
    /// Reads what has arrived into `buffer`, waiting for at least one byte: how many came, 0 at the end of the stream.
    func receive(into buffer: inout [UInt8]) throws(TerminalError) -> Int
    /// How long a read may wait, nil for as long as it takes.
    func setReadTimeout(seconds: Int?)
    /// How long a write may wait for a peer that takes nothing, nil for as long as it takes.
    func setSendTimeout(seconds: Int?) throws(TerminalError)
    /// The write timeout held now, in seconds: 0 for none.
    var sendTimeout: Int { get }
    /// Ends both directions: a blocked read returns, and the peer sees the end of the stream.
    func shutdown()
}

enum ByteStreams {
    /// The stream to `address`, connected within `timeout` seconds.
    static func open(_ address: HostAddress, timeout: Int) throws(TerminalError) -> any ByteStream {
        switch address {
        case .unix, .tcp: try Socket.connect(to: address, timeout: timeout)
        case let .webSocket(url): try WebSocketStream.connect(to: url, timeout: timeout)
        }
    }
}
