# AGENTS.md

Sail is the orchestration layer around coding agents: one Incus container per project, a
SQLite control plane synced between an org's main box and each engineer's node, specs as the
unit of work, and a review loop that runs a build, reviewers and fix agents. Java 25, three
Maven modules (`sail-core`, `sail-harness`, `sail-infra`), one GraalVM native binary. Design
and contracts: `ARCHITECTURE.md`. Build, gates, migrations, releases: `CONTRIBUTING.md`.

## Build and test

- `ci/check quick` is the loop for a change: it formats, then runs every unit test of every
  module, compiling incrementally and without JaCoCo, in about two minutes on an 8-core box. It
  does not run the coverage gates, the `*IT` suites, the macOS suite or the native build, and it
  does not `clean`: a deleted or renamed class leaves its compiled `.class` in `target`, so after
  one, run the gate.
- `ci/linux-quick` is the Linux guard for any change to `clients/` or `ci/rules`: `ci/rules check` under mawk, then
  `swift build --build-tests` of SailKit on Linux, in a container it starts itself (docker; about two minutes warm, 3 cold).
  It is Clients' first Linux job, which SailKit on Linux waits for, so run it before pushing a Swift change from a Mac.
- `mvn clean verify` is the gate CI runs: every unit test, JaCoCo coverage gates, spotless and
  the quality gate (see "Quality gate"; two and a half to three minutes). `mvn spotless:apply`
  formats. Build offline with `-o` when the repository is warm.
- Before pushing: `mvn -o -Pintegration -Dsail.it.requireIncus=false clean verify`. It adds
  the multi-node integration tests (`*IT`); the incus-backed ones skip here and run in CI.
- One module and class: `mvn -o -pl sail-infra -am -Dtest=StageSkillsTest test`
  (`-am` is required, or sail-core resolves stale from `~/.m2`).
- Native binary: `JAVA_HOME=<graalvm-jdk-25> mvn clean package -Pnative -DskipTests` →
  `sail-infra/target/sail`.
- Log a long verify to a file and read its `BUILD` line and `Tests run:` totals; never judge
  it from a `| grep | head` pipeline.

## Working a slice (no PRs, vertical ownership)

- **Vertical slices, one agent end-to-end.** Features that span server + wire + client are built by
  one agent in one branch/commit, verified live against a local `sail-api` and `SailApp` before
  landing. Never split a feature horizontally into separate Server and Client agents polling a file.
- **No PR bookkeeping.** Work on `work/<name>` (for server/Incus changes that need Linux CI before
  landing: push `work/<name>`, wait for green Linux CI, fast-forward `main` and delete the branch)
  or test locally on the Mac and push straight to `main` for client-only changes. If `main` goes
  red on batched Mac CI, whoever broke it fixes forward first.
- **Specs & board.** Specs live in the sail database (`spec board`, `spec show <id>`,
  `spec comment <id> --body <text>`, `--question` when blocked). Never change a spec's status; sail
  does.
- **Review cap: 1–2 focused passes, not 6–7 rounds.** Use randomized/differential tests against real
  code to catch state-machine bugs; reserve review passes for correctness, security/auth, and
  deletions/simplicity.
- **No AI attribution anywhere:** no `Co-Authored-By` trailers, no "Generated with" lines.
- **Design before code:** name the classes that change, what is deleted, the one seam, and the
  risks. Past ~1,500 main-source lines, stop and split.
- **Changelog entries (`changes/README.md`):** user-facing changes add a one-line bullet in
  `changes/<name>.md` (never edit `CHANGELOG.md`, which `ci/changelog` folds at release). Internal
  test/CI cleanups on `work/**` branches do not require a changelog entry.
- A change to what a working install does updates `ci/fleet` in the same change.
- Stage files by name: never `git add -A`, never `git stash`. Push only on a green local gate;
  root-cause any red lane from its log (never re-run to green).
- **No wall-clock speed gates in functional tests.** Bound model and unit tests by work (seeds,
  operations, virtual clocks), never wall-clock runner speed. Performance figures are reported
  nightly and pre-release, never gating feature merges on shared cloud runners.

## Review

A reviewer owes the change nothing. A finding is shown from the code or from a run (the command
and its output), never asserted. The bar: functionally correct, reliable, covered, readable, one
abstraction a job, SRP, DRY, KISS, this file's conventions and nothing unnecessary. Each finding
has a severity, `file:line`, what is wrong, the evidence and the fix: BLOCKER for wrong behaviour,
a widened permission, a broken invariant or a test that cannot fail; MAJOR for a structural defect
by this file's bar, changed behaviour without coverage or a misleading document; MINOR for naming,
wording and small duplication. A review ends with what was checked and found sound.

## Shape of a change

The bar is the same for the agent that builds, the agent that reviews, the agent that fixes
findings and the person who merges: a change is judged on what it leaves behind, not only on
whether it works. Each of these is a finding at review and a reason not to merge:

- A gap in an existing mechanism fixed beside it instead of inside it: a second reconciler,
  probe, sweep or branch next to the one that already owns the case. Fold the case into the
  owner; if the owner cannot take it, the spec says why.
- A verb added to a facade that already has one of everything (`SailOperations`, `FdeCommand`,
  `ServerStartCommand.execute`, `SyncOperations`). New behaviour lands in the lane class for its
  domain; the facade delegates.
- A state compared or written as a string literal where an enum exists (`RunStatus`,
  `SpecStatus`); a stringly `kind` where an enum would do.
- A field set after construction (`use*` setters, `volatile` wiring) and the null guard it needs.
  One constructor, built whole.
- An overload, constructor or record copied with one more parameter. One parameter record, one
  constructor, static factories.
- Forwarding methods, hand-written `toMap()` bodies, a second parser for the same request, a
  second catch ladder. One seam, used from both sides.
- A test fake that re-implements a support class (`ScriptedShellExecutor`, `ManualClock`,
  `SyncBox`, `Fleet`), a private row builder, a copied preamble.
- Compatibility with an older release beyond its database, which `SchemaManager.MIGRATIONS`
  walks forward: a box of another protocol is refused at the sync hello, and nothing else reads
  what an older one wrote.

