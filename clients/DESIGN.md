# The Sail Mac app's design system

The approved page: https://claude.ai/artifact/9VHt7jEi8UbDDBYpE7jfj8

The rules every screen of the Sail Mac app is built from.

**Hybrid: AppKit owns the window, SwiftUI the product UI.** AppKit keeps the application and the window (its title bar, the band as its toolbar, full screen, the main menu and its validation, the keys), and the views that are AppKit's by nature: the terminal, the file editor and a message's text, and the panes that stand today (the thread, a channel's threads, board and Environment, the Account, their sheets), hosted in SwiftUI as they are. New product UI is SwiftUI: the shell's chrome, rail, card, side panels and band contents are (`SailShell/ShellView.swift`, `RailView.swift`, `SidePanels.swift`, `Band.swift`), reading one `@Observable` model (`ShellModel`) and the side panels' own small models. A SwiftUI view takes the same tokens: `Color(_:)`, `Font.interface(_:)`, the look in force as `@Environment(\.look)` and the line icons as `LineIconView`, all in `SailLook/LookUI.swift`, and the kit's SwiftUI pieces (`TileStyle`, `IconButton`, `Hairline`, `SailControls/SwiftUIKit.swift`); it uses SwiftUI's own mechanisms for right to left, Reduce Motion, keyboard focus and VoiceOver, never hand arithmetic, and the app's one tooltip (`.tip`, never SwiftUI's `.help`, which is the system's), and names every control the drive presses by an accessibility identifier (`ShellIDs`). `swift run SailShots DIR` draws the SwiftUI shell offscreen to PNGs, in both looks and right to left, in seconds. A screen is assembled from the components here and the tokens here, and adds nothing of its own: no colour, corner, size, spacing, font or control. When something looks wrong, find the rule that is missing or broken, fix the rule, and every screen follows.

## Principles

1. **Paper and ink.** Content sits on neutral grounds in three strengths of one ink. Structure is single hairlines and mono eyebrows, not filled areas. Nothing is filled at rest but the one primary action, turned over to ink, and the neutral wells.
2. **One semantic colour.** `error` (the design's danger red) means wrong, overdue or destroys, and nothing else is colour-coded: no pastel bubbles, no tinted pills, no coloured dots, no accent.
3. **Status is a glyph and a word, in ink.** Every state is its own line-drawn shape with its word; its ink never says it alone.
4. **Neutral means place.** What is chosen, here or on, is `fill-chosen` and full ink. One mark for selection, everywhere.
5. **One of each.** One button, one field, one row, one floating box, one sheet, one divider. If two things do the same job they are the same component.
6. **Scales, not numbers.** Every corner, gap, height and type size is a step of a scale. A value that is not a step is a defect.
7. **Every control has every state.** Rest, hover, pressed, keys, disabled, and busy where it can be.

## Colour

The tokens are `sail-plan/DESIGN-SYSTEM.md`'s table (section 3), held value for value by `TokenTests`. Light is the default; dark mirrors it. A token keeps the app's name until the rename after V8c; the design's name is beside it.

| Token (design's name) | Light | Dark | Takes it |
|---|---|---|---|
| `chrome` (`chrome`) | `#ececec` | `#121212` | the window's band and the rail, one ground with no line, under the card |
| `panel` (`panel`) | `#f6f6f6` | `#191919` | the side panel |
| `surface`, `canvas` (`main`) | `#ffffff` | `#1e1e1e` | the page and the drawers beside it |
| `surfacePop` (`raised`) | `#ffffff` | `#262626` | popovers, menus, sheets, the jump field's list |
| `field` (`field`) | `#ffffff` | white 3 % | fields, the chat box, a secondary button |
| `fillWell`, `fillWellStrong` (`well`, `well-2`) | ink 4 %, 8 % | white 4 %, 9 % | callouts, checks and approval boxes, an ask's card, code blocks, banners, a card's foot, skeletons; a well in a well |
| `fillHover`, `fillChosen` (`hover`, `selected`) | ink 4.5 %, 7.5 % | white 5 %, 9 % | a row or control under the pointer; where you are |
| `fillPressed` | ink 13 % | white 14 % | while pressed, a step over chosen; the design has no pressed token |
| `separator`, `separatorStrong`, `separatorDashed` (`line`, `line-2`, `line-3`) | ink 9 %, 15 %, 30 % | white 8 %, 14 %, 32 % | every divider and a card's edge; a control's edge and a card that asks; a dashed edge |
| `text`, `textSecondary`, `textTertiary` (`ink`, `ink-2`, `ink-3`) | `#191919`, `#565656`, `#6c6c6c` | `#f5f7ff` 100 %, 72 %, 55 % | what you read and what is chosen; detail and unchosen icons; eyebrows, placeholders, counts |
| `inverse`, `onInverse` (`pri`, `pri-ink`) | `#191919`, `#f5f7ff` | `#f5f7ff`, `#191919` | the primary button, a checked mark, a toast, a tooltip, the rail's count; its hover and press are steps of the same ink (`inverseHover`, `inversePressed`) |
| `focusHalo` (`focus`) | `#4482ad` | `#86b8d4` | the keyboard's focus ring and a field's edge while it holds the keys, opaque; nothing else |
| `link` (`link`) | `#2f6690` | `#9cc7df` | a link's words and underline; nothing else |
| `error` (`danger`) | `#b3261e` | `#f2938a` | wrong, refused, overdue, destroys; its hover and press darker, `onError` on it |
| `terminal` (`terminal`) | `#ffffff` | `#0e1216` | the terminal's ground, following the look: dark words on white in light, light words on obsidian in dark; its inks and sixteen colours are DESIGN-SYSTEM.md section 3.3's (`Palette`) |
| `diffAdd`, `diffDel` (`diff-add`, `diff-del`) | green 10 %, danger 10 % | 16 % | inside a diff, nowhere else |
| `textSelection` | ink 15 % | white 20 % | under selected text, half as strong without the keys |

The ink every strength is made of is `ink`: `#191919` in light, white in dark. Text on every ground is AA, 4.5:1; the focus ring is 3:1 on the panel and the page; `pri-ink` on `pri` and `onError` on `error` are 4.5:1 at rest, hovered and pressed. Two pairs sit at the bound: `ink-3` on the chosen tile over the page in light is 4.53:1, and on a well over the panel 4.49:1, under it, so a well's quiet words on the panel are `ink-2`.

**Grounds.** Four, each a plain value: the chrome the card sits on, the panel in it, the page, and what floats. The card's edge, `separator`, stands between the chrome and the card; the panel and the page meet at one hairline. A terminal follows the look: white in light, obsidian in dark.

**Wells, never tints.** Every callout, banner, checks or approval box, ask's card, code block and failed card is `fillWell` under a full 1 pt `separator`, or no edge; never a tint, never a stripe down one side. A person's message, their own too, is plain body text under its sender's line (the name in `label-strong`, the time in `small` `text-tertiary`), no bubble. A banner, a card over a pane, a toast or an error says it is one by its glyph and words: an error's glyph and title are in `error`, nothing else of it.

**Neutral fills.** `fill-hover` under the pointer, `fill-chosen` where you are, `fill-pressed` while pressed, never at rest. Hover, chosen and pressed are three steps on every ground: the chosen tile at least 1.15:1 off its ground and 1.06:1 off hover, a press 1.1:1 off the tile.

**Turned over to ink.** The primary action is `inverse` with `onInverse` words, its hover and press steps of the same ink. A toast and a tooltip are the same inverse surface; what they hold is drawn in the other look (`Look.turnedOver`).

**The state glyphs.** A thread's, a task's, a channel's and an inbox item's state is said by one line-drawn glyph, the ring set (SHELL-LOOK-3), defined by the kit's `StatusGlyph` and drawn by the app's one `Draw.status` (in `StatusGlyphView`, in SwiftUI `GlyphView`, and a board column's head) and nothing else: 16 pt in a line, a 1.5 pt line on a 24-unit grid, never drawn under 14 pt. Each state is its own shape, so its ink is never all it says: ready an open ring; in progress half filled; in review three quarters; done filled with a check cut out; dropped struck through; working a quarter arc on a faint ring; needs you a disc with a bar cut out; waits on someone a dashed ring; paused two upright bars; stopped a bar across; failed a cross; running a dot; and an inbox item's question mark, arrow, eye, at sign, and for a task that waits on you a dashed ring round a dot. One ink, `text-secondary`; full `text` where something needs you or waits on you; `error` only for failed; a straight bar is 2 pt wide on whole pixels. Where a glyph stands alone (a thread's row, an inbox row, a board card, a sidebar row) its word is its tooltip and is spoken with the row, and the glyph is no accessibility element of its own; whom a thread waits on is then said on hover alone; a thread's header and a board column's head say the word beside it. A row with nothing to say keeps the glyph's place, so titles align. Working turns, slowly, only while it can be seen, and holds still under reduced motion.

**The state mark.** Where no glyph says it yet (a tab, a workspace's row, an agent speaking in the conversation, a file not saved), a state is an 8 pt square in `corner-state-mark`, drawn by the kit's `StateMark` and by nothing else. Filled, or hollow: a 1 pt line of its ink inside the same box. Where it needs you it is `text`, filled, with a soft 3 pt ring of `text-selection` where there is room for one; something new that someone else wrote is `text`, hollow, or, in a thread's row, its title at full weight; paused is `text-secondary`, stopped and done `text-tertiary`, failed `error`. Work under way, a spinner, a progress line and a state square while it changes are the working ink, `text`. No other disc and no other square says a state.

**Dimmed** is one strength, `dim` 0.45: disabled, stale, pending, dragged.

## Corners

One squarish family: 7 for everything pressed or chosen, 10 for what floats, 12 for a box on a page, 14 for the chat box, 4 only inside a line of text.

| Step | Value | Takes it |
|---|---|---|
| `corner-control` | 7 | what you press, type in or choose, and its tile: button (a row's ⋯, a tab's close, Send in the chat box), field, segments and their thumb, row tile, chip, letter tile, tooltip, tab |
| `corner-panel` | 10 | what floats over a page: popover, picker, menu, the jump field's list, toast, sheet |
| `corner-box` | 12 | a box in a page: banner, card, card over a pane, board card, code block, detail box, list frame, empty-state tile, a chat card, an ask's card |
| `corner-chat-box` | 14 | the chat box alone |
| `corner-mark` | 4 | only a mark inside a line of text: keycap, check box, inline code, skeleton bar |
| `corner-state-mark` | 2 | the state mark alone, half of `corner-mark`, where a mark's corner would make a disc of an 8 pt square; it goes with the state mark, which the state glyphs replace |
| `corner-tile` | 8 | the company's tile on the rail alone, as the shell's ruling draws it (DESIGN-SYSTEM.md section 4) |
| `corner-full` | half the height | discs and capsules: a radio's dot, a meter, the scroller's thumb (3, half its 6 pt width) |

A thing keeps its own step wherever it sits: a box in a box is a box (a code block or a detail box in a card, 12 in 12), a button in a box a control (Send, 8 pt in from the chat box's edge, 7). Two shapes follow another's corner instead: what stands within 8 pt inside a box's edge takes the box's corner less the inset, never less than its own step (a toast's face inside its hairline, 10 − 1 = 9; a thumbnail 4 pt into its chip keeps its 4); and a ring drawn round a box takes the box's corner and the ring's reach (12 + 3 = 15).

A list's frame cuts its rows to its corner inside its hairline (the frame's corner less the hairline): a first or last row's fill follows the frame's corner and never lies on the hairline. The frame does this once; no row rounds itself.

Rows chosen together are one block: the first rounds its top corners, the last its bottom, those between none. A chosen row alone keeps all four, and so does a row under the pointer beside a chosen one.

## Spacing and size

Layout spacing is the 4-point scale and nothing else: `space-xs` 4, `space-s` 8, `space-m` 12, `space-l` 16, `space-xl` 20, `space-xxl` 24, `space-x3l` 32. Each token's note says what it is for.

Heights belong to components: controls 20 / 28 / 32 / 36, rows 24 / 28 / 52 and a one-line list row a regular control's 32, a header bar 44, tiles 20 / 28. A screen sets widths of its own columns and nothing else.

## Type

Three faces, the bundled ones. **SF Pro** for the interface and reading (`body`, `label`, `label-strong`, `small`, `micro`). **JetBrains Mono** for `eyebrow`, `code` and `key`: paths, eyebrows, shortcuts, SHAs, the terminal. **Newsreader** Medium for titles alone (`display`, `page-title`, `title`, `heading`), used sparingly: a document's title, a quiet empty state's, the welcome's; never mixed into compact chrome.

| Style | Face, size / line | Weight | The design's |
|---|---|---|---|
| `display`, `page-title`, `title` | Newsreader 22 / 28 | 500 | `display` |
| `heading` | Newsreader 15 / 22 | 500, the face's one | `title`'s size |
| `body`, `label` | SF Pro 13 / 20 | 400 | `body` |
| `label-strong` | SF Pro 13 / 20 | 600 | `heading` |
| `small`, `micro` | SF Pro 12 / 18 | 400 | `small`; nothing in a page is smaller |
| `rail-label` | SF Pro 10 / 12 | 500 | the Inbox's count in its badge on the rail, and nowhere else |
| `rail-symbol` | SF Pro 17 / 20 | 500 | the rail's icons, system symbols drawn as one set, and nowhere else |
| `eyebrow` | JetBrains Mono 12 / 18, 0.2 em | 500 | `eyebrow` |
| `code` | JetBrains Mono 12 / 18 | 400 | `code` |
| `key` | JetBrains Mono 11 / 14 | 400 | a step under `code`, which a keycap and a row's hint are measured round |

Set text by style name, never by size. Weights are regular, medium (links, serif titles) and semibold (chosen, primary, titles in a line). No size between the steps. A count, a duration, a cost or a time is set with digits of one width (`NSFont.digits`).

## Depth

Flat, a hairline, is everything in the flow of a page: cards, panes, banners, the sheet. Only what floats over the window casts a shadow, in the ink: `shadow-raised` the chat box, a tooltip, Jump to Latest; `shadow-floating` a popover, a picker, the jump field's list, a toast, a panel over content.

## Motion

Hover and press repaint at once. A fade is 0.12 s; a slide is 0.18 s; a spinner turns in 0.7 s; a working glyph in 2.4 s, only while it can be seen; a pulse is 1.2 s; a tooltip waits 0.4 s; a skeleton waits 0.15 s; "Copied" holds 1.5 s. Durations come from `Look.Timing`. Reduced motion stills everything that moves by itself.

## Focus

A field with the keys takes a 1 pt `focus` edge and no halo. A button with the keys takes the `focus` ring, opaque. The caret and the terminal's cursor are ink. The chat box stays quiet: its caret is the mark. A row or menu item under the keys is `fill-chosen`. Selected text is the ink's own tint, never a colour.

## Words

Buttons, menu items, links, banners and heads inside the window are plain verbs in sentence case, with no ellipsis and no full stop: "Create workspace", "Open as root", "Sign out"; the macOS menu bar alone keeps its title case ("Sign Out"). A sentence that names a control names it as it is written: "Start computer asks again." Say "Create", never "Make". Name a place in words: "Your home folder", never a bare `~`. Errors say what is wrong and what to do: "A name has no spaces. Try dock-two." Short and plain; no exclamation, no emoji.

## Icons

The app's own line icons: 24 grid, 1.75 stroke, round caps, in the ink of the text beside them. The state glyphs are a set of their own (above): 24 grid, a 2.25 line, 16 pt. SF Symbols appear in the menu bar and system menus, and as the rail's icons (owner, 14 Dec): their outlines, one size and weight (`rail-symbol`), `house` for Home, `tray` for the Inbox, `checklist` for Tasks, `apple.terminal` for Terminals, `slider.horizontal.3` for Configure, in the look's inks.

## Which to use where

| You need to | Use | Not |
|---|---|---|
| Offer the view's main action | Button, primary, turned over to ink (one per view) | two primaries; a coloured button |
| Offer any other action | Button, secondary; quiet in a bar | a hand-drawn clickable view |
| Offer an action as an icon | IconButton with a Tooltip | an SF Symbol button; a ring of its own |
| Go somewhere, or reveal more | Link, in `link` | coloured words of a screen's own |
| Take a line of text | TextField | a raw text field |
| Rename something in place | TextField, row size, inside its row | a field the screen builds |
| Write to an agent | ChatBox | |
| Choose 2 to 4 values, all visible | Segments | radio buttons in a row |
| Choose one value from a list | a pop-up Button that opens a Picker: never more than ten whole rows of choices under the eyebrows and dividers over them, ending on a row's edge and scrolling past that | a system pop-up menu; a custom list; a height of a screen's own |
| Tick several, or answer a question | option rows with Checks | a row with a coloured edge |
| Run a command on a thing | its ⋯ or a right-click: a system menu from the one builder | a custom-drawn menu |
| Show a list of things to pick | Rows: tree 24, side 28, one line 32, two-line 52 | a row height of your own |
| Show what is chosen | `fill-chosen` + semibold, by the row | a bar, a tint, a coloured check |
| Float something over the page | Popover | a panel with its own corner and shadow |
| Ask a question, or take a short form | Sheet | a system alert; a window of your own |
| Say something while the page still works | Banner, a neutral well | a tinted box |
| Say how work the person began in a thread's Files is going | Toast, in the Files' bottom trailing corner | a bar or anything else that resizes or moves what is under it; a banner that stays |
| Stop a pane until something is done | Card over the scrim | |
| Say there is nothing here | EmptyState | a lone label |
| Name an icon-only control | Tooltip: `view.tip` in AppKit, `.tip` in SwiftUI | the system's tooltip: AppKit's `toolTip`, SwiftUI's `.help` |
| Show a key | Keycap alone; a key hint after a label | a box drawn by hand |
| Show a state | its glyph (`StatusGlyphView`; `GlyphView` in SwiftUI), its word on hover where it stands alone and beside it in a header; the state mark where no glyph says it yet | a coloured row; a coloured square and a word |
| Show work under way | Spinner, progress line; Skeleton while loading | a second progress recipe |
| Separate two things | Divider | a 1 pt rect drawn in `draw` |
| Label a section or a field | the `eyebrow` style | uppercasing and tracking by hand |
| Head a panel or pane | Header bar, 44 | a bar height of your own |
| Head a page | Page head | a head of your own (Account does today) |
| Say where the window is | the main surface's header row: a thread's, a channel's, Terminals' | the band; a breadcrumb |
| Go back, jump to a place | the window's band: Back and Forward, the search line, ⌘K | a search field of a screen's own |
| Go to a kind of work | the rail's destinations: Home, Inbox, Tasks, Terminals, and Configure at its foot, icons named by their tooltips | a destination in a side panel; tabs across the top; a label under an icon |
| Go to a place in it | its side panel's rows: a channel, a terminal | a destination's row in a side panel |

### The window

The window is one band across its top and the rail under it at the leading side, one `chrome` ground with no line, and beside the rail, under the band, one card holding the destination the rail chose (DESIGN-SYSTEM.md section 4): its side panel and its main surface. Inside the card the panes meet at single 1 pt hairlines in `separator`: side panel | main, main | each drawer, and one under the main surface's header; no other line is drawn. Signed out, this Mac's terminals still work (they are the person's own shells and need no sign-in): the rail offers Terminals alone and the sign-in avatar, and the card shows the welcome (the mark, one sentence, Sign In, and a quiet line whose link opens Terminals), with no side panel, while Terminals is not chosen. Signing out shows the welcome and leaves every terminal attached; the terminals kept between launches are this Mac's, whoever signs in.

- **The band** is the window's toolbar in the compact unified style, its items SwiftUI views hosted in it: AppKit lays it in the title row beside the real window buttons, never drawn by the app, so its empty part is the title bar's (a drag moves the window, a double-click does what System Settings says), in full screen too, and mirrors it right to left. It is global only: the sidebar toggle (`⌘\`) at its leading end; Back, Forward and the search line, AppKit's, centred on the window, as wide as `readableWidth` reads and giving way where the window is narrow. Nothing contextual stands in it and it does not say the place.
- **The search line** is a quiet tile on `fill-hover` at `corner-control`, a lens before its words and the ⌘K keycap after them; its words, "Search" and the company's name, in `label` `text-tertiary` as a placeholder. A click or ⌘K makes it the jump field, the same words its placeholder: the places the app holds (the person's channels and inbox, the threads it holds, this Mac's terminals), grouped by kind under eyebrows in a Picker hung under it, the most recently visited first before anything is typed; it never searches the server, and says so where nothing matches.
- **The rail** is 52 pt on the chrome, no line down it, icons only, each named by its tooltip and to VoiceOver. At its top the company's tile: 32 pt at `corner-tile` in the primary ink with its 2-letter monogram turned over to the ground, its name on hover. The company is the server's (`me.server.name`); while it names none it is Sail, monogram S, and an admin is offered Name this company on a quiet line of its own under Home's title (never the title itself, which is always the name as plain text), which opens Configure's Company with its name typed over; a host or an address is never its name. Under it the destinations (`Destination`): Home, Inbox, Tasks, Terminals, each its symbol on a tile on `fill-chosen` while chosen; the Inbox's open count in a badge turned over to ink at its icon's corner. At its foot: Configure, a destination like the others, signed in only, and the account's 28 pt avatar, whose menu is a system menu: who is signed in, the control plane's address, Account, Theme (Light, Dark, System, the chosen one ticked), Change server, Sign out.
- **The side panel** is the destination's own (Tasks lays none: its board takes the whole card, and ⌘\ and the band's toggle are off there, saying so), 232 pt by default, dragged between 200 and 360 pt (one width, whichever destination's, `ShellModel`), on `panel`, a hairline down its trailing edge and none under its title row. Its title row: the destination's title in `title` (15/22 semibold) and at its end the destination's one quiet action. Home: the company's name, Sail while it has none, as plain title text, and New thread (the compose pencil) in the chosen channel (off, with its reason, with no channel or while the control plane is not reached); for an admin of a company with no name, Name this company under them as one quiet line, `small` in `text-secondary` with a chevron after it, gone once the server names the company; then a Channels head with `+` (New channel) and a disclosure row a channel, its threads nested under it while it shows open (its glyph and title: those that need you, those running, then the most recent, five and Show more, never hiding one that needs you or runs; the chosen channel open until the person closes it, the open thread's always), which channels show open kept on this Mac; there is no middle threads column. Terminals: Terminals and New terminal; then two sections, each under an eyebrow head whose chevron folds it, kept folded on this Mac: This Mac (the Mac's own name on the head's hover) and a row a terminal, and, signed in, Cloud: each running thread computer under a quiet head that is no row (`# channel › thread` in `small` `text-tertiary`, cut at its end, whole on hover; no click, no hover fill), and a row a session. Every terminal row, this Mac's and the Cloud's alike, stands in from its head behind a terminal glyph. A row is one line, its title, with a second only where it informs: a terminal's folder as a path from `~` (none for the home) and how it ended; a Cloud session's harness where its owner titled it, or Open elsewhere. Its Close on hover and in its menu; any row renamed by a double-click, F2 or its menu. The one row chosen is the one whose terminal the main surface shows. The Cloud's one line while it loads or none runs is quiet; a failed read says why in `error` with Try again. Configure: Configure, then a row a page the server backs today (Company, Agents, Routines, Skills, Integrations, Environments, Computers), the page chosen kept on this Mac. Inbox: Inbox and the person's count of open items, the rail's; then the Open | Snoozed | Done segments, and a two-line row an item of the list chosen (its kind's glyph, its thread's title, semibold while the thread holds something unread, and how long ago it came or was done; its words, its channel and, snoozed, until when under them), the open items under Needs you and For review heads, and Show more while a page is left, which reads on by itself as it comes into sight; Mark done (never on an agent's question or approval) or, on Done, Reopen at a row's end under the pointer, and those and each snooze in its menu; the item chosen shows its thread in the main surface, the Inbox still chosen, and when it leaves the list (done, answered) the row in its place opens, none once the list is empty, but a mention its reading took out stays open; entering the Inbox gives its list the keys, ↑ and ↓ walk the rows and Return opens one. A side panel never lists destinations; a paused channel says so by the paused glyph after its name, its words on hover, the name never cut for it. ↑ and ↓ walk its rows (`listKeys`); in Home, → and ← open and close a channel (`foldKeys`). ⌘\ puts it away, the keys it held going to the main surface; put away or another destination's, it stands kept, so it comes back scrolled and chosen as it was. Where the window is narrow it gives way, down to its least, before the main surface goes under its own.
- **Dividers.** Every pane's width is dragged by one divider: the 1 pt `separator` line on an invisible 6 pt strip centred on it, the left-right resize cursor; live from where the drag began, in whole points, between the pane's least and most (`PaneWidth`), kept per person on this Mac under the pane's own key, kept on this Mac when a drag ends (a click keeps nothing), reset to the standard by a double-click, nudged by VoiceOver. The side panel's is SwiftUI's (`SidePanelDivider`), the drawers' `PaneDivider`.
- **A thread's header and drawers.** The thread's header is the one row over its conversation that says it, and the only header row over the main surface while the thread shows (the channel's header, with its switch and its members, stands over the channel's page alone): its state's glyph, its channel as a quiet button, `# app`, which goes to the channel's page (its Threads, Board, Environment and members are there), then `›` and its title strong, what it is doing in `small` `text-secondary`, and at its trailing end its controls, small quiet icon buttons 4 pt apart: its owner's Files and Terminal, each held while its drawer shows, and ⋯ (`ThreadActions`). Files and Terminal are drawers at the conversation's trailing side, closed until opened, Files nearer the conversation, Terminal at the far edge, edge to edge at single hairlines, each under a header bar with its name, the template's words where its computer is behind, and Close (Back where it stands in the conversation's place), Terminal with Expand, which makes it fill the card right of the side panel. Narrow, the drawers shrink first, then the one opened last stands beside the conversation alone, then in its place (`ThreadDrawers`); the conversation never under 360 pt.
- **Tasks** is the board across channels (`TasksBoard`, SwiftUI over `TasksModel`), across the whole card on `surface`: a 44 pt header saying Tasks, a hairline, then the columns a channel's board has, from the same source (`BoardFacts`: Needs you while a task waits on the person, Ready, In progress, In review, Done, in the board's order), each a share of the room between a column's least and most and scrolling sideways past it; each card a channel's board's card with `# channel` before its claim at its foot, its menu what the server takes from the person. Empty, or its first read failed, one empty state in the columns' place. Entering Tasks gives the board the keys: ↑ and ↓ walk a column's cards, ← and → the columns (mirrored right to left), Return or a click opens the card's thread in its channel in Home, Back returning to Tasks.
- **Configure's pages** are SwiftUI, each its own view over its own model, on one scaffold (`SailControls/PageKit.swift`): the page's head and a hairline, then its sections in a column no wider than the Account's, each an eyebrow over its rows in a list frame, the main list's two-line rows, and the page's notice (an icon, a title, a sentence, Try again) where it has no rows or its read failed. Company renames the company in place and sets or removes its logo, an admin's alone, and lists its people, each with their handle and role; Agents lists the agents the company offers, each with its harness, whether it asks first and the channels that offer it; the lists are read each time their page shows, and again while it shows when the stream tells one changed.
- **The main surface** stands beside the side panel on `surface`. The Inbox: the thread its chosen item opened, the thread's pane over all of it; with none open, one empty state, "Nothing needs you" while the inbox is empty, else Choose an item. A channel's page keeps its 44 pt header (its `#` and name, Threads | Board | Environment, its members) over its view; a thread open in it stands under its own header in its place. Terminals: the chosen terminal fills the main surface on the terminal's own ground, edge to edge, under one quiet header line saying its title and where it is where that informs; a Cloud session chosen opens there too, on the same terminal a thread's Terminal drawer hosts (held elsewhere, a computer not running, a sign-in ended or a refused attach said in its place), Terminals staying chosen, its header `# channel › thread · session` with Files (⌥⌘F, held while they show) and Open thread at its end, which goes to the thread in Home, and Files beside the session at its trailing side, its thread's Files as a thread's drawer holds them (the tree, a file opened over it, drops and downloads, Reveal in terminal into the session), shown or not and their width kept on this Mac; with none, one empty state, one sentence and New terminal; a listing of this Mac's terminals that failed says why in a banner, in a sentence with the command that would help offered to copy, and Try again. What the terminals' host tells (another copy's terminals handed over) waits until Terminals shows and is said there for ten seconds. With no channel yet, one empty state across the main surface offers Create a channel; never two side by side.

### The toast

`Toast` says one piece of work the person began in a thread's Files and that runs on without them (today: files dropped into its computer's folder and files downloaded to this Mac), that a release of Sail is ready, and that Sail runs from the copy macOS made of a download, over whichever place shows. It is the floating box a picker has (`PopBox`) turned over to ink: `inverse`, no line of its own, `Look.Corner.panel`, `shadow-floating`, its words and controls in the other look; 340 pt wide (`ToastMeasure.width`), less in a narrower place. It says what is happening in `label` and, under it, how far in `small` `text-tertiary`; each line stands whole on up to four rows (`ToastMeasure.rows`), which the toast grows to hold, so that no sentence the app says today is cut at a toast's width; only past them is one cut, at a word. At its trailing end: at most one action, the small secondary button, and a close (×) where it stays.

`ToastStack` stands a place's toasts in the bottom trailing corner of its content, 16 pt in from both edges: over the Files panel's foot while that is open, over the pane's corner while it is closed; mirrored right to left, where words are aligned right and each still reads in its own direction. Up to three, 8 pt apart, the newest nearest the corner; with more, the oldest shown says "and 2 more" on a quiet line of its own under its words. One toast per piece of work, per thread: a thread's toasts are shown while it is open, and come and go with it at once.

It floats. Nothing under it is ever framed, laid out or drawn again as a toast comes, changes, grows or goes. It never takes the keyboard; a click on a toast is its own (it closes nothing: only × does) and a click beside it is the content's. One comes fading in as it rises 2 pt and goes fading out, over `Look.Timing.fade`; those that stay slide to their place over `Look.Timing.slide`; with reduced motion all of it is at once.

| State | Shows | Goes |
|---|---|---|
| Under way | "Copying 3 of 12 to docs" over "41 MB of 120 MB", the progress line 2 pt along its foot in the working ink at the share done, one action: Stop | when the work ends: the same toast then says what came of it. Work that ends within 0.3 s never shows one |
| Done | "Downloaded tide.bin" over "to Downloads", its action where it has one (Show in Finder), and × | by itself 4 s after it shows (`Look.Timing.toastStays`), kept while the pointer is over it, or when closed |
| Went wrong | the first line in `error` saying what happened and what was or was not added, Try again where sending again can help, and × | only when the person closes it or tries again |

Use it for nothing that needs an answer (that is a Sheet), nothing about the whole page (a Banner), and nothing that finished at once (the result is its own word).

### What is deliberately the platform's

The menu bar, right-click and ⋯ menus, the open-folder panel, window controls and full screen stay macOS's own. System menus take the accent the app declares in its asset catalog, the look's `focus`; a person's own accent choice in System Settings still wins, as it should.

## What enforces it

A rule nobody checks decays. Each rule below is a check in `ci/rules` or a test, run on every push, and fails the build with the file and line.

### Source rules (a screen may not write these)

| Rule | Fails on, outside `SailDesign` and the kit |
|---|---|
| `colours` | any colour literal or system colour: `NSColor(`, `RGB(0x`, `Tint(0x`, `.white`, `.black`, an alpha or blend factor written as a number |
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
| `lists`, `tooltips`, `ellipsis` | already on: raw table views (a SwiftUI view lists with its own); the system's tooltip (`toolTip`, SwiftUI's `.help`) and a SwiftUI Button or Menu whose label is an icon alone with no `.tip`; "…" in a label |

`tokens` (51 findings today) and `components` (14 findings) already exist in `ci/rules` and are switched off. The audit turns each rule on as its findings reach zero; a rule that is on never goes off.

### Tests of behaviour

- **Tokens are the table.** Every colour, corner, space, size and type style equals this page's value in both looks (extends `TokenTests`).
- **Contrast.** Text is 4.5:1 on each ground its note names; a label on a fill is 3:1; in both looks.
- **Nothing is filled at rest** but the primary action, turned over to ink, and the neutral wells.
- **Every control has every state.** For each kit control the test draws rest, hover, pressed, keys and disabled and requires each to differ from rest in the way the rule says.
- **The calm count.** `CalmTests` counts what each page draws turned over to ink, in `focus` and in `error`, and its neutral fills, by token.
- **Nothing is written during layout.** A view's `layout()` may set frames of its own subviews and nothing else; a test lays each screen out twice and requires the second pass to dirty nothing.

### The living gallery

The drive's kit sheet draws every component here in every state, in both looks, from the real Swift controls, on every build, and saves those frames when a step fails or `SAIL_DRIVE_FRAMES=all` asks for them. A test fails if a kit component has no specimen on the sheet. Those frames are the truth; this page is the contract they are checked against.
