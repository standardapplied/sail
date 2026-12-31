# Building the Sail Mac app's look

The contract is `sail-plan/DESIGN-SYSTEM.md`, approved by the owner on 15 Dec 2026, and its rendering
`sail-plan/design/gallery/index.html`. Where this note or a code comment disagrees with it, it wins and the other is
corrected. This note says only where the contract lives in code, how to use the kit, and what the lint holds.

## Hybrid

AppKit owns the application, the window (its title bar, the band as its toolbar), the main menu and the keys, and the
views that are AppKit's by nature (the terminal, the file editor, a message's text) and the panes that stand today,
hosted in SwiftUI. New product UI is SwiftUI over `@Observable` models, built from the kit. A SwiftUI view uses SwiftUI's
own right to left, Reduce Motion, focus and VoiceOver, and names every control the drive presses by an accessibility
identifier (`ShellIDs`).

There are two windows. The main one is the shell: the rail, a side panel and the main surface. Settings (`SettingsWindow`, ⌘,) is the
other, and the company's pages (`ConfigurePage`) and the person's Account are its alone: no place of the main window is one
(`WindowPlace`), and every way to one opens it there (`settings.show(ConfigurePlace(.agents, open: .row(id)))`). Where it stands is
`ConfigureModel`'s, its history, its sidebar and what its pages hold `SettingsModel`'s, and the window, its sheets and its closing
`SettingsWindow`'s. A page's head is its top bar, so `PageHead` carries Back and Forward there (`\.pagePlaces`); a new page of it is
a case of `ConfigurePage` and its view in `ConfigurePageView`. What would lose something typed as Settings closes, the person signs
out or the app quits is asked through `ConfigureModel.leave(then:otherwise:)`, never beside it.

## Where things are

| What | File |
|---|---|
| Colour tokens, both looks, Increase Contrast; corners, spacing, sizes, durations, the mechanical curve, shadows | `SailKit/Sources/SailDesign/Look.swift` |
| Type styles (`display` serif; `title`, `heading` as `labelStrong`, `body`, `label` 500, `small`, `rail-label`; mono `eyebrow`, `code`, `key`) | `SailKit/Sources/SailDesign/TextStyle.swift` |
| A control's paint in a state: `ButtonPaint`, `FieldPaint`, `Halo`, sizes | `SailKit/Sources/SailDesign/Controls.swift` |
| The kit's pure models: `MenuPlacement`, `MenuKeys`, `TabsKeys`, `RowLook`, `RowBlock`, the measures, `KitIcon` and the one list of SF Symbols (`Symbol`) | `SailKit/Sources/SailDesign/Kit/` |
| Tokens as SwiftUI takes them (`Color(_:)`, `Font.interface(_:)`, `\.look`, `\.mono`, `\.serif`) and as AppKit does (`NSColor(_:)`, `NSFont.interface(_:)`) | `SailApp/Sources/SailLook/` |
| The SwiftUI kit, one type a component under `Kit` | `SailApp/Sources/SailControls/Kit/` |
| The AppKit controls the hosted panes still use (`SailButton`, `SailTextField`, `Picker`, `Popover`, `Segments`, `SailList`, the tooltip's card) | `SailApp/Sources/SailControls/` |
| The kit's sheet: a page a component section of the gallery | `SailApp/Sources/SailKitSheet/` |

`Look` keeps the app's token names; the design's name is in each one's note (`surface` is `main`, `surfacePop` is
`raised`, `fillChosen` is `selected`, `separatorStrong` is `line-2`, `error` is `danger`, and so on). The focus is the
accent (`look.focus`), its soft halo `look.focusSoft`. There is no link colour: a link is `text` with a
`separatorDashed` underline.

## Using the kit

A screen composes the kit and adds no colour, size, corner, font or control of its own.

- `Kit.Button(title, kind:, size:, icon:, shortcut:, chevron:, busy:, role:)`; `SailButtonStyle` is its paint for a plain
  `Button` that needs it.
- `Kit.IconButton(icon, tip:, shortcut:, size: .row / .bar / .rail, on:, offBecause:)`: the tooltip is required.
- `.tip(words, key:, beside:)` is the one tooltip; it shows the app's card (`Tooltip.swift`), the same an AppKit view's
  `view.tip` shows.
