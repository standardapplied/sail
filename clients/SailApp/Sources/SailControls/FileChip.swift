import AppKit
import ImageIO
import SailLook

/// A file as a chip (file-drop C1): an image's thumbnail or a file's mark, its name over one quiet
/// line (its size, how far its upload is, why it was refused, in the error ink), an action in
/// words where it offers one, × where it can be removed, and its upload's progress along its foot
/// in the accent. Mirrored right to left.
public final class FileChip: NSView {
    public struct Content: Equatable {
        public var name: String
        public var detail: String?
        /// The detail says what went wrong.
        public var wrong: Bool
        public var progress: Double?
        public var action: String?
        public var removes: Bool
        /// Where the file is on this Mac, for its thumbnail when it is an image.
        public var source: String?
        public var folder: Bool

        public init(name: String, detail: String? = nil, wrong: Bool = false, progress: Double? = nil, action: String? = nil, removes: Bool = false, source: String? = nil, folder: Bool = false) {
            self.name = name
            self.detail = detail
            self.wrong = wrong
            self.progress = progress
            self.action = action
            self.removes = removes
            self.source = source
            self.folder = folder
        }
    }

    public private(set) var content: Content
    public let name = NSTextField(labelWithString: "")
    public let detail = NSTextField(labelWithString: "")
    public let action: LinkButton
    public let remove: SailButton
    public private(set) var thumbnail: NSImage?
    public var onAction: @MainActor () -> Void = {}
    public var onRemove: @MainActor () -> Void = {}
    private let look: Look

    public init(_ content: Content, look: Look) {
        self.content = content
        self.look = look
        action = LinkButton("", look: look, target: nil, action: nil)
        remove = SailButton(icon: .close, label: "Remove", size: .row, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        name.font = .interface(.small)
        name.textColor = NSColor(look.text)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = .interface(.small)
        detail.lineBreakMode = .byTruncatingTail
        action.target = self
        action.action = #selector(acted)
        remove.target = self
        remove.action = #selector(removed)
        [name, detail, action, remove].forEach(addSubview)
        thumbnail = content.source.flatMap(Self.thumbnail)
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Shows `content` in place; its thumbnail is read again only for another file.
    public func show(_ content: Content) {
        guard content != self.content else { return }
        if content.source != self.content.source { thumbnail = content.source.flatMap(Self.thumbnail) }
        self.content = content
        show()
    }

    private func show() {
        name.stringValue = content.name
        detail.stringValue = content.detail ?? ""
        detail.textColor = NSColor(content.wrong ? Tint(look.error) : look.textTertiary)
        detail.isHidden = content.detail == nil
        action.title = content.action ?? ""
        action.isHidden = content.action == nil
        remove.isHidden = !content.removes
        needsLayout = true
        needsDisplay = true
    }

    /// An image's thumbnail read small from the file at `path`; nil for what is no image.
    public static func thumbnail(_ path: String) -> NSImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4 * FileChipMeasure.thumb] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// What stands where a thumbnail would for what is no image: a folder, or a sheet; never the
    /// glyph of an action.
    public var mark: LineIcon? {
        thumbnail == nil ? (content.folder ? .folder : .file) : nil
    }

    private var controls: Double {
        (action.isHidden ? 0 : FileChipMeasure.gap + Double(action.intrinsicContentSize.width)) + (remove.isHidden ? 0 : FileChipMeasure.gap + Double(remove.intrinsicContentSize.width))
    }

    private var lead: Double {
        FileChipMeasure.pad.start + FileChipMeasure.thumb + FileChipMeasure.gap
    }

    /// How wide it is given `most`: as wide as its words, up to the widest chip, or up to `most`
    /// while it says what went wrong, so the sentence is read.
    public func width(in most: Double) -> Double {
        let words = max(Double(name.intrinsicContentSize.width), detail.isHidden ? 0 : Double(detail.intrinsicContentSize.width))
        let whole = (lead + words + controls + FileChipMeasure.pad.end).rounded(.up)
        return min(most, content.wrong ? whole : min(whole, FileChipMeasure.widest))
    }

    /// Lays `chips` out in rows `width` wide, each as wide as it asks, wrapping, from the leading
    /// side: the height they take.
    public static func flow(_ chips: [FileChip], width: Double, rightToLeft: Bool) -> Double {
        var x = 0.0, y = 0.0
        for chip in chips {
            let wide = chip.width(in: width)
            if x > 0, x + wide > width {
                x = 0
                y += FileChipMeasure.height + FileChipMeasure.gap
            }
            chip.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            chip.frame = NSRect(x: rightToLeft ? width - x - wide : x, y: y, width: wide, height: FileChipMeasure.height)
            x += wide + FileChipMeasure.gap
        }
        return chips.isEmpty ? 0 : y + FileChipMeasure.height
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, given from the leading side, where it stands in this direction.
    private func sided(_ rect: NSRect) -> NSRect {
        rightToLeft ? NSRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        var end = Double(bounds.width) - FileChipMeasure.pad.end
        for control in [remove, action] as [NSView] where !control.isHidden {
            let size = control.intrinsicContentSize
            end -= Double(size.width)
            control.frame = control.frame(forAlignmentRect: sided(NSRect(x: end, y: (FileChipMeasure.height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))))
            end -= FileChipMeasure.gap
        }
        let wide = max(0, end - lead), nameHeight = Double(name.intrinsicContentSize.height), detailHeight = detail.isHidden ? 0 : Double(detail.intrinsicContentSize.height)
        let top = (FileChipMeasure.height - nameHeight - detailHeight) / 2
        name.frame = name.frame(forAlignmentRect: sided(NSRect(x: lead, y: top, width: wide, height: nameHeight)))
        detail.frame = detail.frame(forAlignmentRect: sided(NSRect(x: lead, y: top + nameHeight, width: wide, height: detailHeight)))
        detail.tip = Double(detail.intrinsicContentSize.width) > wide ? content.detail : nil
    }

    override public func draw(_: NSRect) {
        Draw.box(bounds, radius: Look.Corner.control, fill: Tint(look.canvas), edge: look.separator)
        let tile = sided(NSRect(x: FileChipMeasure.pad.start, y: FileChipMeasure.pad.start, width: FileChipMeasure.thumb, height: FileChipMeasure.thumb))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: tile, xRadius: FileChipMeasure.thumbCorner, yRadius: FileChipMeasure.thumbCorner).addClip()
        if let thumbnail {
            let scale = max(tile.width / thumbnail.size.width, tile.height / thumbnail.size.height)
            let size = NSSize(width: thumbnail.size.width * scale, height: thumbnail.size.height * scale)
            thumbnail.draw(in: NSRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let mark {
            NSColor(look.fillHover).setFill()
            tile.fill()
            Draw.icon(mark, in: tile.insetBy(dx: (tile.width - ButtonSize.icon) / 2, dy: (tile.height - ButtonSize.icon) / 2), ink: look.textSecondary)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let progress = content.progress else { return }
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.control, yRadius: Look.Corner.control).addClip()
        NSColor(Tint(look.accent)).setFill()
        sided(NSRect(x: 0, y: FileChipMeasure.height - FileChipMeasure.progress, width: Double(bounds.width) * min(max(progress, 0), 1), height: FileChipMeasure.progress)).fill()
    }

    @objc private func acted() {
        onAction()
    }

    @objc private func removed() {
        onRemove()
    }
}