A refactor spec is behaviour-preserving and its bar is the net deletion it names; a feature spec
names the mechanism its behaviour folds into. Before merge: a full verify logged to a file, an
independent review of the delta against the spec's bar, the fix-reverting mutants that prove the
tests bite, and the deletion count in the body.

## Code

- No inline comments, in Java or Swift: only a documentation comment (Javadoc, `///`), and only
  for the non-obvious why. If code needs a comment to be understood, rename or extract instead.
- Modern Java: `var` for locals, records for values, sealed interfaces for alternatives,
  text blocks for multi-line strings, `List.of`/`Map.of` for constants, pattern matching,
  try-with-resources, `java.time`, `ProcessBuilder`. No wildcard imports (PMD fails them), no
  inline fully qualified names.
- The Mac app's screens are built from the design system in `sail-plan/DESIGN-SYSTEM.md`, the owner's
  approved contract, through the kit `clients/DESIGN.md` maps: a screen adds no colour, corner, size, spacing, font or
  control of its own.
  The app is a hybrid (`clients/DESIGN.md`, "Hybrid"): AppKit owns the application, the window, the
  main menu and the keys, and the terminal, the file editor and a message's text; new product UI is
  SwiftUI over `@Observable` models, taking the same tokens through `SailLook/LookUI.swift`, with
  the AppKit panes hosted in it. A SwiftUI view depends on the narrow values it shows, so a stream's
  event or an agent's words re-evaluate no part of the shell (`ShellModelTests` holds it).
- Shared seams are in `ai.singlr.sail.common` (`Ids`, `Strings`, `DateTimeUtils`); use them.
- Two runtime libraries, picocli and SnakeYAML Engine, and no more. Do not add a dependency.
- Every command is idempotent and offers `--dry-run` and `--json`. Every error says what
  happened and what to do.
- Untrusted input (names, paths, spec text, agent output) is validated once, at the edge,
  and reaches a shell only as an argument, never interpolated into script text.
- Every sentence Sail prints that names a command works when that command is pasted as printed,
  and a test proves it. A `--json` refusal carries the API's error code.
- No secret in any command line, log, event, test output or pull request body.
- The database is carried across an upgrade (`SchemaManager.MIGRATIONS`); nothing else of an
  older release is: no upgrade or reinstall polish.
