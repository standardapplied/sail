import SailSurface
import Testing

@Suite struct PasteTests {
    private let shot = PastedFile(path: "/Users/ada/Desktop/shot one.png", size: 412_000)

    /// Scenario 14: the first flavour the writer listed decides, here and on a runner.
    @Test func theFirstFlavourTheWriterListedDecides() {
        for place in [PastePlace.thisMac, .remote] {
            #expect(PasteContent.classify(types: [.image], place: place) == .image)
            #expect(PasteContent.classify(types: [.text, .image], place: place) == .text)
            #expect(PasteContent.classify(types: [.other, .image, .text], place: place) == .image)
            #expect(PasteContent.classify(types: [.richText], place: place) == .plainText)
            #expect(PasteContent.classify(types: [.other], place: place) == .nothing)
            #expect(PasteContent.classify(types: [], place: place) == .nothing)
        }
        #expect(PasteContent.classify(types: [.files([shot]), .text], place: .thisMac) == .paths("/Users/ada/Desktop/shot\\ one.png "))
        #expect(PasteContent.classify(types: [.files([shot]), .text], place: .remote) == .upload([shot]))
    }

    @Test func aPasteHoldsAtMost32FilesAnd256MBAndNoFolderGoesToARunner() {
        let many = [PastedFile](repeating: shot, count: 33)
        for place in [PastePlace.thisMac, .remote] {
            #expect(PasteContent.classify(types: [.files(many)], place: place) == .refused(.tooMany(count: 33)))
            #expect(PasteContent.classify(types: [.files(Array(many.prefix(32)))], place: place) != .refused(.tooMany(count: 32)))
        }
        let heavy = [PastedFile](repeating: PastedFile(path: "/a", size: 64 << 20), count: 5)
        #expect(PasteContent.classify(types: [.files(heavy)], place: .remote) == .refused(.tooLarge(bytes: 320 << 20)))
        let folder = PastedFile(path: "/Users/ada/src", size: 0)
        #expect(PasteContent.classify(types: [.files([shot, folder])], place: .remote) == .upload([shot, folder]))
        #expect(PasteContent.classify(types: [.files([folder])], place: .thisMac) == .paths("/Users/ada/src "))
        #expect(PasteRefusal.tooMany(count: 33).sentence == "At most 32 items are uploaded at once; these are 33.")
        #expect(PasteRefusal.tooLarge(bytes: 320 << 20).sentence == "At most 256 MB are uploaded at once; this is 320 MB.")
    }

    @Test func aPasteboardTypeNamesItsFlavour() {
        #expect(PasteFlavor(type: "public.utf8-plain-text") == .text)
        #expect(PasteFlavor(type: "public.file-url") == .files([]))
        #expect(["public.png", "public.tiff", "public.jpeg", "public.heic"].map(PasteFlavor.init(type:)) == [.image, .image, .image, .image])
        #expect(PasteFlavor(type: "public.rtf") == .richText)
        #expect(PasteFlavor(type: "com.apple.flat-rtfd") == .other)
    }
}
