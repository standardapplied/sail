# The Sail Mac app's design system

The approved page: https://claude.ai/artifact/9VHt7jEi8UbDDBYpE7jfj8

The rules every screen of the Sail Mac app is built from. A screen is assembled from the components here and the tokens here, and adds nothing of its own: no colour, corner, size, spacing, font or control. When something looks wrong, find the rule that is missing or broken, fix the rule, and every screen follows.

## Principles

1. **Paper and ink.** Content sits on `surface` in three strengths of ink. Structure is hairlines and mono eyebrows, not filled areas. Nothing is filled at rest except the one primary action and a person's own message.
2. **The accent means activity.** `accent` marks where your input goes, the one action to take, and work under way. It never marks where you are.
3. **Neutral means place.** What is chosen, here or on, is `fill-chosen` and full ink. One mark for selection, everywhere.
4. **One of each.** One button, one field, one row, one floating box, one sheet, one divider. If two things do the same job they are the same component.
5. **Scales, not numbers.** Every corner, gap, height and type size is a step of a scale. A value that is not a step is a defect.
6. **Every control has every state.** Rest, hover, pressed, keys, disabled, and busy where it can be.

## Colour

**Grounds.** `chrome` is the window around the sheet (the band, Sessions' tabs' row, the rail). `surface` is the sheet and everything in it. `surface-pop` is anything that floats. `canvas` is a well set into a surface (code, the terminal's backdrop). Chrome and card are never the same colour.

**Ink.** `text` for what you read and what is chosen. `text-secondary` for detail and unchosen icons. `text-tertiary` for eyebrows, placeholders, counts. Three strengths, no others.

**Lines.** `separator` for every rule and divider. `separator-strong` for the edge of something you act on or that floats. `grid-line` only between rows of data.

**Neutral fills.** `fill-hover` under the pointer. `fill-chosen` where you are. `fill-pressed` while pressed. Never at rest. Each is the look's ink over its ground, the same strength in both looks:

| Token | Ink | Off its ground, least (light, dark) |
|---|---|---|
| `fill-hover` | 4 % | 1.08:1, 1.08:1 |
| `fill-chosen` | 7 % | 1.15:1, 1.16:1; 1.07:1 and 1.08:1 off hover |
| `fill-pressed` | 12 % | 1.11:1 and 1.15:1 off chosen |

**The accent's one rule.** Use `accent` for exactly these, and nothing else:

| Means | Where |
|---|---|
| Your input goes here | a focused field's 1 pt edge; the caret; selected text on `text-selection`; the row or the terminal a drag of files would land in, by the same 1 pt edge |
| This is the action to take | the primary button; Send; a card, a state glyph or a state mark that needs you or waits on you |
| Something is working | spinner, progress line and bar, a state square while it changes |
| This leads somewhere | a link's 1 pt underline (the words stay ink) |

Never use the accent for a selected row, tab, rail item, option or menu item, for a check box that is on, for decoration, or for a status.

**Status.** `error` is wrong, refused or destroys. `warning` is paused or incomplete. `success` is done. `info` is new. A status colours a mark or a word, never a row or a box.

**The state glyphs.** A thread's, a task's, a channel's and an inbox item's state is said by one line-drawn glyph, the ring set (SHELL-LOOK-3), defined by the kit's `StatusGlyph` and drawn by the app's one `Draw.status` (in `StatusGlyphView`, and a board column's head) and nothing else: 16 pt in a line, a 1.5 pt line on a 24-unit grid, never drawn under 14 pt. Each state is its own shape, so its colour is never all it says: ready an open ring; in progress half filled; in review three quarters; done filled with a check cut out; dropped struck through; working a quarter arc on a faint ring; needs you a disc with a bar cut out; waits on someone a dashed ring; paused two upright bars; stopped a bar across; failed a cross; running a dot; and an inbox item's question mark, arrow, eye, at sign, and for a task that waits on you a dashed ring round a dot. One ink, `text-secondary`; `accent` only where something needs you or waits on you; `error` only for failed; a straight bar is 2 pt wide on whole pixels. Where a glyph stands alone (a thread's row, an inbox row, a board card, a sidebar row) its word is its tooltip and is spoken with the row, and the glyph is no accessibility element of its own; whom a thread waits on is then said on hover alone; a thread's header and a board column's head say the word beside it. A row with nothing to say keeps the glyph's place, so titles align. Working turns, slowly, only while it can be seen, and holds still under reduced motion.

**The state mark.** Where no glyph says it yet (a tab, a workspace's row, an agent speaking in the conversation, a file not saved), a state is an 8 pt square in `corner-state-mark`, drawn by the kit's `StateMark` and by nothing else. Filled, or hollow: a 1 pt line of its colour inside the same box. Where it needs you it is `accent`, filled, with a soft 3 pt ring of `text-selection` where there is room for one. Something new that someone else wrote is `info`, hollow, or, in a thread's row, its title at full weight. No other disc and no other square says a state.

**Dimmed** is one strength, `dim` 0.45: disabled, stale, pending, dragged.

## Corners

One squarish family: 6 for everything pressed or chosen, 10 for every box, 4 only inside a line of text.

| Step | Value | Takes it |
|---|---|---|
| `corner-control` | 6 | what you press, type in or choose, and its tile: button (a row's ⋯, a tab's close, Send in the chat box), field, segments and their thumb, row tile, chip, letter tile, tooltip, tab |
| `corner-panel` | 10 | every box in or over a page: the sheet's top leading corner, banner, card, board card, code block, detail box, list frame, popover, picker, sheet, empty-state tile, toast, the chat box, a person's message, a chat card, an ask's card |
| `corner-mark` | 4 | only a mark inside a line of text: keycap, check box, inline code, skeleton bar |
| `corner-state-mark` | 2 | the state mark alone, half of `corner-mark`, where a mark's corner would make a disc of an 8 pt square; it goes with the state mark, which the state glyphs replace |
| `corner-full` | half the height | discs and capsules: a radio's dot, a meter, the scroller's thumb (3, half its 6 pt width) |

A thing keeps its own step wherever it sits: a box in a box is a box (a code block or a detail box in a card, 10 in 10), a button in a box a control (Send, 8 pt in from the chat box's edge, 6). Two shapes follow another's corner instead: what stands within 8 pt inside a box's edge takes the box's corner less the inset, never less than its own step (a toast's face inside its hairline, 10 − 1 = 9; a thumbnail 4 pt into its chip keeps its 4); and a ring drawn round a box takes the box's corner and the ring's reach (an ask's card needing you: 10 + 3 = 13).

A list's frame cuts its rows to its corner inside its hairline (the frame's corner less the hairline): a first or last row's fill follows the frame's corner and never lies on the hairline. The frame does this once; no row rounds itself.

Rows chosen together are one block: the first rounds its top corners, the last its bottom, those between none. A chosen row alone keeps all four, and so does a row under the pointer beside a chosen one.

## Spacing and size

Layout spacing is the 4-point scale and nothing else: `space-xs` 4, `space-s` 8, `space-m` 12, `space-l` 16, `space-xl` 20, `space-xxl` 24, `space-x3l` 32. Each token's note says what it is for.

Heights belong to components: controls 20 / 28 / 32 / 36, rows 24 / 28 / 52 and a one-line list row a regular control's 32, a header bar 44, tiles 20 / 28. A screen sets widths of its own columns and nothing else.

## Type

Three faces. **Newsreader** for titles (`display`, `page-title`, `title`, `heading`). **SF Pro** for the interface (`body`, `label`, `label-strong`, `small`, `micro`). **JetBrains Mono** for `eyebrow`, `code` and `key`.

Set text by style name, never by size. Weights are regular, medium (links, serif titles) and semibold (chosen, primary, titles in a line). No size between the steps.

## Depth

Three levels. Flat: a hairline. `shadow-raised`: the chat box, a tooltip, a card over a pane. `shadow-floating`: a popover, a picker, a toast, a sheet, a panel over content.

## Motion

Hover and press repaint at once. A fade is 0.12 s; a slide is 0.18 s; a spinner turns in 0.7 s; a working glyph in 2.4 s, only while it can be seen; a pulse is 1.2 s; a tooltip waits 0.4 s; a skeleton waits 0.15 s; "Copied" holds 1.5 s. Durations come from `Look.Timing`. Reduced motion stills everything that moves by itself.

## Focus

A field with the keys takes a 1 pt `accent` edge and no halo. A button with the keys takes the `focus-halo` ring. The chat box stays quiet: its caret is the mark. A row or menu item under the keys is `fill-chosen`.

## Words

Buttons and menu items are plain verbs in title case with no ellipsis: "Create Workspace", "Open as Root", "Sign Out". Say "Create", never "Make". Name a place in words: "Your home folder", never a bare `~`. Errors say what is wrong and what to do: "A name has no spaces. Try dock-two." Short and plain; no exclamation, no emoji.

## Icons

The app's own line icons: 24 grid, 1.75 stroke, round caps, in the ink of the text beside them. The state glyphs are a set of their own (above): 24 grid, a 2.25 line, 16 pt. SF Symbols appear only in the menu bar and system menus.

## Which to use where

| You need to | Use | Not |
|---|---|---|
| Offer the view's main action | Button, primary (one per view) | two primaries; an accent outline |
| Offer any other action | Button, secondary; quiet in a bar | a hand-drawn clickable view |
| Offer an action as an icon | IconButton with a Tooltip | an SF Symbol button; a ring of its own |
| Go somewhere, or reveal more | Link | accent-coloured words |
| Take a line of text | TextField | a raw text field |
| Rename something in place | TextField, row size, inside its row | a field the screen builds |
| Write to an agent | ChatBox | |
| Choose 2 to 4 values, all visible | Segments | radio buttons in a row |
| Choose one value from a list | a pop-up Button that opens a Picker: never more than ten whole rows of choices under the eyebrows and dividers over them, ending on a row's edge and scrolling past that | a system pop-up menu; a custom list; a height of a screen's own |
| Tick several, or answer a question | option rows with Checks | a row with an accent edge |
| Run a command on a thing | its ⋯ or a right-click: a system menu from the one builder | a custom-drawn menu |
| Show a list of things to pick | Rows: tree 24, side 28, one line 32, two-line 52 | a row height of your own |
| Show what is chosen | `fill-chosen` + semibold, by the row | a bar, a tint, an accent check |
| Float something over the page | Popover | a panel with its own corner and shadow |
| Ask a question, or take a short form | Sheet | a system alert; a window of your own |
| Say something while the page still works | Banner | a tinted box |
| Say how work the person began in a tab is going | Toast, in the tab's bottom trailing corner | a bar or anything else that resizes or moves what is under it; a banner that stays |
| Stop a pane until something is done | Card over the scrim | |
| Say there is nothing here | EmptyState | a lone label |
| Name an icon-only control | Tooltip | the system's tooltip |
| Show a key | Keycap alone; a key hint after a label | a box drawn by hand |
| Show a state | its glyph (`StatusGlyphView`), its word on hover where it stands alone and beside it in a header; the state mark where no glyph says it yet | a coloured row; a coloured square and a word |
| Show work under way | Spinner, progress line; Skeleton while loading | a second progress recipe |
| Separate two things | Divider | a 1 pt rect drawn in `draw` |
| Label a section or a field | the `eyebrow` style | uppercasing and tracking by hand |
| Head a panel or pane | Header bar, 44 | a bar height of your own |
| Head a page | Page head | a head of your own (Account does today) |
| Say where the window is, go back, jump to a place | the window's band: its place line, Back and Forward, ⌘K | a breadcrumb or a search field of a screen's own |

### The window

The window is one band across its top, the rail under it at the leading side, and one sheet beside the rail holding the section.

- **The band** is the title row AppKit makes for an empty compact unified toolbar (38 pt), on the chrome; the real window buttons stand at its leading end where AppKit puts them, never drawn by the app. It is a title bar accessory, so its empty part is the title bar's: a drag moves the window and a double-click does what System Settings says; its controls never move the window. In order: the sidebar toggle `gap` (12) after the buttons; over the section's content, past its left panel, Back and Forward, then the place line, centred over that content, as wide as `readableWidth` reads but a page's margins inside it, giving way first, down to 160 pt, as the window narrows. There is no Help: the app has no help to open. In full screen the band is laid in the window's top row. Right to left all of it mirrors.
- **The place line** says where the window is, its parts in `label` `text-tertiary` with a chevron between, the last, what is shown, in medium weight and `text`, on `fill-hover` at `corner-control`, a lens before it and the ⌘K keycap after it. A click or ⌘K makes it the jump field: the places the app holds (the person's channels and inbox, the threads it holds, the workspaces and projects, the open tabs), grouped by kind under eyebrows in a Picker hung under it, the most recently visited first before anything is typed; it never searches the server, and says so where nothing matches.
- **The rail** is 72 pt: each place's icon (20 pt) on a 36 pt tile with its word under it in `micro`, medium, semibold while chosen; the chosen tile `fill-chosen`, the one under the pointer `fill-hover`, both at `corner-control`. Channels and the Inbox, Workspaces, Sessions, the account at the foot without a word. The Inbox's open count is a `micro` semibold number on a 16 pt tile turned over to ink at its tile's top trailing corner.
- **The sheet** reaches the window's trailing and bottom edges; its top leading corner, where it meets the band and the rail, is `corner-panel`, its others the window's; a hairline in `separator` runs down its leading edge (the rail's border), round that corner and along its top, in both looks, drawn by three small views so nothing the sheet's size lies over a terminal. In Sessions the tabs stand in a row of their own on the chrome between the band and the sheet, which stands a row lower, the selected tab opening into it.

### The toast

`Toast` says one piece of work the person began in a tab and that runs on without them (today: files dropped into a workspace's folder, files or an image dropped or pasted into its terminal, and files downloaded to this Mac). It is the floating box a picker has (`PopBox`): `surface-pop`, the `separator-strong` hairline, `Look.Corner.panel`, `shadow-floating`; 340 pt wide (`ToastMeasure.width`), less in a narrower tab. It says what is happening in `label` and, under it, how far in `small` `text-tertiary`; each line stands whole on up to four rows (`ToastMeasure.rows`), which the toast grows to hold, so that no sentence the app says today is cut at a toast's width; only past them is one cut, at a word. At its trailing end: at most one action, the small secondary button, and a close (×) where it stays.

`ToastStack` stands a tab's toasts in the bottom trailing corner of the tab's content, 16 pt in from both edges: over the Files panel's foot while that is open, over the pane's corner while it is closed; mirrored right to left, where words are aligned right and each still reads in its own direction. Up to three, 8 pt apart, the newest nearest the corner; with more, the oldest shown says "and 2 more" on a quiet line of its own under its words. One toast per piece of work, per tab: a tab's toasts are shown while it is selected, and come and go with it at once.

It floats. Nothing under it is ever framed, laid out or drawn again as a toast comes, changes, grows or goes. It never takes the keyboard; a click on a toast is its own (it closes nothing: only × does) and a click beside it is the content's. One comes fading in as it rises 2 pt and goes fading out, over `Look.Timing.fade`; those that stay slide to their place over `Look.Timing.slide`; with reduced motion all of it is at once.

| State | Shows | Goes |
|---|---|---|
| Under way | "Copying 3 of 12 to docs" over "41 MB of 120 MB", the progress line 2 pt along its foot in the accent at the share done, one action: Stop | when the work ends: the same toast then says what came of it. Work that ends within 0.3 s never shows one |
| Done | "Downloaded tide.bin" over "to Downloads", its action where it has one (Show in Finder), and × | by itself 4 s after it shows (`Look.Timing.toastStays`), kept while the pointer is over it, or when closed |
| Went wrong | the first line in `error` saying what happened and what was or was not added, Try Again where sending again can help, and × | only when the person closes it or tries again |

The accent is on the progress line and nowhere else. Use it for nothing that needs an answer (that is a Sheet), nothing about the whole page (a Banner), and nothing that finished at once (the result is its own word).

### What is deliberately the platform's

The menu bar, right-click and ⋯ menus, the open-folder panel, window controls and full screen stay macOS's own. System menus take the app's accent from the asset catalog; a person's own accent choice in System Settings still wins, as it should.

## What enforces it

A rule nobody checks decays. Each rule below is a check in `ci/rules` or a test, run on every push, and fails the build with the file and line.

### Source rules (a screen may not write these)

| Rule | Fails on, outside `SailDesign` and the kit |
|---|---|
| `colours` | any colour literal or system colour: `NSColor(`, `RGB(0x`, `Tint(0x`, `.white`, `.black`, an alpha or blend factor written as a number |
| `accent` | the words `accent`, `focusHalo`, `textSelection` in a screen file. Only kit components paint the accent, so its rule lives in one place |
| `corners` | any corner that is not `Look.Corner.*` or a named radius: `cornerRadius`, `xRadius`, `cornerWidth`, `radius:`, a `static let … radius`, in every spelling (number, `CGFloat(n)`, ternary), and any arithmetic on one but one offset: named, half a named one, or a 1 pt stroke's half or whole |
| `type` | `systemFont(ofSize:`, `codeFont(n)`, `NSFont(name:`, `points: n`, with or without the leading dot. Text is set by `TextStyle` only |
| `spacing` | a numeric constant named gap, padding, inset, margin, spacing, top, bottom, leading, trailing, side, above, below or under that is not `Look.Space.*` |
| `sizes` | a numeric height for a row, bar, control or tile declared in a screen |
| `depth` | `shadowOpacity`, `shadowRadius`, `shadowOffset`, `NSShadow(`: shadows are `Look.Shadow.raised` or `.floating` |
| `motion` | a duration written as a number: `duration =`, `withTimeInterval:`, `asyncAfter` in a view |
| `lines` | `borderWidth`, `lineWidth` or a filled 1 pt rect in `draw`: use `Divider` or the component's own edge |
| `components` | `NSButton`, `NSTextField` as an input, `NSPopUpButton`, `NSSegmentedControl`, `NSAlert`, a subclass of `NSPanel`, `NSWindow` as a sheet, `beginSheet(`, `NSScrollView` outside the quiet one |
| `menus` | `NSMenu(` and `NSMenuItem(` outside the one menu builder, `NSPanel(` and `NSPopover(` outside `Popover` and the tooltip. On, split from `components`, which waits for the one sheet |
| `clicks` | an `NSView` in a screen that overrides `mouseDown` or `mouseUp`: a click target is a kit control |
| `icons` | `systemSymbolName` or `SymbolInk` outside the menu builder |
| `lists`, `tooltips`, `ellipsis` | already on: raw table views, the system tooltip, "…" in a label |

`tokens` (51 findings today) and `components` (14 findings) already exist in `ci/rules` and are switched off. The audit turns each rule on as its findings reach zero; a rule that is on never goes off.

### Tests of behaviour

- **Tokens are the table.** Every colour, corner, space, size and type style equals this page's value in both looks (extends `TokenTests`).
- **Contrast.** Text is 4.5:1 on each ground its note names; a label on a fill is 3:1; in both looks.
- **Nothing is filled at rest** but the primary action and a person's message.
- **Every control has every state.** For each kit control the test draws rest, hover, pressed, keys and disabled and requires each to differ from rest in the way the rule says.
- **The accent count.** On every screen the drive walks, each accent-coloured pixel run belongs to a kit component that may paint it. This replaces the per-page counts of `CalmTests`, which see only some pages.
- **Nothing is written during layout.** A view's `layout()` may set frames of its own subviews and nothing else; a test lays each screen out twice and requires the second pass to dirty nothing.

### The living gallery

The drive's kit sheet draws every component here in every state, in both looks, from the real Swift controls, on every build, and saves those frames when a step fails or `SAIL_DRIVE_FRAMES=all` asks for them. A test fails if a kit component has no specimen on the sheet. Those frames are the truth; this page is the contract they are checked against.
