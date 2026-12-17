@testable import SailShell
import SailLook
import Testing

/// Where a file stands beside the Files' tree, and where a drop in the Files' column goes: one rule for every place the Files show.
@MainActor struct FilesColumnTests {
    @Test func aFileStandsBesideTheTreeAtItsChosenWidthWhereTheSurfaceKeepsItsLeast() {
        #expect(FilesColumn.fileWidth(room: 1200, least: 360, chosen: 560) == 560)
        #expect(FilesColumn.fileWidth(room: 1200, least: 360, chosen: 700) == 700)
        // The surface keeps its least: the file gives way first, down to its own least.
        #expect(FilesColumn.fileWidth(room: 800, least: 360, chosen: 560) == 440)
        #expect(FilesColumn.fileWidth(room: 680, least: 360, chosen: 560) == 320)
    }

    @Test func whereTheRoomHoldsLessThanBothLeastsTheFileCoversTheTree() {
        #expect(FilesColumn.fileWidth(room: 679, least: 360, chosen: 560) == nil)
        #expect(FilesColumn.fileWidth(room: 0, least: 360, chosen: 560) == nil)
    }

    @Test func aChosenWidthIsKeptWithinTheFilesOwn() {
        #expect(FilesColumn.fileWidth(room: 4000, least: 360, chosen: 100) == FilesColumn.file.least)
        #expect(FilesColumn.fileWidth(room: 4000, least: 360, chosen: 9000) == FilesColumn.file.most)
    }

    /// In Terminals the terminal keeps its least beside the tree and a file: the file takes what is left past it, up to its chosen
    /// width; too little room, and the file covers the tree; too little for the tree too, and the Files float.
    @Test func terminalsLayAFileBesideTheTreeByTheSameRule() {
        let tree = ThreadDrawers.files.standard, least = ThreadDrawers.terminal.least
        #expect(TerminalsView.filesLaid(width: 2000, chosen: tree, file: 560) == TerminalsView.FilesLaid(width: tree + 560, floats: false, file: 560))
        #expect(TerminalsView.filesLaid(width: tree + least + 400, chosen: tree, file: 560) == TerminalsView.FilesLaid(width: tree + 400, floats: false, file: 400))
        #expect(TerminalsView.filesLaid(width: tree + least + 319, chosen: tree, file: 560) == TerminalsView.FilesLaid(width: tree, floats: false))
        #expect(TerminalsView.filesLaid(width: 2000, chosen: tree) == TerminalsView.FilesLaid(width: tree, floats: false))
        #expect(TerminalsView.filesLaid(width: 500, chosen: tree, file: 560).floats)
    }

    @Test func aDropOverAFolderRowGoesIntoThatFolder() {
        #expect(FilesColumn.dropInto(over: .folder("src"), blocked: false) == "src")
    }

    @Test func aDropAnywhereElseGoesIntoTheFolderShown() {
        #expect(FilesColumn.dropInto(over: .file, blocked: false) == "")
        #expect(FilesColumn.dropInto(over: .elsewhere, blocked: false) == "")
    }

    @Test func aDropOverANoteOrWhileSomethingStandsInTheWayGoesNowhere() {
        #expect(FilesColumn.dropInto(over: .note, blocked: false) == nil)
        for over: FilesColumn.Over in [.folder("src"), .file, .elsewhere, .note] {
            #expect(FilesColumn.dropInto(over: over, blocked: true) == nil)
        }
    }
}
