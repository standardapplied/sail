import AppKit
import SailAPI
import SailControls
import SailLook

/// REPOSITORIES and SIZE as New Project and Change Environment draw them in a sheet's body, from ``RepositoriesAndSize``:
/// a row each of the URL and the folder it is cloned to under `~/workspace/`, in mono and left to right as paths read in any
/// language, with × to remove it, and Add Repository; then Small to Custom, Custom's three fields under it, and the size said.
/// The server's refusal of a field stands under it. An edit is handed to its sheet (``onEdit``), which applies it to its model
/// and draws again, and Return and Escape in a field are the sheet's (``onCommand``); the fields hold no state of their own.
/// Every frame is set by its sheet's layout, mirrored right to left.
@MainActor
package final class RepositoryRows: NSObject, NSTextFieldDelegate {
    static let inner = Look.Space.s, rowGap = Look.Space.s, sizesHeight = ButtonSize.small.height
    /// A column narrower than this puts each path under its URL.
    static let sideBySide = 480.0

    /// An edit of the repositories or the size, which the sheet applies to its model before it draws again.
    var onEdit: @MainActor ((inout RepositoriesAndSize) -> Void) -> Void = { _ in }
    /// A command in one of its fields, Return or Escape, handed to the sheet: whether the sheet took it.
    var onCommand: @MainActor (Selector) -> Bool = { _ in false }

    var look: Look {
        didSet {
            for view in urls + paths + custom.map(\.field) { view.look = look }
            for button in removes { button.look = look }
            addRepo.look = look
            sizes.look = look
        }
    }

    package private(set) var urls: [SailTextField] = []
    package private(set) var paths: [SailTextField] = []
    package private(set) var removes: [SailButton] = []
    package let addRepo: LinkButton
    package let sizes: Segments<RepositoriesAndSize.Size>
    package let custom: [(part: RepositoriesAndSize.Part, field: SailTextField)]
    private let reposLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let sizeHelp = NSTextField(wrappingLabelWithString: "")
    private unowned let body: NSView
    private let mono: LabelFont
    private let direction: NSUserInterfaceLayoutDirection

    /// The fields in `body`.
    init(in body: NSView, direction: NSUserInterfaceLayoutDirection, look: Look, mono: LabelFont) {
        self.body = body
        self.direction = direction
        self.look = look
        self.mono = mono
        addRepo = LinkButton("Add repository", look: look, target: nil, action: nil)
        sizes = Segments(RepositoriesAndSize.Size.allCases, chosen: .medium, height: Self.sizesHeight, look: look, said: \.rawValue)
        custom = [(RepositoriesAndSize.Part.cores, "Cores"), (.memory, "Memory (GB)"), (.disk, "Disk (GB)")].map { part, label in
            (part: part, field: SailTextField(label: label, placeholder: "", look: look, mono: mono))
        }
        super.init()
        addRepo.target = self
        addRepo.action = #selector(addRepository(_:))
        sizes.onChoose = { [weak self] size in self?.onEdit { $0.choose(size) } }
        for view in [reposLabel, addRepo, sizeLabel, sizes, sizeHelp] + custom.map(\.field) as [NSView] {
            view.userInterfaceLayoutDirection = direction
            body.addSubview(view)
        }
        for (_, field) in custom { field.field.delegate = self }
    }

    /// REPOSITORIES at `y`: a row each, the URL and its folder side by side where the column is wide enough and the folder under
    /// the URL where it is not, × at the row's end; then Add Repository. Where it ends.
    func repositories(_ model: RepositoriesAndSize, x: Double, y: Double, width: Double, layout: SheetLayout) -> Double {
        reposLabel.attributedStringValue = layout.eyebrow("Repositories", mono: mono)
        var y = layout.place(reposLabel, x: x, y: y, width: width) + Self.inner
        syncRows(model.repos.count)
        let remove = Double(removes.first?.intrinsicContentSize.width ?? 0), lead = width - remove - Self.rowGap
        let wide = width >= Self.sideBySide, urlWidth = wide ? ((lead - Self.rowGap) * 1.35 / 2.35).rounded() : lead
        for (at, repo) in model.repos.enumerated() {
            if urls[at].field.stringValue != repo.url { urls[at].field.stringValue = repo.url }
            if paths[at].field.stringValue != repo.path { paths[at].field.stringValue = repo.path }
            (urls[at].error, urls[at].remedy) = (model.urlsRefused[at]?.said, model.urlsRefused[at]?.remedy)
            (paths[at].error, paths[at].remedy) = (model.pathsRefused[at]?.said, model.pathsRefused[at]?.remedy)
            let top = y
            y = layout.place(urls[at], x: x, y: y, width: urlWidth)
            let pathX = wide ? x + urlWidth + Self.rowGap : x, pathTop = wide ? top : y + Self.rowGap
            y = max(y, layout.place(paths[at], x: pathX, y: pathTop, width: wide ? lead - urlWidth - Self.rowGap : lead))
            let size = removes[at].intrinsicContentSize
            let box = NSRect(x: x + width - Double(size.width), y: top + (FieldSize.regular.height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
            removes[at].frame = layout.mirrored(box).insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
            y += wide ? Self.rowGap : SheetMeasure.gap
        }
        let link = addRepo.intrinsicContentSize
        addRepo.frame = layout.mirrored(NSRect(x: x, y: y, width: Double(link.width), height: Double(link.height)))
        return y + Double(link.height)
    }

    /// A URL field, a path field and × for each repository, made or dropped as the rows change.
    private func syncRows(_ count: Int) {
        while urls.count < count {
            let url = SailTextField(label: nil, placeholder: "github.com/acme/app", look: look, mono: mono)
            let path = SailTextField(label: nil, placeholder: "", look: look, mono: mono)
            path.prefix = RepositoriesAndSize.folder
            let remove = SailButton(icon: .close, label: "Remove repository", kind: .quiet, size: .small, look: look, target: self, action: #selector(removeRepository(_:)))
            for field in [url, path] {
                field.userInterfaceLayoutDirection = .leftToRight
                field.field.font = mono.font(.code) as NSFont
                field.field.delegate = self
            }
            remove.userInterfaceLayoutDirection = direction
            for view in [url, path, remove] as [NSView] {
                body.addSubview(view)
            }
            urls.append(url)
            paths.append(path)
            removes.append(remove)
        }
        while urls.count > count {
            for view in [urls.removeLast(), paths.removeLast(), removes.removeLast()] as [NSView] {
                view.removeFromSuperview()
            }
        }
    }

    /// SIZE at `y`: the four sizes, Custom's three fields when it is chosen, and the help naming the size. Where it ends.
    func size(_ model: RepositoriesAndSize, x: Double, y: Double, width: Double, layout: SheetLayout) -> Double {
        sizeLabel.attributedStringValue = layout.eyebrow("Size", mono: mono)
        var y = layout.place(sizeLabel, x: x, y: y, width: width) + Self.inner
        sizes.chosen = model.size
        sizes.frame = layout.mirrored(NSRect(x: x, y: y, width: width, height: Self.sizesHeight))
        y += Self.sizesHeight + Self.inner
        let customised = model.size == .custom, third = ((width - 2 * Self.rowGap) / 3).rounded(.down)
        var bottom = y
        for (at, (part, field)) in custom.enumerated() {
            field.isHidden = !customised
            guard customised else { continue }
            if field.field.stringValue != model.custom[part] { field.field.stringValue = model.custom[part] ?? "" }
            (field.error, field.remedy) = (model.customRefused[part]?.said, model.customRefused[part]?.remedy)
            bottom = max(bottom, layout.place(field, x: x + Double(at) * (third + Self.rowGap), y: y, width: third))
        }
        y = customised ? bottom + Self.inner : y
        sizeHelp.attributedStringValue = layout.text(model.sizeHelp, .small, look.textTertiary, wraps: true)
        return layout.place(sizeHelp, x: x, y: y, width: width)
    }

    /// Every field and control acts, or none does while a send is under way.
    func enable(_ acts: Bool) {
        for field in urls + paths + custom.map(\.field) {
            field.isEnabled = acts
        }
        for control in removes as [NSControl] + [addRepo] {
            control.isEnabled = acts
        }
        sizes.isEnabled = acts
    }

    /// What Tab moves through, in order: each repository's URL and path, then Add Repository; Custom's fields while shown.
    func keys(_ model: RepositoriesAndSize) -> (repositories: [NSView], custom: [NSView]) {
        (zip(urls, paths).flatMap { [$0.field, $1.field] as [NSView] } + [addRepo], model.size == .custom ? custom.map { $0.field.field } : [])
    }

    /// A field's typing handed to the sheet as the edit it is.
    package func controlTextDidChange(_ note: Notification) {
        guard let changed = note.object as? NSTextField else { return }
        let typed = changed.stringValue
        if let row = urls.firstIndex(where: { $0.field === changed }) {
            onEdit { $0.typeURL(typed, row: row) }
        } else if let row = paths.firstIndex(where: { $0.field === changed }) {
            onEdit { $0.typePath(typed, row: row) }
        } else if let part = custom.first(where: { $0.field.field === changed })?.part {
            onEdit { $0.typeCustom(part, typed) }
        }
    }

    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        onCommand(selector)
    }

    /// The field the first refusal stands under, the paths' before the URLs' and Custom's: where the keys go after one.
    func refused(_ model: RepositoriesAndSize) -> NSView? {
        if let row = (Array(model.pathsRefused.keys) + Array(model.urlsRefused.keys)).min() {
            return model.pathsRefused[row] != nil ? paths[row].field : urls[row].field
        }
        return custom.first { model.customRefused[$0.part] != nil }?.field.field
    }

    @objc private func addRepository(_: Any?) {
        onEdit { $0.addRepo() }
        if let url = urls.last { body.window?.makeFirstResponder(url.field) }
    }

    @objc private func removeRepository(_ sender: Any?) {
        guard let button = sender as? SailButton, let row = removes.firstIndex(where: { $0 === button }) else { return }
        onEdit { $0.removeRepo(row) }
    }
}
