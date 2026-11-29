import Foundation
@testable import SailVT
import Testing

/// A web address in a terminal's line is found under the pointer, whole, less the punctuation of
/// the sentence it ends and a bracket it never opened; nothing else is one.
@Suite struct TerminalURLTests {
    @Test func theAddressUnderThePointerIsFoundWhole() throws {
        let line = "Open this link in your browser https://auth.openai.com/codex/device and sign in"
        let found = try #require(TerminalURL.find(in: line, at: 40))
        #expect(found.url.absoluteString == "https://auth.openai.com/codex/device" && found.range == 31 ..< 67)
        #expect(TerminalURL.find(in: line, at: 32)?.range == 31 ..< 67 && TerminalURL.find(in: line, at: 67)?.range == 31 ..< 67)
        #expect(TerminalURL.find(in: line, at: 31) == nil && TerminalURL.find(in: line, at: 68) == nil)
    }

    @Test func theSentencesPunctuationAndAnUnopenedBracketAreNotTheAddress() {
        #expect(TerminalURL.find(in: "see https://example.com/a.", at: 6)?.url.absoluteString == "https://example.com/a")
        #expect(TerminalURL.find(in: "(at http://example.com/b)", at: 6)?.url.absoluteString == "http://example.com/b")
        #expect(TerminalURL.find(in: "https://en.wikipedia.org/wiki/Tide_(sea)!", at: 3)?.url.absoluteString == "https://en.wikipedia.org/wiki/Tide_(sea)")
        #expect(TerminalURL.find(in: "<https://example.com/c>", at: 2)?.range == 1 ..< 22)
    }

    /// An address's scheme is read in any case, as a browser reads it.
    @Test func anAddressInCapitalsIsFound() {
        #expect(TerminalURL.find(in: "see HTTPS://Example.com/x now", at: 6)?.url.absoluteString == "HTTPS://Example.com/x")
        #expect(TerminalURL.find(in: "Http://example.com", at: 1)?.range == 0 ..< 18)
    }

    /// Only the web opens: `http` and `https` in any case; never a file, a share, an app's own scheme
    /// or any of them in capitals.
    @Test func onlyTheWebOpens() throws {
        for address in ["https://example.com/a", "http://example.com", "HtTpS://example.com/b"] {
            #expect(TerminalURL.opens(try #require(URL(string: address))), "\(address)")
        }
        for address in ["file:///tmp/x", "smb://host/share", "x-sail-test://a", "FiLe:///Applications/Calculator.app", "javascript:alert(1)", "mailto:a@example.com"] {
            #expect(!TerminalURL.opens(try #require(URL(string: address))), "\(address)")
        }
    }

    @Test func nothingElseIsAnAddress() {
        #expect(TerminalURL.find(in: "src/a.ts:4 ftp://example.com example.com", at: 15) == nil)
        #expect(TerminalURL.find(in: "src/a.ts:4 ftp://example.com example.com", at: 32) == nil)
        #expect(TerminalURL.find(in: "", at: 1) == nil && TerminalURL.find(in: "https://x.y", at: 0) == nil)
    }

    /// The first `https` address a sign-in printed, as the terminal's own links read one; never
    /// a plain `http` one.
    @Test func theFirstSecureAddressIsTheSignInsLink() {
        let printed = "Opening browser to sign in…\nIf the browser didn't open, visit: \("https://claude.com/cai/oauth/authorize?code=true&state=s").\nPaste code here if prompted >"
        #expect(TerminalURL.firstSecure(in: printed) == URL(string: "https://claude.com/cai/oauth/authorize?code=true&state=s")!)
        #expect(TerminalURL.firstSecure(in: "see http://example.com then https://a.example/x") == URL(string: "https://a.example/x"))
        #expect(TerminalURL.firstSecure(in: "http://example.com only") == nil)
        #expect(TerminalURL.firstSecure(in: "https:// nothing") == nil)
    }

    /// A sign-in's link wider than the terminal is soft-wrapped over its rows and read whole from
    /// the screen's lines, never cut where a row ends; the rows' own text is unchanged.
    @Test func aLinkWrappedOverRowsIsReadWholeFromTheScreensLines() throws {
        let screen = try Screen(size: GridSize(columns: 20, rows: 6), scrollbackBytes: 0, palette: .dark)
        let link = "https://claude.com/cai/oauth/authorize?code=true&state=s"
        _ = screen.feed(Array("visit:\r\n\(link)\r\nPaste code here >".utf8))
        #expect(try TerminalURL.firstSecure(in: screen.lines()) == URL(string: link))
        #expect(try screen.lines().hasPrefix("visit:" + String(repeating: " ", count: 14) + "\n" + link))
        #expect(try screen.text().hasPrefix("visit:\nhttps://claude.com/c\nai/"))
    }
}
