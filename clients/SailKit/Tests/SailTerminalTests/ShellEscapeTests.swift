import SailTerminal
import Testing

/// A path typed at a prompt: escaped as Ghostty escapes a dropped file, and the name an item
/// dropped into a terminal is stored under.
@Suite struct ShellEscapeTests {
    @Test func aPathIsEscapedAsGhosttyEscapesIt() {
        #expect(ShellEscape.escape("/a b/c'd") == "/a\\ b/c\\'d")
        #expect(ShellEscape.escape("/x(1)/y!") == "/x\\(1\\)/y\\!")
        for special in #"\ ()[]{}<>"'`!#$&;|*?"# + "\t" {
            #expect(ShellEscape.escape("a\(special)b") == "a\\\(special)b", "\(special.debugDescription)")
        }
        #expect(ShellEscape.escape("/plain/file-1.png") == "/plain/file-1.png")
    }

    @Test func aNameIsReducedToWhatAShellReadsAsItIs() {
        #expect(UploadName.reduce("../../etc/passwd") == "..-..-etc-passwd")
        #expect(UploadName.reduce("a b(1).png") == "a-b-1-.png")
        #expect(UploadName.reduce(String(repeating: "x", count: 300)).utf8.count == 96)
        #expect(UploadName.reduce(String(repeating: "x", count: 300) + ".png") == String(repeating: "x", count: 92) + ".png", "a long name keeps its extension")
        #expect(UploadName.reduce(String(repeating: "x", count: 96)) == String(repeating: "x", count: 96))
        #expect(UploadName.reduce("." + String(repeating: "x", count: 300)).utf8.count == 96)
        #expect(UploadName.reduce("a." + String(repeating: "x", count: 300)) == "a." + String(repeating: "x", count: 94), "what is too long to be an extension is cut as a name")
        #expect(UploadName.reduce(".") == "file")
        #expect(UploadName.reduce("..") == "file")
        #expect(UploadName.reduce("\0") == "-")
        #expect(UploadName.reduce("") == "file")
        #expect(UploadName.reduce("café.png") == "caf--.png")
        #expect(UploadName.reduce("a/b") == "a-b")
    }
}