- `Kit.Tabs`, `Kit.Segmented` (a setting's value only), `Kit.TextField`, `Kit.SearchField`, `Kit.RenameField`.
- A form is a page over its list, never a sheet: `FormPage(title, crumb:, parent:, acts: FormActs(primary, busy:, enabled:, cancel:, submit:, cancelled:), refusal:)`
  holds `Kit.FormSection`s of fields in a column `FormMeasure.column` wide. A field is `Kit.TextField`, `Kit.TextArea` (many lines, 5 to 12, then it
  scrolls; with `fills:` on a `FormPage(fills: true)`, the one text that is its form's main thing takes the height the page has left), or any control in a `Kit.FormField(label, helper:, error:, remedy:)`: `Kit.Select` (one of many, the kit's menu under a secondary button),
  `Kit.Segmented` (one of 2 to 4), `Kit.Switch` (on or off, ink). `Kit.SecretRow(label, value:, shown:)` shows words to copy once: a secret is drawn as
  `shown` (the kit's `FormWords.masked`), never whole, and cannot be selected, so Copy is the only way out of it; `CredentialCopy` puts a credential on the
  pasteboard concealed and transient. A refusal that names a field is that field's `error:`; one that names none is the page's `refusal:`. In Configure a
  form's model is a `ConfigureForm` (`busy`, `leaving`, `back`, `submit()`, `discard()`), opened with `configure.open(.new)`, `.edit(id)`, `.adding(id)` (a new thing of what
  a catalog names) or `.setup(provider)` (a provider's OAuth app), named by
  `ConfigurePages.form(of:_:)`, and ended with `configure.finish(showing:)`; `ConfigureModel` asks before one with something to lose is left, and
  `ConfigureHost` gives it its keys (the registry's `submitForm` and `save`, and Escape). Escape, Cancel and the crumb of the row an edit is of
  (`configure.editing(name)`, the form page's `parent:`, so its head reads `Agents › Deal Desk › Edit`) all go where the form says back is
  (`configure.back()`): the row's page from an edit, the list from a new form; the page's own crumb is `configure.crumb`. A list's one add button is
  `ConfigurePages.adds(_:)`. Every model of Configure asks through the one `ConfigureAsker` it is made with; an answer still on its way is checked
  against a `ConfigureHold` (`mine()`), and a row's page destroys through `ConfigureDestroy`. A row's page draws its read with `OpenedRead` and its
  facts with `FactRows`.
- `.kitMenu(isPresented:from:items:head:choose:)`, `.kitContextMenu(items:choose:)`; `MenuPresenter` opens the same
  menu from AppKit. Items are `MenuItem`s (`.row(MenuChoice)`, `.head`, `.separator`); placement is `MenuPlacement`.
- `Kit.ListRow` (in the main surface also `more:`, its lines past the detail, and `button:`, a word it offers at its end), `Kit.Section`, `Kit.GroupHead` (the head of a short group that never folds), `Kit.SubHead`, `Kit.PanelTitleRow`, `Kit.PanelLine` (a panel's one quiet line under its
  title), `Kit.RowNote` (`Show N more`, a list's loading or failure at a row's title column), `Kit.Count`, `Kit.Badge` and
  `.kitBadge(count)` (the rail's badge at its place), `Kit.StatusGlyph`, `Kit.Card`, `Kit.EmptyState`, `Kit.Banner`,
  `Kit.InlineError`, `Kit.Avatar`, `Kit.CompanyTile`, `Kit.Pressed` (an avatar or a tile that opens something), `Kit.Toast`,
  `Hairline`.
- `Kit.HeaderBar` (the main surface's one 44 pt header row) and `Kit.PlaceLine` (its place: glyph, `# channel` button, `›`,
  title, secondary line, mark). An AppKit pane hosts it at its top (`PlaceHeaders.swift`).
- `MenuPresenter.shown` is the menu showing now, which the drive reads and picks from.
- `TileStyle` is the one hover, chosen and pressed tile; `listKeys` and `foldKeys` walk a list with the keys.

Every component reads `\.kitShows`, the state the kit's sheet shows it in; the app never sets it.

## Motion and loading

The contract is `sail-plan/DESIGN-SYSTEM.md` sections 3.6 and 3.7. A screen names no curve and reads no Reduce Motion: it asks
the kit, which reads the setting in one place (`Motion.shared.reduced`, observable, so SwiftUI follows it live as AppKit's
controls do on `Motion.changed`).

- `KitMotion` (SwiftUI): `enter(step)` and `leave(step)` are fades (mechanical in, linear out), the same with motion reduced;
  `move(step)` is for what travels, turns or resizes and is nil with motion reduced; `leaving(on)` is a hover's or a press's
  fill leaving; `turn` and `loop(step)` are a spinner's and a pulse's, nil with motion reduced. `Motion` (AppKit) has the same
  curves for Core Animation (`mechanical`, `linear`, `breathe`, `draw`), `fade(_:to:over:)`, `redraw(_:leaving:)` for a
  self-drawn control's fill leaving, and a pane's `Leg`.
- One spinner: `Kit.Spinner` and `Kit.BusyMark` (SwiftUI), `Spinner` and a busy `SailButton` (AppKit) draw `SpinnerShape`.
  Each shows nothing for 150 ms, and turns only while its window is seen.
- A region's wait: `Kit.Loader` with `SkeletonRow`s; AppKit's `Skeleton` bars with a `SlowLine` under them. Content takes its
  place with `.transition(Kit.arrival(shown))`, or `Motion.arrive(content, after: loader, shown:)` in AppKit.
- A wait that owns a whole surface (a launch; a computer, sandbox or template starting): `Kit.MarkLoader(starting, waitsOn:,
  identifier:)`, AppKit's `MarkLoader`. `Kit.Mark(.still / .drawing, said:)` is Sail's mark in SwiftUI. Never for a list, a
  page or a button.
- A terminal waiting on its ticket, before its pane is made: `TerminalWait`, the pane's own cover (`TerminalCover`) standing
  alone; the pane that comes goes on from what it said (`carryCover(on:)`). A files tree not yet listed, or a file not yet read:
  `FilesSkeleton` (`.tree`, `.text`), which a panel made after its ticket's wait goes on from (`carry(on:)`).
- An AppKit card or banner that comes or goes where it is seen: `Motion.come(view, over:)` fades it in; `Motion.go(view, over:)`
  leaves a still of it fading in its place while the view itself goes at once, so nothing reads or lays out around a view that is
  leaving. `Card` does both itself; a `Banner` made on a page that already stands is told `arrived()` and taken out by `leave()`.
- Rows that fold under a head or a row's chevron: `.transition(Kit.fold)` on the rows and `.folds(on: value)` on their stack.
- `Scrolls(lazy: true)` makes a long list's rows as they scroll into view; its content is then a `ForEach` of rows.

## Seeing it

- `swift run SailShots DIR` draws the shell and the kit's pages (`DIR/kit/<section>-<look>.png`) offscreen in seconds.
  An offscreen render draws no AppKit view: the tooltip's card and the menus' floating boxes are missing there.
- The drive's `kit-gallery` step (`Tests/Drive/kit.json`) shows each page in a real window, opens a real menu, and with
  `SAIL_DRIVE_FRAMES=all` saves each page as `<section>-<look>.png`.

## What the lint holds

`ci/rules` (AGENTS.md, "The rules a script decides") holds `colours`, `corners`, `type`, `spacing`, `sizes`, `depth`,
`motion`, `menus`, `tooltips`, `lists` and `ellipsis` everywhere, and `kit` in the SwiftUI sources outside the kit: no
SwiftUI `Menu`, `Picker`, `.contextMenu`, `.popover`, `TextField`, `SecureField`, `TextEditor`, `Toggle`, non-kit
`.buttonStyle`, colour literals or system colours, or SF Symbol names outside `Symbol`. The screens built before the
kit are listed in `ci/kit-allowlist` until their slice restyles them; the list only shrinks (`ci/rules allowlist kit`
prints what it should hold).

## What the restyle slices replace

The rail (`RailView.swift`), the band (`Band.swift`; the AppKit `SearchLine` is only the jump field under `Kit.SearchField`),
Home's side panel (`HomePanel.swift`) and the main surface's thread and channel headers (`PlaceHeaders.swift`) are the kit's.
The screens still draw these with views of their own, each to be replaced by the kit in its slice: Terminals' and the Inbox's
side panels' rows, heads and title rows (`SidePanels.swift`, `InboxPanel.swift`: `Kit.ListRow`, `Kit.Section`,
`Kit.SubHead`, `Kit.PanelTitleRow`) and their `.contextMenu`s (`.kitContextMenu`); Tasks' cards (`TasksBoard.swift`:
`Kit.Card`); a page's rows and notice (`PageKit.swift`: `Kit.ListRow` with `main`, `Kit.EmptyState`, `Kit.Banner`); the
AppKit panes (a thread's conversation and composer, its drawers' headers, Terminals' header, the empty states in the main
surface); and the sheets' Newsreader titles (`title` in SF Pro).
