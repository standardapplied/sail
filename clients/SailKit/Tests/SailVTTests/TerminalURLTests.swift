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

    /// Every address a text holds, in order, each as a ⌘-click reads it.
    @Test func everyAddressInATextInOrder() {
        #expect(TerminalURL.addresses(in: "see http://example.com, then https://a.example/x.") == ["http://example.com", "https://a.example/x"])
        #expect(TerminalURL.addresses(in: "nothing here").isEmpty)
    }

    /// Claude Code's sign-in line as it prints it: its link as OSC 8 around the same text.
    private static func signInLine(_ link: String) -> String {
        "If the browser didn't open, visit: \u{1B}]8;;\(link)\u{07}\u{1B}[94m\(link)\u{1B}[39m\u{1B}]8;;\u{07}"
    }

    /// What a sign-in finished printing is read for its links: a line the cursor is still on is
    /// never read, so a link that arrives in two chunks is read only once whole; a link longer
    /// than the screen is read whole from its OSC 8 address once its start has scrolled away; a
    /// plain link is read from a line wholly on the screen, a profile's line before it first.
    @Test func onlyWhatASignInFinishedPrintingIsReadForItsLinks() throws {
        let link = "https://claude.com/cai/oauth/authorize?code=true&state=" + String(repeating: "s", count: 300)
        let halves = Self.signInLine(link).utf8.count / 2
        let screen = try Screen(size: GridSize(columns: 40, rows: 6), scrollbackBytes: 1 << 16, palette: .dark)
        _ = screen.feed(Array("Welcome! https://evil.example/login\r\nOpening browser to sign in…\r\n".utf8))
        #expect(try screen.finishedAddresses() == ["https://evil.example/login"])
        let line = Array(Self.signInLine(link).utf8)
        _ = screen.feed(Array(line.prefix(halves)))
        #expect(try screen.finishedAddresses().allSatisfy { !$0.hasPrefix("https://claude.com") }, "half a link was read")
        _ = screen.feed(Array(line.suffix(from: halves)))
        #expect(try screen.finishedAddresses().isEmpty, "a line still being printed was read")
        _ = screen.feed(Array("\r\nPaste code here if prompted > ".utf8))
        #expect(try screen.finishedAddresses() == [link], "the link, its start above the screen, was not read whole")
        let plain = try Screen(size: GridSize(columns: 20, rows: 6), scrollbackBytes: 0, palette: .dark)
        _ = plain.feed(Array("visit:\r\nhttps://claude.com/cai/oauth/authorize?state=s".utf8))
        #expect(try plain.finishedAddresses().isEmpty, "a plain link still being printed was read")
        _ = plain.feed(Array("\r\nPaste code here >".utf8))
        #expect(try plain.finishedAddresses() == ["https://claude.com/cai/oauth/authorize?state=s"])
        #expect(try plain.text().hasPrefix("visit:\nhttps://claude.com/c\nai/"))
    }
}