- One rule, one place: every permission is `Access.decide` over the `Policy` table
  (`ai.singlr.sail.access`), every read of a row `ReadFilter`, every resource and its owners
  built by `Resources` from the facts its caller selects of the row, every door's credential
  resolved to its principal by `RoleRule.principal`, one `Actor` bound at each door, and every
  web and socket route declaring one `Gate` (`RouteGateSweepTest`): the router applies the box
  and people gates; a deciding gate names the action its operation decides. Every host command
  line is `SailCommandLine`'s, which reads as the box's person (`SailCommandLineTest`). A type
  rule (`ai.singlr.sail.authority`) names the actions a revision takes and keeps only its own
  facts. Nothing else reads a role, a lane, a scope or a capability to decide
  (`OneDecisionSweepTest`); a second derivation is a bug, not a convenience. The journal
  decides every write as it records the revision; a door asks `Access`, or the journal of the
  write it is about to make, never a write rule, and a rule never reads from the database the
  row it is deciding (it has `held`). The one exception is
  `MessageAuthority.post`: a post with no message to journal (the terminal's room pin, a room
  session's report) still answers to the message rule's own fact that a post is someone's, so
  those two doors ask the rule's post decision (`OneDecisionPointTest` pins them).
- The permission snapshot (`ai.singlr.sail.access.baseline`, the `*BaselineTest` corpora and
  their `access/baseline/*.tsv`) records every answer a cast of principals gets at the journal,
  main's commit, the event rule, the read paths and the doors, and each test fails on any cell that
  answers otherwise. A change that alters an answer on purpose re-records it with
  `-Dsail.access.baseline=record` (the command is in `Baseline`'s Javadoc), and the `.tsv` diff in
  its pull request is the list of what changed, cell by cell. The goldens a native client decodes
  (`ClientGoldensTest`, `clients/SailKit/Tests/Goldens`) are a snapshot of the same kind
  (`GoldenFiles`), re-recorded by the same switch.
- Prefer deleting over adding. The smallest change in the right place; a duplicated seam is
  a finding to fix in the same change. Finish a move end to end: the old path goes in the change
  that adds the new.
- Follow the patterns this repository has; add no new one without need.

## Tests

- Test behaviour through the production seam, with exact assertions (`assertEquals` on the
  whole message, never `contains` where equality is possible). No `Thread.sleep`: latches,
  callbacks, fake clocks with a horizon that throws. Every wait is bounded.
- Failing tests first, for every behaviour, and each test proven to bite: a mutant that reverts
  the fix turns it red (PIT, the `mutation` profile, for Java; by hand for Swift and the scripts).
- A fake answers only for what exists: a fake container that answered to any instance name once
  hid a bug.
- No network and no external service in a unit test. A test that fails once is a bug to
  root-cause with evidence; "flaky" is not a diagnosis and a rerun is not a fix.
- A Mac app test holds behaviour, not drawing: it never pins a frame, a pixel, a row height, a
  layout's arithmetic or the shell's wording. The shell's behaviour (destinations, Back and Forward,
  ⌘\, the company and its naming, the side panels' rows) is tested on its models with no window;
  how it looks is the owner's to judge from `swift run SailShots DIR` (`clients/SailApp`), which
  draws the SwiftUI shell offscreen in seconds. The drive finds the shell's controls by their
  accessibility identifiers (`ShellIDs`) and waits on the window's state, never on a frame; its
  `shell` run is the smoke run of the shell.
- A unit test of the Mac app never runs AppKit's own mouse tracking (a control's `mouseDown`) or
  posts events to the app's queue (`NSApp.postEvent`): with no `NSApp.run` under it, that stopped
  the main run loop and ended the suite's process (#499); real clicks and keys are the drive's.
- The drive's timing gates are of two kinds, and a new one is one of them, never a third. A
  figure taken over tries (`f-budgets`, `p-figures`) goes through `TimingGate`: the step takes its
  tries, the machine is read once over the union of their spans (`MachineReading`), and when the
  other processes left us under 5% of at least 100 ticks (idle plus our own share, so our own work
  never excuses itself) the step's gates are judged at twice their ceilings, a `::warning::` and the
  job summary name it, and the step is "not measured cleanly". The files flood's change p95 takes
  the same path, but its tries are a few milliseconds long and its reading is always too short, so
  it is judged at its ceiling. A single long wait (a flood, a split, the terminal's latency) is
  judged by `ours()`, less the time `MachineShare` proves the machine starved it, our share kept
  ours by the same `MachineShare.ourShare`. A ceiling sits outside the runner's own range as seen
  on main and other branches, with that range written beside it. Every run's figures, marks and
  reading are in `figures.tsv` and the job summary; `clients/SailApp/ci/figures-trend` prints
  main's last 30 runs as one series a figure.
  A budget on a clock (a latency, a hold, a wait) is one `Budgets.judge` is given as late, never
  as missed: with `SAIL_DRIVE_TIMING=report` (the hosted smoke drive's, in `clients.yml`; a build
  Mac's and the VM's drive leave it unset and gate) a late budget is said and does not fail its
  step, while what must hold on any machine (an echo received, a flood shown to its last bytes,
  a tab closed) fails it either way. Nothing passes or fails on a runner's speed there.
- Nothing a layout pass of the Mac app reaches (`layout()` and what it calls, `updateConstraints`,
  `viewDidLayout`, `resizeSubviews`, `setFrameSize`) changes what forces another pass: an intrinsic
  size, `preferredMaxLayoutWidth`, a label's text or font, a constraint's `constant` or `isActive`.
  AppKit then asks for another pass from inside one and ends the app (#502). A view whose height
  follows its width alone may invalidate its size when its width changes.
- A precondition a test then relies on (an index, a force, a returned view) is `try #require`,
  never `#expect`, which goes on; `TestRulesTests` holds the app's and SailKit's tests to it.
- A Mac app suite whose tests wait on the main actor beside long sweeps runs one at a time
  (`.serialized`, its reason beside it); the proof is a parallel repeat on the efficiency cores.
- Coverage: `ai.singlr.sail.api.*` is held to 100% line and method coverage; new classes
  anywhere should be fully covered in the same pull request. Gates never go down.
- Prompts, hook files and launch commands are pinned whole by golden tests; a change to them
  changes the golden text deliberately.
- A fake ends a connection as the real host does: it closes it, never shuts it down alone. On
  macOS a unix socket's `shutdown()` may not wake the other end's reader blocked in `recv()`; a
  close always does.
- Every close of a socket or pipe the kit makes goes through `Descriptors.close(_:as:)`. With
  `SAIL_DESCRIPTOR_WATCH` set (`clients/SailKit/scripts/suites rest` sets it) a close of a number
  that is no longer what the kit made leaves it open and fails the run, naming both owners and
  their stacks (`scripts/descriptor-watch` reads them from the run's output).
- A socket test waits for what it needs (a frame, a session's event, a held wait), never for a
  time: its suite's `.timeLimit` is its only bound. A client limit the test is not about is
  `Patience.answer`; a limit it is about is a sleep the test holds (`Timeline`) and lets pass; the
  time a terminal session decides on (an attempt's, an attachment's, an unpresented ticket's age)
  comes from the `now` the test hands it and moves; a fake reads what the client sends on a thread
  of its own. Once no SailKit test on macOS ended for 20 s (job 139714853398, cause unknown) and
  every wait of 5 s or 10 s that straddled it failed (#551); the lane's `stalls/` captures name the
  next one.
- A test that runs a container script for real (`flock`, `mv -T`, `/proc`) is
  `@EnabledOnOs(OS.LINUX)`: the release workflow runs the suite on macOS too.
- An Incus IT's Sail home logs (`target/it-home-*/.sail/logs`) ship whole in a failed lane's
  artifact, so nothing secret is ever written there: no token, no key, not a fake one that looks
  real.
- A change to a contract in `ARCHITECTURE.md` (the sync, loop and skill rows) changes the
  row and the tests it names in the same pull request.

## Quality gate

`mvn verify` fails on a size, coupling, import or architecture violation in main or test code
and prints the class, line, rule and its limit. Duplication is reported until its burn-down turns
it on. The gate is Helios's (`standardapplied/helios`), with its versions and limits. The rules a
script decides over the Swift's and the Java's text, with no build, are `ci/rules`' (below).

| Tool | Enforces | Where |
|---|---|---|
| Enforcer | Java 25 or later, Maven 3.9.14 or later, a version on every plugin | root `pom.xml` |
| PMD (`maven-pmd-plugin`, every module) | the limits below, main and test code | `config/quality/pmd-main.xml`, `pmd-test.xml` |
| CPD (same plugin, at the reactor root) | no block of 100 tokens or more repeated, main and test, within or across modules; reports only, until its burn-down | root `pom.xml` |
| ArchUnit (`architecture` module, build-only, never shipped) | one way to do each thing: module directions, the two runtime libraries, picocli in `sail-infra` only, `Clock.system*` only as a field's initial value, a UUID minted only by `Ids`, nothing `@Deprecated` | `architecture/src/test/java/.../ArchitectureRulesTest.java` |
| PIT (`mutation` profile, by hand) | which mutants a change's tests kill; it replaces hand-made mutants in a report | root `pom.xml` |

Gated today, failing at the first measured value shown:

| PMD rule | Measures | Fails at |
|---|---|---|
| `TooManyFields` | non-static, non-final fields of a class | 16 |
| `CouplingBetweenObjects` | distinct types a class uses in fields, locals and return types | 21 |
| `GodClass` | weighted methods (WMC ≥ 47), foreign data access (ATFD > 5) and low cohesion (TCC < 1/3) together; main code only | all three |
| `TooManyMethods` | methods of a class, not counting `get*`, `set*`, `is*`, `with*`; main code only | 26 |
| `SwitchDensity` | statements per `switch` label | 10 |
| `OnDemandImport` | `import a.b.*`, `import static a.B.*` | 1 |
| `AvoidDeeplyNestedIfStmts` | depth of nested `if`; test code (main code is pending) | 3 |

Still to burn down, each family its own pull request in this order, with what it broke on
1b2ff7fa5. Their rules wait in `config/quality/pmd-main-pending.xml` and `pmd-test-pending.xml`,
which no build analyses; a family's pull request moves its rules, unchanged, into the gated file,
and the pending files only shrink. `config/quality/helios-pmd-main.xml` and `helios-pmd-test.xml`
are Helios's two rule files verbatim, which no build reads. `RuleSetsTest` (architecture) holds the
gated and pending sets of each kind together to them: every rule is in exactly one of the two and
equals Helios's in every attribute, property and XPath, only its message aside (and Helios's
test-helper package read as `ai.singlr.sail.test`), so a rule deleted, weakened or in both fails.

1. The wall clock read statically (8 reads in 5 classes), an `HttpClient` built outside one
   factory (11 classes), `Thread.sleep` outside one sleeper (17 sites): ArchUnit rules.
2. Top-level types named `*Util`, `*Utils`, `*Helper`, `*Helpers` or `*Manager` (10, `DateTimeUtils`
   among them).
3. `ProcessBuilder` outside `engine.ShellExecutor` and `pty.Pty` (102 uses in 23 classes).
4. Time in tests, through one `ai.singlr.sail.test.Await` with `LineSink` and
   `FeedableInputStream`: `TimedWaitInTest` (314), `ClockReadInTest` (251), `PipedStreamInTest`
   (46), `SleepInTest` (14).
5. Duplication: 104 blocks, 12 of them in main code.
6. Method-level complexity, per module: `CognitiveComplexity` 15 (80 main, 31 test),
   `CyclomaticComplexity` 15 a method and 80 a class (110, 10), `NPathComplexity` 200 (49, 5),
   `AvoidDeeplyNestedIfStmts` 3 (13 main), `NcssCount` 60 a method and 600 a class (18 main),
   `ExcessiveParameterList` 10 (51, 2).
7. Test size: `NcssCount` in test code, 60 a method and 600 a class (36).

The classes that broke the class-level rules when the gate went on (118 classes and 186 rule
breaks, measured on main d5ffc5e9a) are listed once in `config/quality/pmd-exclusions.properties`,
each with only the rules it broke. Test classes that break a class-level rule (coupling, too
many fields) are listed in the same file on the same terms; test-class size is not a listed rule
and is burned down in its own pull request.

### The rules a script decides (`ci/rules`)

`ci/check rules [BASE]` (`ci/rules check`) decides these with no build, in about a second on the devbox; it
reads a rule not yet on only to its first finding. CI runs it in the
first job of both workflows (`What the change touches`), which every other job needs, so no lane,
and no macOS lane, starts on a change that breaks one; a pull request's run gives it where the pull
request left main, the first parent of the merge it checked out (`ci/check base`), which also holds
the pull request to its entry. It fails on a finding of a rule
that is on, and on a rule not yet on that finds nothing, whose findings it only counts. A finding
is one line, `file:line: rule: what it found: the rule's sentence`; `ci/rules list` prints each
rule, whether it is on, and its sentence. One lexer reads the Swift under `clients/` and the Java
under `*/src/`, so nothing in a string literal or a comment is taken for code (Swift's nested block
comments, raw and multi-line strings and their interpolations, whose code is code; Java's text
blocks and character literals). `CiRulesTest` holds each rule to an offending and a clean fixture.

| Rule | On | Decides | Where, and what is exempt by role |
|---|---|---|---|
| `ellipsis` | yes | A menu item's or a button's label names its action, with no "…", "..." or `\u{2026}`; progress text keeps its ellipsis. Decided on a literal given as a label of the app's controls, on its call's line or a later one, on either side of a conditional (chained or in parentheses too) or after a `??`: `SailButton`'s title and `label:`, `LinkButton`'s title, `SailList.Action`'s title, `Sheet`'s and `WorkspacesModel.Question`'s `confirm:`, `Card.show`'s `button:` and `second:`, `Confirmation.ask`'s `action:`, `Command`'s `title:`, the menu bar's `item`, `directed` and `submenu` (`ShellApp.menu()`), AppKit's `NSMenuItem`, `NSMenu` and `NSButton` titles and `addItem`, `insertItem` and `addButton(withTitle:)` | `clients/*/Sources/`; the drive, `SailTestPasskey` |
| `lists` | yes | An AppKit list is a `SailList` and its rows are its (a SwiftUI view lists with SwiftUI's own): an AppKit table, outline, collection, row or cell view made (called, through `.init`, qualified by `AppKit.`, or as a declared type's `.init()`) or inherited, also on the line after the class's colon | `clients/*/Sources/` outside `clients/SailApp/Sources/SailControls/`; the design system, the drive, `SailTestPasskey` |
| `tooltips` | yes | A view says what it is on hover with the app's tooltip (`clients/SailApp/Sources/SailControls/Tooltip.swift`: an AppKit view's `view.tip`, a SwiftUI view's `.tip`), never the system's: SwiftUI's `.help`, or `toolTip`, `addToolTip`, `removeToolTip` or `removeAllToolTips` named anywhere but on a menu item called `item` (`item.toolTip`) whose last declaration in the file before it makes it an `NSMenuItem` (`let item = NSMenuItem(`, `_ item: NSMenuItem`), which the system draws with its menu; and a SwiftUI `Button` or `Menu` that takes its label from a closure (`Button { } label: { }`, `Button(action:) { }`, `Menu { } label: { }`), whose label holds an `Image`, `LineIconView`, `RailSymbol` or `GlyphView` and no `Text` or `Label`, has a `.tip` in its modifiers, read to the end of its statement. It cannot see an icon behind a view of a screen's own (`CompanyFace`, `Avatar`), nor a button inside another's label or menu | `clients/*/Sources/`, the drive too |
| `corners` | yes | A corner is a step of the one scale (`clients/DESIGN.md`, "Corners"), written `Look.Corner.*`: the value given to any name that says `corner`, `radius`, `radii` or `rounding` (`cornerRadius =`, `xRadius:`, `radius:`, `static let corner =`, `raised.radius =`, with or without a type), read to the end of its argument, holds no number but 0 (`7`, `CGFloat(7)`, `big ? 12 : 8`, `side / 2`) unless it is a step alone or with an offset added or taken (`Look.Corner.surface + 3`, `Look.Corner.inside(…)`, `Look.Corner.full(…)`), or a named radius with one (`radius - 0.5`, a stroke inside its shape); a step multiplied or divided is a finding | `clients/*/Sources/`, the drive and the design system too; `SailDesign/Look.swift` (the scale) and the files that draw a glyph's own geometry: `SailDesign/LineIcon.swift`, `SailControls/BrandMark.swift`, `SailControls/Spinner.swift`, `SailSurface/BoxDrawing.swift`; a shadow's or a blur's radius is not a corner |
| `colours` | yes | A view takes its colours from the design system (`clients/DESIGN.md`, "Colour"): no colour made from numbers or named in the catalogue (`NSColor(red:`, `NSColor(named:`, `#colorLiteral`, `RGB(0x`, `RGB(red: 255`, `Tint(0x`), no system colour but `.clear`, qualified or after a bare dot (`NSColor.labelColor`, `CGColor.black`, `.labelColor`, `.systemBlue`; an attributed string's keys such as `.foregroundColor` are no colours), no `.white` or `.black`, and no number between 0 and 1 in what an alpha, an opacity, a dimming, a fraction or a blend is given, by a name of the view's own too (`alpha:`, `alphaValue =`, `opacity =`, `withAlphaComponent(`, `static let dimmed =`, `withFraction:`, `blended(toward:by:)`), read to the end of its argument: dimming is `Look.dim`, a scrim `look.scrim`, a tone at a strength a paint of the design system. What AppKit draws itself (the fill of a selection without the keys, named to draw the look's over it; a menu item's disabled and highlighted words) is named only by `SailControls/Drawing.swift` and `SailControls/SailList.swift`. A line rule does not see a number behind a name that says nothing (`low: 0.3`) or a quotient (`alpha: 45 / 100`) | `clients/*/Sources/`; the design system (`clients/SailKit/Sources/SailDesign/`, `SailVT/Palette.swift`, `clients/SailApp/Sources/SailLook/`), the drive, `SailTestPasskey` |
| `depth` | yes | A shadow is `Look.Shadow.raised` or `.floating`, cast by `ShadowView`: `shadowOpacity`, `shadowRadius`, `shadowOffset`, `shadowColor`, `shadowPath`, `setShadow(`, `NSShadow` or `hasShadow = true` named anywhere else | as `colours`, and `clients/SailApp/Sources/SailControls/ShadowView.swift`, which draws the two |
| `motion` | yes | A duration is a step of `Look.Timing`: what a name that says duration, delay, interval, period or seconds (a view's own `static let seconds =` and `period: Double =` as AppKit's `duration =`, `withTimeInterval:`, `afterDelay:`, `setAnimationDuration(`), an `asyncAfter(deadline:` or a `sleep(for:` is given, read to the end of its argument, holds no number but 0 unless it names a step, which may be scaled (`Look.Timing.pulse / 2`) and added to what is no number (`.now() + Look.Timing.keep`). A line rule does not see `.seconds(n)` given to another name: a deadline of a process or a request is written so too (`static let deadline = Duration.seconds(300)`) | `clients/SailApp/Sources/` and `clients/SailPhone/Sources/` (the phone's kit `SailTouchLook` included); `SailLook`, the drive, `SailTestPasskey`, and the phone's demo targets (a module with `Demo` in its name: scripted fake servers, tooling as the drive is) |
| `curves` | yes | A screen names no curve and no spring (`sail-plan/DESIGN-SYSTEM.md` sections 3.7 and 9): it asks its kit for a motion (`TouchMotion` on the phone, `KitMotion` and `Motion` on the Mac). SwiftUI's `.easeIn`, `.easeOut`, `.easeInOut`, `.snappy`, `.smooth`, `.bouncy`, `.spring`, `.interpolatingSpring` and `.interactiveSpring` after a dot, called or bare (`withAnimation(.snappy)`), Core Animation's `.easeInEaseOut`, and `.timingCurve(`, each also as `Animation.`'s (`Animation.spring(`); `.linear` when it is called (`.linear(duration:`), when it is `Animation.linear`, or bare on a line that names an animation or a transition (`.animation(reduced ? nil : .linear, value:`), so a filter's, a gradient's (`.linearGradient(`) and a kit curve's own case (`Fade(curve: .linear)`) are none; SwiftUI's `Spring(`, `CAMediaTimingFunction(` and `UIViewPropertyAnimator(` made (through `.init(` too), `CASpringAnimation` and `UISpringTimingParameters` named, and `UIView.animate(` and its kin (`animateKeyframes(`). A spring stepped by arithmetic on a display link (the phone drawer's, `SailPhoneShell/DrawerSlide.swift`) names none. What it cannot see: a bare `.linear` on a line of its own under a `withAnimation(` above it, a curve made by `.init(name:` with a `.linear`, SwiftUI's `.default`, and a `withAnimation {` that takes the system's default | `clients/*/Sources/`; the kits where the curves are defined (`clients/SailPhone/Sources/SailTouchLook/`, `clients/SailApp/Sources/SailControls/Motion.swift` and `SailControls/Kit/Kit.swift`), the design system as `colours` reads it, the drive, `SailTestPasskey` |
| `waits` | yes | A wait is shown by the kit's loader and spinner (`TouchLoader` and `TouchBusyMark` on the phone, the loader and `Spinner` of `SailControls` on the Mac; `sail-plan/DESIGN-SYSTEM.md` sections 3.6, 3.7 and 9), never the system's: `ProgressView`, `UIActivityIndicatorView` or `NSProgressIndicator` named, and `.redacted(`; a longer name (`ProgressViewStyle`, `TouchProgressView`, `.unredacted()`) is none | `clients/*/Sources/` outside the two kits (`clients/SailPhone/Sources/SailTouchLook/`, `clients/SailApp/Sources/SailControls/`); the design system as `colours` reads it, the drive, `SailTestPasskey` |
| `type` | yes | Text is set by a style's name (`clients/DESIGN.md`, "Type"), `TextStyle.*`, and a face's maker takes its own face's styles by type: no AppKit font asked for by a size (`systemFont(`, `boldSystemFont(ofSize:`, `messageFont(ofSize:`, any `…Font(ofSize:` but the menu's own at the system's size 0), none by name or from a descriptor (`NSFont(name:`, `NSFont(descriptor:`, `NSFont.init(name:`), none resized (`.withSize(`, `toSize:`), no SwiftUI `.system(size:`, no Core Text font made (`CTFontCreateWith…(`, `CTFontCreateCopy…(`; `CTFontCreateForString`, which takes no size, is allowed), no `codeFont` or face's `.font(` given a number, and no `points:`, `pointSize:` or `ofSize:` written as a number but 0. A style's weight may change (`.small.weighted(.medium)`), never its size | `clients/*/Sources/`, the drive and the design system too; `clients/SailApp/Sources/SailLook/InterfaceFont.swift` alone asks AppKit for a font by a size, and `LabelFont.swift`, `TitleFont.swift` and `TerminalFonts.swift` beside it alone make a Core Text font (the two faces read from files, from a style; the terminal's, from its own size) |
| `menus` | yes | An AppKit view's system menu is made by the one builder (a SwiftUI view's is SwiftUI's `Menu`) and a floating box is the kit's `Popover`: an `NSMenu`, `NSMenuItem`, `NSPanel` or `NSPopover` made as `lists` reads it (`NSMenu(`, `NSMenuItem.init(`, `AppKit.NSMenu(`, `let item: NSMenuItem = .init(`); a menu named, subclassed or given a separator (`NSMenuItem.separator()`) is not one made | `clients/*/Sources/` but the design system, the drive and `SailTestPasskey`; a menu outside `SailControls/SystemMenu.swift`, a panel or an `NSPopover` outside `SailControls/Popover.swift` and `SailControls/Tooltip.swift` (the tooltip is a component of its own) |
| `spacing` | yes | Layout spacing is a step of `Look.Space` (`clients/DESIGN.md`, "Spacing and size") and a component's own metrics are its size type's in `SailDesign`: what a name with the word gap, pad, padding, inset, margin, spacing, top, bottom, leading, trailing, left, right, sides, above, below, under, horizontal, vertical, indent or air among its own (`gap =`, `static let listInset =`, `padding: CGFloat =`, `spacing =`, a tuple's `top:`, an argument's `below:`, `edgeInsets = NSEdgeInsets(top:`) is given, read to the end of its argument, holds no number but 0 (`7`, `wide ? 14 : Look.Space.m`, `width - 12`, `10 + Look.hairline`), unless the number halves or doubles (`(width - column) / 2`, `2 * Look.controlRoom`). In the controls and the screens (`clients/SailApp/Sources/SailControls/`, `SailShell/`) it also reads what a frame is laid from: a number added or taken (`x: start + 15`, `10 - y`, `y += 6`) and a bare number an `x:`, a `y:`, a `dx:`, a `dy:` or a constraint's `constant:` is given (`insetBy(dx: 4.5, dy: 4.5)`, `constant: 14`); there three numbers are allowed, 0, the half a hairline is centred by (`0.5`) and a stroke's or a step's `1`; a number that scales (`2 * pad`, `width / 3`) is a factor it does not read, nor one taken from a `rawValue` (a constraint's priority, no length). What it cannot see: a spacing declared under a name with none of those words (`edge = 6`, `nameLeast = 130`); a number passed with no label or under another (`spacer(12)`, `width: 46`, `equalToConstant: 30`) or returned bare; a step scaled off the scale (`3 * Look.Space.s`); frame arithmetic outside those two folders (`SailLook`, `SailTerminalView`); and the design system's own metrics in `SailDesign`, which it does not read at all: a component's off-step numbers (a button's padding 10 / 14 / 18, a row's margin 6, a tooltip's 11) are declared there once, each with its reason, and held by the kit's value tests | `clients/SailApp/Sources/` outside the design system as `colours` reads it and the drive, and `clients/SailPhone/Sources/` outside its kit (`SailTouchLook`, where the phone's shared measures are named: `TouchMeasure`) and its demo targets (a module with `Demo` in its name); an enum case's pattern (`case .bottomLeading:`) is no name |
| `sizes` | yes | A height belongs to a component (`Look.Size`, `ButtonSize`, `FieldSize`, `RowStyle`, `TilePaint`; `clients/DESIGN.md`, "Spacing and size"): what a name with the word height, row, bar, tile, header or control among its own is set to or declared as (`static let row =`, `headerHeight: CGFloat =`, `bar.height =`, a default `height: Double =`, a label of a tuple a `let` or a `var` is given on that line, `nested = (height:`) holds no number from 1 to 99 outside a call's arguments, but one that halves or doubles. It reads declarations, so it cannot see a height passed as an argument (`NSRect(… height: 28)`, `equalToConstant: 30`), one inside a call (`max(row, name + 8)`), one under another name (`item = 42`, `least = 40`) nor a width | the screens: `clients/SailApp/Sources/SailShell/`, and `clients/SailPhone/Sources/` outside its kit (`SailTouchLook`) and its demo targets |
| `kit` | yes | A SwiftUI view outside the kit is built from the kit's controls (`clients/DESIGN.md`; `sail-plan/DESIGN-SYSTEM.md` section 5), read in a file with an `import SwiftUI` line: no SwiftUI `Menu {` or `Menu(` (`SwiftUI.Menu(` too), `Picker(` but the AppKit `Picker(look:` of `SailControls`, `.pickerStyle(`, `.contextMenu`, `.popover(isPresented:` or `(item:`, `TextField(`, `SecureField(`, `TextEditor(` or `Toggle(`; a name qualified by another type (`Kit.Menu(`, `Kit.TextField(`), a longer name (`SailTextField(`, `SystemMenu(`, `SidebarToggle(`) and a type declared under the name are none; `.buttonStyle(` given anything but `SailButtonStyle` or `TileStyle`; `Color(red:`, `(white:`, `(hue:`, `(nsColor:`, `(cgColor:`, `(.sRGB` or any `(.member`, or a named asset (`Color("…")`); `Color.primary` and the other system colours, and the same after a bare dot as the first argument of `.foregroundColor(`, `.foregroundStyle(`, `.fill(`, `.background(`, `.tint(`, `.stroke(` or `.strokeBorder(` (`.primary`, `.secondary`, `.red`, `.white`, `.black`, `.gray`, `.accentColor`, `.tint`; `.clear` is allowed); `Image(systemName:` and any `systemImage:`. What it cannot see: a `.popover(` or a `.buttonStyle(` whose argument starts on a later line (the first is missed, the second a finding), an AppKit `Picker` made with `look:` on a later line (a false finding), a system colour held in a variable or given after another argument, and a SwiftUI `Menu` or `Picker` aliased under another name. `.help(` is `tooltips`'. The screens built before the kit are listed in `ci/kit-allowlist`, whose files it does not judge, until their slice restyles them (Rules of the gate); `ci/rules allowlist kit > ci/kit-allowlist` rewrites the list from the tree | `clients/SailApp/Sources/` outside `SailControls/` (the kit), the design system (`SailLook/`; `SailDesign` is `SailKit`'s), the drive, `SailTestPasskey`, `SailShots` and `SailGallery` |
| `shortcuts` | yes | A keyboard shortcut is declared once, in the registry (`clients/SailKit/Sources/SailDesign/Keys.swift`; `sail-plan/DESIGN-SYSTEM.md` sections 6a and 9), which menus, tooltips and handlers read: no non-empty string given to a `keyEquivalent =`, to a `key:` or `shortcut:` argument or to a `KeyEquivalent(`; no `keyEquivalentModifierMask =` set to a literal; no `.keyboardShortcut(`, `Shortcut.said(` or `onKeyPress(` on a character; no key glyph (`⌘` `⌥` `⇧` `⌃`) inside a string. What it cannot see: a key held in a variable first, and an argument that starts on a later line | every Swift source outside `SailControls/` (the kit), the design system, the drive, `SailTestPasskey`, `SailShots`, `SailGallery`, `SailKitSheet` and `SailAPI/Shortcut.swift` (the formatter the registry says its keys with) |
| `touch` | yes | On the phone a row's or a tile's press and every shadow are `SailTouchLook`'s: no type or extension conforming to `ButtonStyle` or `PrimitiveButtonStyle` (single- or multi-line, including generics and extensions) no SwiftUI `.shadow(` modifier, and no system style given to a button, which answers a press with nothing of ours (`sail-plan/DESIGN-SYSTEM.md` section 3.7): `.buttonStyle(.plain)`, `.buttonStyle(.borderless)`, the argument on its line or opening the next line of code, and `PlainButtonStyle` or `BorderlessButtonStyle` named. What it cannot see: an unqualified `shadow(` inside an `extension View`, and a `.shadow` whose `(` starts on a later line | `clients/SailPhone/Sources/` outside `clients/SailPhone/Sources/SailTouchLook/` (demo targets included) |
| `haptics` | yes | On the phone a screen asks the kit's `Haptic` by meaning, never a generator (`sail-plan/DESIGN-SYSTEM.md` sections 3.7 and 9): `UIImpactFeedbackGenerator`, `UINotificationFeedbackGenerator`, `UISelectionFeedbackGenerator` or `UIFeedbackGenerator` named, and SwiftUI's `.sensoryFeedback(`. What it cannot see: Core Haptics (`CHHapticEngine`) and a system sound | as `touch` |
| `symbols` | yes | On the phone a symbol is one of the kit's list (`Symbol` in `clients/SailKit/Sources/SailDesign/Kit/KitIcon.swift`, each an outline, and `BarSymbol` in a bar; `sail-plan/DESIGN-SYSTEM.md` section 9), drawn by the kit's `Image(_:)`, `Label(_:symbol:)`, `Button(_:symbol:)` and `UIImage(symbol:)`: `systemName:` or `systemImage:` given, whatever to. What it cannot see: a symbol's name kept as a string and handed to the kit, and a `.symbolVariant(.fill)` | as `touch` |
| `sleeps` | yes | A Swift test waits for the event it needs, never for time: a call of `Task.sleep`, `Thread.sleep`, `usleep`, `nanosleep`, `sleep`, or a `ContinuousClock()` or `SuspendingClock()` `sleep` | `clients/*/Tests/`; a fake clock's own `sleep`, declared or called on it; the two files of the checks against a real server, `RealRunnerTests.swift` and `LiveSupport.swift`, where a ticket's age, a rate limit's wait and a sandbox's start are real time |
| `changes` | yes, a pull request's | Its entry (`ci/changelog check BASE`): on `agent/<name>` it adds or edits `changes/<name>.md` and adds no other; on a branch of another name it adds at most one and adds or edits one; it may edit another entry, never delete or rename one; it never edits `CHANGELOG.md` | a push to main, where the release folds, has no base |
| `comments` | not yet | "No inline comments" (Code): a `//` or `/* */` comment that is not `///` or `/** */`; a `// MARK:` is one | Swift under `clients/`, Java under `*/src/`; a `Package.swift`'s first-line tools-version, a Java file's licence header (a block comment opening its first line) |
| `tokens` | not yet | A view takes its fonts, spacing, radii and edge widths from the design system, never a literal: no font constructor, no literal but 0 for `spacing`, `NSEdgeInsets`, `cornerRadius`, `x`/`yRadius`, `lineWidth` or `borderWidth` | `clients/*/Sources/`; the design system (`clients/SailKit/Sources/SailDesign/`, `SailVT/Palette.swift`, `clients/SailApp/Sources/SailLook/`), the drive, `SailTestPasskey` |
| `components` | not yet | An AppKit button, editable field (`NSTextField()`, `(string:)`, `(frame:)`, secure or search) or alert made as `lists` reads it, a subclass of one or of a panel, or a `beginSheet`: a view uses `SailButton`, `SailTextField` or `Sheet`; a panel made is `menus`' | as `lists` |
| `function-lines` | not yet | A function is at most 80 code lines (not blank, not only a comment) | Swift under `clients/` |
| `parameters` | not yet | A `func` or `subscript` takes at most 6 parameters | Swift under `clients/`; an `init`, which takes its type's stored properties |
| `nesting` | not yet | A function's body nests at most 4 blocks deep | Swift under `clients/` |
| `file-lines` | not yet | A file is at most 800 code lines | Swift under `clients/` |

What a script cannot decide, a reviewer holds to the same sentences: a bare number used as a
size or a spacing in frame arithmetic or an anchor; a view that styles a primitive it did not
make; a label set after construction (`.title =`) or passed in a variable. Every record a `--json`
verb prints has its entry in
`sail-infra/src/main/resources/META-INF/native-image/ai.singlr/sail-cli/reflect-config.json`, and
a new one joins
`PtySelfTestCommand.jsonProbeValues()`: `CliJsonReflectionTest` (sail-infra) reads the records from
those values and their components' declared types, so a record printed outside the probe is the
reviewer's to catch.

A lesson from a red lane ends as a sentence here and, where a script can decide it, as a rule of
`ci/rules` with its two fixtures, in the pull request that fixes the lane.

### Rules of the gate

- **Fix the code, never the gate.** No limit is raised, and no rule moves back to a pending file.
- **No suppression in source.** Neither PMD's suppression comment, CPD's `CPD-OFF`/`CPD-ON`
  comments, nor a `@SuppressWarnings` naming a PMD rule, `PMD` or `all`. PMD honours these however
  they are spelled (concatenated, in a constant, through a unicode escape) and has no switch to
  turn them off, so `ci/exclusions` fails, naming file and line, any Java line holding `NOPMD`,
  `CPD-OFF` or `CPD-ON`, a `@SuppressWarnings` that is not one line of lowercase literals such as
  `@SuppressWarnings("unchecked")`, `"all"` in one, or a printable ASCII character written as a
  unicode escape (a control character such as `\u001b` stays allowed). That check needs no history
  and runs first, in `sail-infra`'s Linux unit job and in `ci/check full`.
- **The exclusions file only shrinks.** No class is ever added to it and no rule to an entry. A
  spec that works in a listed class splits it and deletes its entry. `ci/exclusions` (run by
  `sail-infra`'s Linux unit job and `ci/check full`) fails a change whose file names a
  `class=rule` pair its merge base's does not, or names a class on two lines. PMD reads the file
  as Java properties, which also take `:` or a blank as the separator, join a line ending in `\`,
  read escapes and end a line at a lone carriage return, so `ci/exclusions` also fails any line
  that is not a `#` comment, blank, or exactly `fully.qualified.Class=Rule1,Rule2` from the first
  column: what it accepts, Properties reads as it does. `ExclusionsShrinkTest` (architecture) reads
  every module's PMD reports, which the exclusions do not filter, and fails on an entry whose
  class no longer breaks a rule it lists; the change that cleared it deletes it.
- **A rule of `ci/rules` is on or not yet, never in part.** It has no list of tolerated sites; a
  file it must not judge is named once, in the script, by its role. One exception: `kit`, switched
  on before the screens built without the kit are restyled, which happens slice by slice, skips the
  files `ci/kit-allowlist` names. That list only shrinks: `ci/rules check` fails on a file listed
  that is gone or that the rule finds nothing in, so the slice that clears a file takes it off. The pull request that clears a
  rule moves its name from `NOT_YET` to `ON` in `ci/rules` and turns its row above on:
  `ci/rules check` fails on a rule not yet on that finds nothing, so it fails that pull request,
  whichever lanes it runs, until it does. A control that takes a label a person presses or
  chooses adds its `callee:argument` to `LABEL` in `ci/rules`, with an offending fixture, in the
  pull request that adds the control.
- **Adding an ArchUnit rule.** A spec that establishes or consolidates a pattern adds one `@Test`
  to `ArchitectureRulesTest`, named for the rule, whose `because` names the one allowed way. A new
  module is added to `architecture/pom.xml` and to `ExclusionsShrinkTest`'s modules.

### Running it

```bash
ci/check full                                             # everything, as CI's Linux unit jobs run it together
mvn -o verify -DskipTests                                 # enforcer, PMD and CPD only
mvn -o pmd:aggregate-cpd@cpd pmd:aggregate-cpd-check@cpd-check   # duplication alone, in seconds
ci/check exclusions                                       # no suppression in source; the exclusions against where they left origin/main
ci/check rules "$(git merge-base origin/main HEAD)"      # the rules ci/rules decides, and this change's entry from where it left main
ci/rules run tokens                                       # one rule's findings, on or not yet (ci/rules list names them)
mvn -o -Pmutation test-compile org.pitest:pitest-maven:mutationCoverage -DtargetClasses=<classes> -DtargetTests=<tests> -DfailWhenNoMutations=false -Dpmd.skip=true -Dcpd.skip=true -Dspotless.check.skip=true   # mutation score, by hand
```

Never add `-q`: what to fix is logged as warnings (`PMD Failure: <class>:<line> Rule:<rule>
<message>`), only the summary as an error. Reports: `target/pmd.xml` (main),
`target/pmd-test/pmd.xml` (tests) and, at the root, `target/cpd/cpd.xml`. CPD reads the
reactor's sources, so a `-pl` build checks no duplication. The rule sets resolve through
`${maven.multiModuleProjectDirectory}`, the root that holds `.mvn/`. The `architecture` module's
tests run in `verify`, after every module has written this build's reports, so `mvn test` and
`mvn package` do not reach them. CI runs the gate in the Linux unit jobs (`ci/check unit`;
`sail-infra`'s adds `ci/exclusions`, `architecture` and CPD); the macOS jobs run the tests alone.
A job's install of its upstream modules skips PMD, except `sail-infra`'s Linux job, which needs
their reports and writes them without judging; each module's own job judges it.

## Gotchas

- The live database survives every upgrade: the baseline (`SchemaManager.BASELINE`) is frozen,
  and a schema change is one entry appended to `SchemaManager.MIGRATIONS`, never an edit, an
  insert or a reorder, with a test that seeds the release before's database and walks it
  (`CONTRIBUTING.md`, "Database migration policy").
- `sail upgrade` runs the old binary; a fix to the upgrade path only takes effect one
  release later unless it rides `migrate`, which the new binary runs.
- Hook scripts drain stdin before anything else, or the hook writer gets `EPIPE`.
- `gh run view --log` truncates a job's log at about 5,000 lines. The whole log is
  `gh api repos/standardapplied/sail/actions/jobs/<jobId>/logs`.
