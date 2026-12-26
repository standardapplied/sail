import Foundation
import SailAPI
import SailDesign
import SailPanels
import UIKit

/// A thing referred to from the composer's words (WIRE.md 4zg): the reference sent beside the text, and the glyph of its kind that
/// stands before its label in the words. In the field it is one unit, as a mention is: its glyph (an attachment, a character of its
/// own) and its label, which is all the sent words say of it.
public struct ComposerReference: Equatable, Sendable {
    public let ref: MessageRef
    public let symbol: Symbol

    public init(ref: MessageRef, symbol: Symbol) {
        self.ref = MessageRef(kind: ref.kind, id: ref.id, label: ReferenceListing.label(ref.label ?? ref.id))
        self.symbol = symbol
    }

    /// The option `option` of the `@` list, as picked.
    public init(_ option: ReferenceOption) {
        let symbol: Symbol = if let kind = option.artifactKind { ArtifactGlyph.symbol(kind) } else { ArtifactGlyph.symbol(option.ref.kind) }
        self.init(ref: option.ref, symbol: symbol)
    }

    /// The words it stands as in the field and in what is sent.
    public var label: String {
        ref.label ?? ref.id
    }

    /// What VoiceOver says of it: its words, then its kind ("Northwind Q4 board model, artifact").
    public var spoken: String {
        label + ", " + ReferenceWords.kind(ref.kind)
    }

    /// What the field holds for it: the glyph's character, a narrow space that holds it to its label, then the label with its spaces
    /// unbreaking, so the unit wraps as one word (only a label longer than a line breaks within it).
    var shown: String {
        "\u{FFFC}\u{202F}" + label.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// Two references to one thing are one, however they are labelled.
    func same(as other: Self) -> Bool {
        ref.kind == other.ref.kind && ref.id == other.ref.id
    }

    /// `references` in order, each thing once, the first standing kept, at most ``MessageRef/most``: what a send carries.
    static func sent(_ references: [Self]) -> [MessageRef] {
        var kept: [Self] = []
        for reference in references where !kept.contains(where: { $0.same(as: reference) }) { kept.append(reference) }
        return kept.prefix(MessageRef.most).map(\.ref)
    }
}

/// A reference's glyph in the field: a symbol drawn in the words' quiet ink, as tall as their capitals, standing on their middle. Its
/// image is made by the dress (``ComposerDress``), for the look and the type size in force.
final class ReferenceGlyph: NSTextAttachment {
    let symbol: Symbol

    init(_ symbol: Symbol) {
        self.symbol = symbol
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}
