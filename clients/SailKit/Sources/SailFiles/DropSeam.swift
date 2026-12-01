#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Compression)
import Compression
#endif
import SailTerminal

/// The one place a drop's bytes are hashed and compressed, each with the platform's own code: on
/// Apple platforms CryptoKit's SHA-256 (about 2 GB/s) and Compression's raw deflate, which the
/// runner inflates with the JDK's; on Linux SailKit's own SHA-256 and no compression at all, so the
/// Linux tests prove the wire and the Mac's benchmark proves the speed.
enum DropSeam {
    /// Whether this platform compresses a chunk at all.
    #if canImport(Compression)
    static let compresses = true
    #else
    static let compresses = false
    #endif

    /// The most a deflated chunk may be of its raw size to be sent deflated: a chunk that shrinks
    /// less costs the runner an inflate for too little.
    static let worthIt = 0.85

    /// `chunk` as raw deflate when that is under ``worthIt`` of it; nil when it is not, or when this
    /// platform does not compress.
    static func deflated(_ chunk: UnsafeRawBufferPointer) -> [UInt8]? {
        #if canImport(Compression)
        let room = Int(Double(chunk.count) * worthIt)
        guard room > 0, let source = chunk.baseAddress else { return nil }
        var out = [UInt8](repeating: 0, count: room)
        let size = out.withUnsafeMutableBufferPointer { into in
            compression_encode_buffer(into.baseAddress!, room, source.assumingMemoryBound(to: UInt8.self), chunk.count, nil, COMPRESSION_ZLIB)
        }
        guard size > 0 else { return nil }
        out.removeLast(room - size)
        return out
        #else
        nil
        #endif
    }

    /// A file's SHA-256, fed as its bytes are read.
    struct Digest {
        #if canImport(CryptoKit)
        private var hash = CryptoKit.SHA256()
        #else
        private var hash = SailTerminal.SHA256()
        #endif

        mutating func update(_ bytes: UnsafeRawBufferPointer) {
            #if canImport(CryptoKit)
            hash.update(bufferPointer: bytes)
            #else
            hash.update(bytes)
            #endif
        }

        consuming func finalize() -> [UInt8] {
            Array(hash.finalize())
        }
    }
}
