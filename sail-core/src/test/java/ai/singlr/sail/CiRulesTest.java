/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

/**
 * {@code ci/rules}, the rules a script decides over the sources, each over one offending and one
 * clean fixture in a real repository holding the scripts, and over this repository itself, where
 * {@code ci/rules check} holds every rule on and fails a rule not yet on that finds nothing.
 */
class CiRulesTest {

  private static final Path ROOT = Path.of("..").toAbsolutePath().normalize();
  private static final String PANE = "clients/SailApp/Sources/SailShell/Pane.swift";
  private static final String KIT = "clients/SailKit/Sources/SailAPI/Kit.swift";
  private static final String SCREEN = "clients/SailApp/Sources/SailShell/Board.swift";
  private static final String PHONE = "clients/SailPhone/Sources/SailPhoneX/Pane.swift";
  private static final String ALLOWLIST = "ci/kit-allowlist";
  private static final String TEST = "clients/SailKit/Tests/SailAPITests/KitTests.swift";
  private static final String JAVA = "sail-core/src/main/java/ai/singlr/sail/A.java";
  private static final String EXCLUSIONS = "config/quality/pmd-exclusions.properties";
  private static final String LOCAL = "ci/check rules \"$(git merge-base origin/main HEAD)\"";
  private static final String DIFF_STEP =
      """
            - id: diff
              env:
                EVENT: ${{ github.event_name == 'push' && github.ref != 'refs/heads/main' && 'branch' || github.event_name }}
                BASE: ${{ steps.base.outputs.base || github.event.before }}
              run: ci/changes "$EVENT" "$BASE" >> "$GITHUB_OUTPUT"
      """;
  private static final String BASE_STEP =
      """
            - id: base
              if: github.event_name == 'pull_request' || (github.event_name == 'push' && github.ref != 'refs/heads/main')
              run: |
                if [[ ${{ github.event_name }} == pull_request ]]; then
                  ci/check base >> "$GITHUB_OUTPUT"
                else
                  git fetch --no-tags origin main:refs/remotes/origin/main
                  echo "base=$(git merge-base origin/main HEAD)" >> "$GITHUB_OUTPUT"
                fi
      """;
  private static final Pattern CI_STEP =
      Pattern.compile(
          "- name: The rules a script decides\n\\s+env:\n\\s+BASE: (.+)\n\\s+run: (.+)\n");
  private static final String CHANGES =
      "A pull request adds or edits its own entry, changes/<name>.md of its branch agent/<name>,"
          + " adds or deletes no other, and never edits CHANGELOG.md.";
  private static final String MANY =
      "func many(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) {}\n";
  private static final String DEEP =
      """
      func deep() {
          if a {
              for b in c {
                  while d {
                      do {
                          let e = f.map { $0 }
                      }
                  }
              }
          }
      }
      """;
  private static final String HELD =
      "ci/rules: held: ellipsis lists tooltips corners colours depth motion curves waits type menus spacing sizes kit shortcuts touch haptics symbols sleeps.\n";
  private static final String HELD_WITH_ENTRY =
      "ci/rules: held: ellipsis lists tooltips corners colours depth motion curves waits type menus spacing sizes kit shortcuts touch haptics symbols sleeps changes.\n";
  private static final Map<String, String> SAY =
      Map.ofEntries(
          Map.entry(
              "comments",
              "No inline comments: a documentation comment (/// or /** */) says a non-obvious why;"
                  + " otherwise rename or extract."),
          Map.entry(
              "sleeps",
              "A Swift test waits for the event it needs, never for time: no Task.sleep, Thread.sleep,"
                  + " usleep, nanosleep or sleep."),
          Map.entry(
              "ellipsis",
              "A menu item's or a button's label names its action, with no \"…\" or \"...\"; progress"
                  + " text keeps its ellipsis."),
          Map.entry(
              "tokens",
              "A view takes its fonts, spacing, radii and edge widths from the design system:"
                  + " Look (clients/SailKit/Sources/SailDesign/Look.swift) and the fonts of"
                  + " clients/SailApp/Sources/SailLook/, never a literal."),
          Map.entry(
              "components",
              "A view outside clients/SailApp/Sources/SailControls/ neither makes nor subclasses an"
                  + " AppKit button, editable field, alert, panel or sheet: it uses SailButton,"
                  + " SailTextField or Sheet."),
          Map.entry(
              "lists",
              "An AppKit list is a SailList and its rows are SailList's: a view outside"
                  + " clients/SailApp/Sources/SailControls/ neither makes nor subclasses an AppKit"
                  + " table, outline, collection, row or cell view; a SwiftUI view lists its rows"
                  + " with SwiftUI's own."),
          Map.entry(
              "tooltips",
              "A view says what it is on hover with the app's tooltip"
                  + " (clients/SailApp/Sources/SailControls/Tooltip.swift: an AppKit view's view.tip, a"
                  + " SwiftUI view's .tip), never the system's: no toolTip and no SwiftUI .help; only a"
                  + " menu item's (item.toolTip) is AppKit's, drawn by the system with its menu; and a"
                  + " SwiftUI Button or Menu whose label is an icon alone gives it a .tip."),
          Map.entry(
              "corners",
              "A corner is a step of the one family, written Look.Corner.*"
                  + " (clients/SailKit/Sources/SailDesign/Look.swift, the contract in"
                  + " clients/DESIGN.md): never a number, and no arithmetic on one but one offset"
                  + " added or taken: a named one or its half, or the half or whole of a 1 pt"
                  + " stroke."),
          Map.entry(
              "colours",
              "A view takes its colours from the design system (Look and the paints of"
                  + " clients/SailKit/Sources/SailDesign/, the contract in clients/DESIGN.md): never"
                  + " a colour made from numbers, a system colour, .white or .black, nor an alpha or"
                  + " a blend factor written as a number (Look.dim, Look.scrim)."),
          Map.entry(
              "depth",
              "A shadow is Look.Shadow.raised or .floating, drawn by"
                  + " clients/SailApp/Sources/SailControls/ShadowView.swift: no"
                  + " shadowOpacity, shadowRadius, shadowOffset, shadowColor, shadowPath, setShadow,"
                  + " NSShadow or hasShadow = true anywhere else."),
          Map.entry(
              "motion",
              "A duration is a step of Look.Timing"
                  + " (clients/SailKit/Sources/SailDesign/Look.swift), never a number: what a"
                  + " duration, a delay, an interval, a period, a count of seconds, an asyncAfter"
                  + " deadline or a sleep is given."),
          Map.entry(
              "type",
              "Text is set by a style's name, TextStyle.*"
                  + " (clients/SailKit/Sources/SailDesign/TextStyle.swift, the contract in"
                  + " clients/DESIGN.md): never a system font, a font by name or from a descriptor,"
                  + " a Core Text font or a font resized, and never a size written as a number."),
          Map.entry(
              "menus",
              "An AppKit view's system menu is made by the one builder,"
                  + " clients/SailApp/Sources/SailControls/SystemMenu.swift, a SwiftUI view's is"
                  + " SwiftUI's Menu, and a floating box is the"
                  + " kit's Popover (clients/SailApp/Sources/SailControls/Popover.swift; the tooltip, a"
                  + " component of its own, floats in"
                  + " clients/SailApp/Sources/SailControls/Tooltip.swift): no NSMenu(, NSMenuItem(,"
                  + " NSPanel( or NSPopover( anywhere else."),
          Map.entry(
              "spacing",
              "Layout spacing is a step of Look.Space"
                  + " (clients/SailKit/Sources/SailDesign/Look.swift, the contract in"
                  + " clients/DESIGN.md) and a component's own metrics are its size type's in"
                  + " clients/SailKit/Sources/SailDesign/: what a gap, a padding, an inset, a"
                  + " margin, a spacing, a top, a bottom, a leading, a trailing, a left, a right,"
                  + " sides, above, below, under, horizontal, vertical, an indent or air is given"
                  + " holds no number but one that halves or doubles; and in the controls and the"
                  + " screens (clients/SailApp/Sources/SailControls/, SailShell/) a frame is laid"
                  + " from no number added, taken or given as an x, a y, an inset or a"
                  + " constraint's constant, but 0, the half a hairline is centred by (0.5) and a"
                  + " stroke's 1."),
          Map.entry(
              "sizes",
              "A height belongs to a component (Look.Size and the size types of"
                  + " clients/SailKit/Sources/SailDesign/, the contract in clients/DESIGN.md): a"
                  + " screen declares no number under 100 for a height, a row, a bar, a tile, a"
                  + " header or a control."),
          Map.entry(
              "kit",
              "A SwiftUI view outside the kit (clients/SailApp/Sources/SailControls/) is built from"
                  + " the kit's controls (clients/DESIGN.md, sail-plan/DESIGN-SYSTEM.md section 5):"
                  + " no SwiftUI Menu, Picker, .pickerStyle, .contextMenu, .popover, TextField,"
                  + " SecureField, TextEditor or Toggle; .buttonStyle only with a kit style"
                  + " (SailButtonStyle, TileStyle); a colour only from a token (Color(look.…) and the"
                  + " kit's paints), never Color(red:/white:/hue:/.sRGB/nsColor:/a named asset) nor"
                  + " a system colour given to .foregroundColor, .foregroundStyle, .fill,"
                  + " .background, .tint, .stroke or .strokeBorder (.primary, .secondary, .red,"
                  + " .blue, .white, .black, .gray, .accentColor, Color.xxx, .tint itself); an SF"
                  + " Symbol only from the kit's Symbol enum (no Image(systemName: and no Label(…,"
                  + " systemImage:)."),
          Map.entry(
              "shortcuts",
              "A keyboard shortcut is declared once, in the registry"
                  + " (clients/SailKit/Sources/SailDesign/Keys.swift, sail-plan/DESIGN-SYSTEM.md"
                  + " section 6a): outside it and the kit (clients/SailApp/Sources/SailControls/), no"
                  + " key equivalent, keyboardShortcut, onKeyPress chord, menu or list key,"
                  + " Shortcut.said or tooltip key is typed as a literal; read Keys.chord(_:) and"
                  + " Keys.said(_:in:)."),
          Map.entry(
              "function-lines",
              "A function is at most 80 code lines (lines that are not blank and not only a comment):"
                  + " split it."),
          Map.entry(
              "parameters",
              "A func or subscript takes at most 6 parameters (an init takes its type's stored"
                  + " properties): pass a value that groups them."),
          Map.entry(
              "nesting", "A function's body nests at most 4 blocks deep: extract the inner ones."),
          Map.entry(
              "file-lines",
              "A file is at most 800 code lines (lines that are not blank and not only a comment):"
                  + " split it."),
          Map.entry(
              "touch",
              "On the phone a row's or a tile's press and every shadow are SailTouchLook's"
                  + " (clients/SailPhone/Sources/SailTouchLook/): a view outside it declares no"
                  + " ButtonStyle, calls no .shadow( and gives a button no system style (.plain,"
                  + " .borderless, PlainButtonStyle, BorderlessButtonStyle)."),
          Map.entry(
              "curves",
              "A screen names no curve and no spring: it asks its kit for a motion (TouchMotion in"
                  + " clients/SailPhone/Sources/SailTouchLook/, KitMotion and Motion in"
                  + " clients/SailApp/Sources/SailControls/; sail-plan/DESIGN-SYSTEM.md section"
                  + " 3.7): no .easeIn, .easeOut, .easeInOut, .linear, .snappy, .smooth, .bouncy,"
                  + " .spring, .interpolatingSpring, .interactiveSpring or .timingCurve, and no"
                  + " Spring(, CAMediaTimingFunction(, CASpringAnimation, UISpringTimingParameters,"
                  + " UIView.animate( or UIViewPropertyAnimator(."),
          Map.entry(
              "waits",
              "A wait is shown by the kit's loader and spinner (TouchLoader and TouchBusyMark in"
                  + " clients/SailPhone/Sources/SailTouchLook/, the loader and Spinner of"
                  + " clients/SailApp/Sources/SailControls/; sail-plan/DESIGN-SYSTEM.md sections 3.6"
                  + " and 3.7), never the system's: no ProgressView, UIActivityIndicatorView,"
                  + " NSProgressIndicator or .redacted( in a screen."),
          Map.entry(
              "haptics",
              "On the phone a screen asks the kit's Haptic"
                  + " (clients/SailPhone/Sources/SailTouchLook/; sail-plan/DESIGN-SYSTEM.md section"
                  + " 3.7) by meaning, never a generator: no UIImpactFeedbackGenerator,"
                  + " UINotificationFeedbackGenerator, UISelectionFeedbackGenerator,"
                  + " UIFeedbackGenerator or .sensoryFeedback( outside it."),
          Map.entry(
              "symbols",
              "On the phone a symbol is one of the kit's list (Symbol in"
                  + " clients/SailKit/Sources/SailDesign/Kit/KitIcon.swift, BarSymbol in"
                  + " clients/SailPhone/Sources/SailTouchLook/), drawn by the kit's Image(_:),"
                  + " Label(_:symbol:), Button(_:symbol:) and UIImage(symbol:): no systemName: and"
                  + " no systemImage: outside it."));

  @TempDir Path repo;

  private record Ran(int exit, String out, String err) {}

  @BeforeEach
  void aRepositoryHoldingTheScripts() throws Exception {
    git("init", "-q");
    for (var script : List.of("rules", "changelog", "check", "changes", "exclusions")) {
      var copy = repo.resolve("ci").resolve(script);
      Files.createDirectories(copy.getParent());
      Files.copy(ROOT.resolve("ci").resolve(script), copy);
      copy.toFile().setExecutable(true);
    }
    write("changes/README.md", "One file per change.\n");
  }

  static Stream<Arguments> rules() {
    return Stream.of(
        Arguments.of(
            "comments",
            KIT,
            """
            /// A kit.
            struct Kit {
                // a note
                let url = "https://example.com//x" /* a block */
            }
            """,
            List.of("3: // a note", "4: /* a block */"),
            """
            /// A kit, whose note is its documentation.
            /** And a block of it. */
            struct Kit {
                let url = "https://example.com//x"
                let said = "/* not a comment */ // nor this"
            }
            """),
        Arguments.of(
            "comments",
            JAVA,
            """
            /*
             * Copyright
             */
            class A {
              char quote = '"';
              int x = 1; // a note
              /* a block */
            }
            """,
            List.of("6: // a note", "7: /* a block */"),
            """
            /*
             * Copyright
             */
            /** A, documented. */
            class A {
              char quote = '"';
              String url = "https://example.com//x";
              String block = \"""
                  /* not a comment */ // nor this \\\"""
                  \""";
            }
            """),
        Arguments.of(
            "comments",
            "clients/SailKit/Package.swift",
            """

            // swift-tools-version: 6.2
            """,
            List.of("2: // swift-tools-version: 6.2"),
            """
            // swift-tools-version: 6.2

            import PackageDescription
            """),
        Arguments.of(
            "sleeps",
            TEST,
            """
            @Test func waits() async throws {
                try await Task.sleep(for: .seconds(1))
                usleep(10); Thread.sleep(forTimeInterval: 1)
                try await ContinuousClock().sleep(for: .seconds(1))
            }
            """,
            List.of(
                "2: Task.sleep(", "3: usleep(", "3: Thread.sleep(", "4: ContinuousClock().sleep("),
            """
            final class Naps {
                func sleep(_ duration: Duration) async throws {}
            }
            @Test func waitsForTheEvent() async throws {
                try await naps.sleep(Duration.seconds(1))
                let script = "sleep 600; sleep(1)"
            }
            """),
        Arguments.of(
            "ellipsis",
            PANE,
            """
            let delete = SailButton("Delete…", kind: .destructive, look: look, target: nil, action: nil)
            let more = SailButton(icon: .more, label: "More...", look: look, target: nil, action: nil)
            let help = LinkButton("Help\\u{2026}", look: look, target: nil, action: nil)
            let rename = SailList.Action("Rename…") { rename() }
            let sheet = Sheet(title: "Delete it?", body: "It goes.", confirm: "Delete…", kind: .destructive, look: look, titleFont: titleFont)
            let asked = Question(project: p, name: n, action: .stop, title: "Stop it?", body: "It stops.", confirm: "Stop…", terminals: nil, detail: nil, asked: 0)
            banner.show("It ended.", tone: .warning, button: "Open Again…", second: "Close…")
            Confirmation.ask("End it?", detail: "It ends.", action: "End…", on: window) { _ in }
            let copy = Command(title: "Copy…", action: #selector(NSText.copy(_:)), key: "c")
            let items = [item("Account…", #selector(ShellApp.showAccount(_:)), ","), directed("Select Split Above…", select, .up, [.command])]
            let file = submenu("File…", [])
            let open = NSMenuItem(title: "Open…", action: nil, keyEquivalent: "")
            let view = NSMenu(title: "View…")
            let wrap = NSButton(checkboxWithTitle: "Wrap…", target: nil, action: nil), tabs = NSButton(radioButtonWithTitle: "Tabs…", target: nil, action: nil)
            let push = NSButton(title: "Push…", target: nil, action: nil)
            menu.addItem(withTitle: "Quit…", action: nil, keyEquivalent: "q"); menu.insertItem(withTitle: "Hide…", action: nil, keyEquivalent: "h", at: 0)
            alert.addButton(withTitle: "Save…")
            let saveAs = NSMenuItem(title:
                "Save As…", action: nil, keyEquivalent: "")
            let later = SailButton(
                "Later…", kind: .quiet, look: look, target: nil, action: nil)
            let print = NSMenuItem(title: \"""
                Print…
                \""", action: nil, keyEquivalent: "")
            let find = NSMenuItem.init(title: "Find…", action: nil, keyEquivalent: "f")
            let add = SailButton(
                icon: .plus,
                label: "New…", look: look, target: nil, action: nil)
            let shell = SailButton(open ? "Open a Shell…" : "Close", kind: .secondary, look: look, target: nil, action: nil)
            let close = SailButton(open ? "Close" : "Close All…", kind: .secondary, look: look, target: nil, action: nil)
            let retry = LinkButton(button ?? "Try Again…", look: look, target: nil, action: nil)
            let stop = NSMenuItem(title: busy ? "Stopping" : "Stop…", action: nil, keyEquivalent: "")
            let name = NSMenuItem(title: tab?.title ?? "Untitled…", action: nil, keyEquivalent: "")
            let next = SailButton(a ? "Back" : b ? "Next…" : "Done", kind: .primary, look: look, target: nil, action: nil)
            let again = SailButton(a ? (b ? "Retry…" : "Retry") : "Close", kind: .quiet, look: look, target: nil, action: nil)
            let topics = LinkButton(a ? "Help" : (topic ?? "Topics…"), look: look, target: nil, action: nil)
            let step = NSMenuItem(title: a ? "First" : b ? "Second…" : "Third", action: nil, keyEquivalent: "")
            """,
            List.of(
                "1: \"Delete…\"",
                "2: \"More...\"",
                "3: \"Help\\u{2026}\"",
                "4: \"Rename…\"",
                "5: \"Delete…\"",
                "6: \"Stop…\"",
                "7: \"Open Again…\"",
                "7: \"Close…\"",
                "8: \"End…\"",
                "9: \"Copy…\"",
                "10: \"Account…\"",
                "10: \"Select Split Above…\"",
                "11: \"File…\"",
                "12: \"Open…\"",
                "13: \"View…\"",
                "14: \"Wrap…\"",
                "14: \"Tabs…\"",
                "15: \"Push…\"",
                "16: \"Quit…\"",
                "16: \"Hide…\"",
                "17: \"Save…\"",
                "19: \"Save As…\"",
                "21: \"Later…\"",
                "22: \"\\n    Print…\\n    \"",
                "25: \"Find…\"",
                "28: \"New…\"",
                "29: \"Open a Shell…\"",
                "30: \"Close All…\"",
                "31: \"Try Again…\"",
                "32: \"Stop…\"",
                "33: \"Untitled…\"",
                "34: \"Next…\"",
                "35: \"Retry…\"",
                "36: \"Topics…\"",
                "37: \"Second…\""),
            """
            banner.show("Reconnecting…", button: "Reconnect Now")
            let open = NSMenuItem(title: "Open", action: nil, keyEquivalent: "")
            let cut = words(kept + "…")
            let note = Banner(.info, title: "Connecting…", look: look)
            let empty = EmptyState(icon: .box, title: "Loading…", body: "Asking the runner…", actions: [], look: look, titleFont: titleFont, mono: mono)
            window.title = "Opening…"
            let name = SailTextField(label: "Name…", placeholder: "my-project…", look: look, mono: mono)
            let queue = DispatchQueue(label: "sh.standardapplied.sail...")
            let sheet = Sheet(title: "Delete…?", body: "Deleting…", confirm: "Delete", kind: .destructive, look: look, titleFont: titleFont)
            let back = SailButton(#"Back\\u{2026}"#, kind: .quiet, look: look, target: nil, action: nil)
            let more = SailButton(icon: .more, label: "More", look: look, target: nil, action: nil)
            banner.show(lost ? "Lost…" : "Reconnecting…", button: retrying ? "Retry" : "Reconnect Now")
            let ellipsis = item("Ellipsis", #selector(TerminalView.insertEllipsis(_:)), "…")
            banner.show((lost ? "Lost…" : "Gone…"), button: (retrying ? "Retry" : "Reconnect Now"))
            """),
        Arguments.of(
            "tokens",
            PANE,
            """
            stack.spacing = 6
            layer.cornerRadius = 3
            label.font = NSFont.systemFont(ofSize: 12)
            box.contentViewMargins = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
            """,
            List.of(
                "1: spacing = 6",
                "2: cornerRadius = 3",
                "3: NSFont.systemFont(ofSize: 12",
                "4: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)"),
            """
            stack.spacing = Look.Space.s
            layer.cornerRadius = 0
            label.font = NSFont.systemFont(ofSize: Look.Step.body.points)
            box.contentViewMargins = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            let said = "NSColor(red: 1) spacing = 6"
            """),
        Arguments.of(
            "colours",
            PANE,
            """
            let ink = NSColor(red: 1, green: 0, blue: 0, alpha: 1), shade = Tint(0x0A0E11)
            label.textColor = NSColor.secondaryLabelColor
            mask.backgroundColor = .black
            box.alphaValue = pending ? 0.6 : 1
            let wash = look.surface.blended(toward: look.text.rgb, by: 0.05)
            let edge = Tint(look.error, alpha: 0.45), count = Tint(ink, alpha: ink.alpha * 0.8)
            scrim.layer?.backgroundColor = NSColor(look.canvas).withAlphaComponent(0.3).cgColor
            layer.opacity = 0.5
            static let dimmed = 0.55, alpha: Double = 0.25
            label.textColor = .labelColor; mark.fillColor = .systemBlue
            layer.backgroundColor = CGColor.black
            let named = NSColor(named: "Brand"), literal = #colorLiteral(red: 1, green: 0, blue: 0, alpha: 1)
            let made = RGB(red: 255, green: 0, blue: 0)
            let mixed = color.blended(withFraction: 0.5, of: other)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            let tone = ground.blended(toward: mix(from, to), by: 0.4)
            let words = enabled ? ink : NSColor.disabledControlTextColor
            let grey = [NSColor.unemphasizedSelectedContentBackgroundColor, .unemphasizedSelectedTextBackgroundColor].contains(color)
            """,
            List.of(
                "1: NSColor(red:",
                "1: Tint(0x0A0E11",
                "2: NSColor.secondaryLabelColor",
                "3: .black",
                "4: alphaValue pending ? 0.6 : 1",
                "5: by 0.05",
                "6: alpha 0.45",
                "6: alpha ink.alpha * 0.8",
                "7: withAlphaComponent 0.3",
                "8: opacity 0.5",
                "9: dimmed 0.55",
                "9: alpha Double = 0.25",
                "10: .labelColor",
                "10: .systemBlue",
                "11: CGColor.black",
                "12: NSColor(named:",
                "12: #colorLiteral",
                "13: RGB(red: 2",
                "14: withFraction 0.5",
                "15: fraction 0.4",
                "16: by 0.4",
                "17: NSColor.disabledControlTextColor",
                "18: NSColor.unemphasizedSelectedContentBackgroundColor",
                "18: .unemphasizedSelectedTextBackgroundColor"),
            """
            let ink = NSColor(look.text), none = NSColor.clear
            box.alphaValue = pending ? Look.dim : 1
            actions.alphaValue = shown ? 1 : 0
            let clear = NSColor(chrome).withAlphaComponent(0), wash = Look.unfocused(look.canvas)
            let wash = look.surface.blended(toward: look.text.rgb, by: look.fillHover.alpha)
            let attributes: [NSAttributedString.Key: Any] = [.foregroundColor: ink, .backgroundColor: wash]
            layer?.borderColor = ink; label.textColor = ink; label.font = .systemFont(ofSize: size)
            box.layer?.shadowOpacity = 0.3
            let made = RGB(red: mix(red, other.red), green: green, blue: blue)
            let steps = stride(from: 0, to: 1, by: 0.25), moved = start.advanced(by: 0.5)
            let said = "alpha: 0.5 NSColor.white"
            """),
        Arguments.of(
            "depth",
            PANE,
            """
            box.layer?.shadowOpacity = 0.06
            box.layer?.shadowRadius = 9
            box.layer?.shadowOffset = CGSize(width: 0, height: -6)
            let shadow = NSShadow()
            context.setShadow(offset: .zero, blur: 4, color: nil)
            let cast = NSShadow.init()
            layer.shadowColor = ink; layer.shadowPath = path
            panel.hasShadow = true
            """,
            List.of(
                "1: shadowOpacity",
                "2: shadowRadius",
                "3: shadowOffset",
                "4: NSShadow",
                "5: setShadow(",
                "6: NSShadow",
                "7: shadowColor",
                "7: shadowPath",
                "8: hasShadow = true"),
            """
            let raised = ShadowView(.raised, look: look)
            panel.hasShadow = false
            let room = Look.Shadow.floating.reach
            let said = "shadowOpacity"
            """),
        Arguments.of(
            "motion",
            PANE,
            """
            motion.duration = 0.18
            let wake = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in }
            let ticks = Timer(timeInterval: 1, repeats: true) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            NSAnimationContext.runAnimationGroup { $0.duration = fast ? 0.1 : 0.2 }
            static let seconds = 0.18, tooltipDelay: TimeInterval = 0.4
            static func turn(period: Double = 0.9) {}
            try? await Task.sleep(for: .seconds(1.5))
            perform(#selector(go), with: nil, afterDelay: 0.3)
            CATransaction.setAnimationDuration(0.2)
            fade.duration = Look.Timing.fade + 5
            """,
            List.of(
                "1: duration 0.18",
                "2: withTimeInterval 0.5",
                "3: timeInterval 1",
                "4: asyncAfter(deadline .now() + 0.3",
                "5: duration fast ? 0.1 : 0.2 }",
                "6: seconds 0.18",
                "6: tooltipDelay TimeInterval = 0.4",
                "7: period Double = 0.9",
                "8: sleep(for .seconds(1.5)",
                "9: afterDelay 0.3",
                "10: setAnimationDuration 0.2",
                "11: duration Look.Timing.fade + 5"),
            """
            motion.duration = Look.Timing.slide
            pulse.duration = Look.Timing.pulse / 2
            let wake = Timer.scheduledTimer(withTimeInterval: max(next - now, 0) + Look.Timing.past, repeats: false) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + Look.Timing.keep, execute: work)
            let reached = try await door.answer(deadline: .now + .seconds(300))
            turn.duration = period
            try? await Task.sleep(for: .seconds(Look.Timing.said))
            let wait: Duration = .seconds(Look.Timing.told), until = sent.addingTimeInterval(60)
            static func turn(period: Double = Look.Timing.turn) {}
            let said = "duration = 2"
            """),
        Arguments.of(
            "motion",
            PHONE,
            """
            tabs.animation(.smooth(duration: 0.28), value: chosen)
            try? await Task.sleep(for: .milliseconds(600))
            static let blinkPeriod = 0.5
            """,
            List.of("1: duration 0.28", "2: sleep(for .milliseconds(600)", "3: blinkPeriod 0.5"),
            """
            tabs.animation(TouchMotion.enter(Look.Timing.slide), value: chosen)
            try? await Task.sleep(for: .seconds(Look.Timing.said))
            static let blinkPeriod = Look.Timing.pulse / 2
            let said = "duration: 0.28"
            """),
        Arguments.of(
            "curves",
            PHONE,
            """
            row.animation(.easeOut(duration: Look.Timing.fade), value: open)
            withAnimation(.snappy) { open.toggle() }
            row.animation(reduced ? nil : .easeInOut(duration: Look.Timing.fold).repeatForever(autoreverses: true), value: dim)
            row.transition(.opacity.animation(.linear(duration: Look.Timing.fade)))
            row.animation(reduced ? nil : .linear, value: busy)
            let rest = Animation.spring(response: 0.3, dampingFraction: 1), fade: Animation = .smooth
            let glide = Animation.linear, drop = SwiftUI.Animation.easeIn
            withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: Look.Timing.fade)) {}
            row.animation(.bouncy, value: a).animation(.interpolatingSpring(stiffness: 170, damping: 26), value: b)
            withAnimation(.interactiveSpring()) {}
            UIView.animate(withDuration: Look.Timing.fade) { view.alpha = 0 }
            let mover = UIViewPropertyAnimator(duration: Look.Timing.fade, timingParameters: UISpringTimingParameters(dampingRatio: 1))
            let slide = Animation.timingCurve(0.45, 0, 0.55, 1, duration: Look.Timing.pulse)
            let rested = Spring(response: 0.3, dampingRatio: 1), other = SwiftUI.Spring.init(duration: 0.3)
            """,
            List.of(
                "1: easeOut(",
                "2: snappy",
                "3: easeInOut(",
                "4: linear(",
                "5: linear",
                "6: Animation.spring(",
                "6: smooth",
                "7: Animation.easeIn",
                "7: Animation.linear",
                "8: timingCurve(",
                "9: bouncy",
                "9: interpolatingSpring(",
                "10: interactiveSpring(",
                "11: UIView.animate(",
                "12: UIViewPropertyAnimator(",
                "12: UISpringTimingParameters",
                "13: Animation.timingCurve(",
                "14: Spring(",
                "14: Spring.init("),
            """
            row.animation(TouchMotion.enter(Look.Timing.fade), value: open)
            withAnimation(TouchMotion.settle) { open.toggle() }
            row.transition(.opacity.animation(TouchMotion.leave(Look.Timing.fade)))
            row.animation(TouchMotion.loop(Look.Timing.pulse), value: dim).background(.linearGradient(stops, startPoint: .top, endPoint: .bottom))
            let fill = LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            chart.interpolationMethod(.linear); image.interpolation(.linear)
            let smooth = path.smoothed(), springs = settle.springs, outward = curve.easeOutward
            let settle = DrawerSpring(from: progress), kind: Spring? = nil, mine = MySpring()
            let progress = 1 - (1 + omega * elapsed) * exp(-omega * elapsed)
            let said = ".easeOut(duration: 1) withAnimation(.snappy) UIView.animate("
            /// Never .spring() or .linear(duration:) in a screen.
            """),
        Arguments.of(
            "curves",
            PANE,
            """
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.6, 0.3, 1)
            pulse.timingFunction = .init(name: .easeInEaseOut)
            let bounce = CASpringAnimation(keyPath: "position.y")
            rows.animation(.linear(duration: Look.Timing.fade), value: sections)
            let curve = fade.curve == .mechanical ? Motion.mechanical : CAMediaTimingFunction.init(name: .easeOut)
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            """,
            List.of(
                "1: CAMediaTimingFunction(",
                "2: CAMediaTimingFunction(",
                "3: easeInEaseOut",
                "4: CASpringAnimation",
                "5: linear(",
                "6: easeOut",
                "6: CAMediaTimingFunction.init(",
                "7: CAMediaTimingFunction(",
                "7: linear"),
            """
            context.timingFunction = Motion.mechanical
            let fade = Fade(from: 1, to: 0, curve: .linear), leaving = fade.curve == .linear
            sheet.layer?.magnificationFilter = zoom > 1 ? .nearest : .linear
            func motion(_ path: String, curve: CAMediaTimingFunction) -> CABasicAnimation { CABasicAnimation(keyPath: path) }
            rows.animation(KitMotion.leave(Look.Timing.fade), value: sections)
            let said = "CAMediaTimingFunction(name: .linear)"
            /// Never a CAMediaTimingFunction( of a screen's own.
            """),
        Arguments.of(
            "waits",
            PHONE,
            """
            if busy { ProgressView().controlSize(.small) } else { glyph }
            let wheel = UIActivityIndicatorView(style: .medium)
            let bar = NSProgressIndicator()
            words.redacted(reason: reading ? .placeholder : [])
            SwiftUI.ProgressView(value: done, total: all).tint(ink)
            var spinner: UIActivityIndicatorView?
            """,
            List.of(
                "1: ProgressView(",
                "2: UIActivityIndicatorView(",
                "3: NSProgressIndicator(",
                "4: redacted(",
                "5: ProgressView(",
                "6: UIActivityIndicatorView"),
            """
            if busy { TouchBusyMark() } else { glyph }
            TouchLoader(stage: stage, shape: .rows(3)) { list }
            let progress = ProgressViewModel(), mine = TouchProgressView(), shown = words.unredacted()
            let logged = secret.redactedForLogs, style: any ProgressViewStyle = mine
            let said = "ProgressView() .redacted(reason: .placeholder)"
            /// Never a ProgressView or .redacted( in a screen.
            """),
        Arguments.of(
            "haptics",
            PHONE,
            """
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            let tick = UISelectionFeedbackGenerator(), any: UIFeedbackGenerator = tick
            list.sensoryFeedback(.success, trigger: acted)
            let weight = UIImpactFeedbackGenerator.FeedbackStyle.light
            """,
            List.of(
                "1: UIImpactFeedbackGenerator(",
                "2: UINotificationFeedbackGenerator(",
                "3: UISelectionFeedbackGenerator(",
                "3: UIFeedbackGenerator",
                "4: sensoryFeedback(",
                "5: UIImpactFeedbackGenerator"),
            """
            Haptic.sent.play()
            list.haptic(.done, trigger: acted)
            let generator = FeedbackGeneratorFake(), feedback = sensoryFeedback, mine = MyUIFeedbackGenerator()
            let said = "UIImpactFeedbackGenerator() .sensoryFeedback(.success"
            /// Never a UIFeedbackGenerator in a screen.
            """),
        Arguments.of(
            "spacing",
            PANE,
            """
            static let gap = 7.0, padding = (top: 22.0, sides: Look.Space.xxl)
            static let listInset: CGFloat = 6, sidebarLeading = CGFloat(14)
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 20, left: 0, bottom: Look.Space.s, right: 0)
            let inset = wide ? 14 : Look.Space.m, trailing = width - 12
            add(row, below: 4)
            let margin = 10 + Look.hairline, air = Look.Space.s * 1.5
            """,
            List.of(
                "1: gap 7.0",
                "1: padding (top: 22.0, sides: Look.Space.xxl)",
                "2: listInset CGFloat = 6",
                "2: sidebarLeading CGFloat(14)",
                "3: spacing 6",
                "4: edgeInsets NSEdgeInsets(top: 20, left: 0, bottom: Look.Space.s, right: 0)",
                "5: inset wide ? 14 : Look.Space.m",
                "5: trailing width - 12",
                "6: below 4",
                "7: margin 10 + Look.hairline",
                "7: air Look.Space.s * 1.5"),
            """
            static let gap = Look.Space.s, padding = (top: Look.Space.xxl, sides: Look.Space.x3l)
            stack.spacing = 0
            let left = (width - column) / 2, room = width - 2 * Look.controlRoom, top = hairline ? Look.hairline : 0
            let inset = ButtonSize.small.padding, underline = 1, stops = 3, sidebar = 236.0, topic = 2
            switch corner { case .bottomLeading: point = CGPoint(x: 0.5, y: 1) }
            let found = spacing == 6 ? row : nil
            let said = "gap = 7"
            """),
        Arguments.of(
            "spacing",
            PANE,
            """
            let frame = NSRect(x: start + 15, y: top - 6, width: width, height: height)
            icon(.check, in: box.insetBy(dx: 4.5, dy: 0))
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
            y += 6
            mark.frame = NSRect(x: 14, y: -3, width: side, height: side)
            let end = 10 + width, least = max(row, name + 8.5)
            """,
            List.of(
                "1: + 15",
                "1: - 6",
                "2: dx: 4.5",
                "3: constant: 14",
                "4: += 6",
                "5: x: 14",
                "5: y: -3",
                "6: + 8.5",
                "6: 10 +"),
            """
            let frame = NSRect(x: 0.5, y: 1, width: width - 1, height: height - 2 * Look.hairline)
            Draw.box(box.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5)
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RowStyle.sidebarHead)
            static let givesWay = NSLayoutConstraint.Priority(yields.rawValue - 10)
            let third = width / 3, next = index + 1, last = 0 ..< count - 1, wide = 3 * column
            y += Look.Space.s
            let said = "x + 6", point = CGPoint(x: 0, y: 0)
            """),
        Arguments.of(
            "sizes",
            PANE,
            """
            static let row = 46.0, nested = (height: 28.0, indent: Look.Space.m)
            let headerHeight: CGFloat = 46
            bar.height = big ? 30 : Look.Size.bar
            func lay(height: Double = 30) {}
            static let tile = 28.0, toolbar = 1, controlHeight = Look.Size.controlSmall + 2
            """,
            List.of(
                "1: row 46.0",
                "1: height 28.0",
                "2: headerHeight CGFloat = 46",
                "3: height big ? 30 : Look.Size.bar",
                "4: height Double = 30",
                "5: tile 28.0",
                "5: controlHeight Look.Size.controlSmall + 2"),
            """
            static let row = Look.Size.rowTwoLine, bar = Look.Size.bar, least = NSSize(width: 480, height: 610)
            static let terminalHeight = 232.0, width = 388.0, foot = edge + ButtonSize.small.height / 2
            let frame = NSRect(x: 0, y: 0, width: 10, height: 10), tallest = max(rowHeight, nameHeight + 8)
            let barber = 3, narrow = 46.0
            let said = "row = 46"
            """),
        Arguments.of(
            "components",
            PANE,
            """
            final class RingButton: NSButton {}
            let alert = NSAlert(), field = NSTextField(string: "")
            window.beginSheet(panel)
            """,
            List.of(
                "1: a subclass of NSButton",
                "2: NSAlert(",
                "2: NSTextField(string:",
                "3: beginSheet("),
            """
            let label = NSTextField(labelWithString: ""), menu = NSMenu()
            let button = SailButton("Create", kind: .primary, look: look, target: nil, action: nil)
            let said = "NSAlert()"
            """),
        Arguments.of(
            "lists",
            PANE,
            """
            final class Row: NSTableRowView {}
            final class Cell:
                NSTableCellView {}
            let table = NSTableView(), outline = AppKit.NSOutlineView()
            let grid = NSCollectionView.init(frame: .zero)
            let typed: NSTableView = .init()
            final class Grid<T>: NSCollectionView, Sendable {}
            final class Tree: AppKit.NSOutlineView {}
            let cell = NSTableCellView(), row = NSTableRowView(frame: .zero)
            final class Table: NSTableView {}
            """,
            List.of(
                "1: a subclass of NSTableRowView",
                "3: a subclass of NSTableCellView",
                "4: NSTableView(",
                "4: AppKit.NSOutlineView(",
                "5: NSCollectionView.init(",
                "6: NSTableView = .init(",
                "7: a subclass of NSCollectionView",
                "8: a subclass of NSOutlineView",
                "9: NSTableCellView(",
                "9: NSTableRowView(",
                "10: a subclass of NSTableView"),
            """
            let list = SailList(rowStyle: .tree, look: look, mono: mono)
            let said = "NSTableView()"
            func rows(in table: NSTableView) -> Int { table.numberOfRows }
            let view = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView
            final class Holder: NSView {
                let table: NSTableView? = nil
            }
            """),
        Arguments.of(
            "tooltips",
            PANE,
            """
            view.toolTip = "Up One Level"
            attributes[.toolTip] = url.absoluteString
            toolTip = title
            view.addToolTip(rect, owner: self, userData: nil)
            let item = NSButton()
            item.toolTip = title
            Text(name).help(name)
            Button(action: go) {
                Image(systemName: "house")
            }
            .buttonStyle(.plain)
            Menu { Button(out) { leave() } } label: { LineIconView(.person, side: side) }
            Button { go() } label: { RailSymbol(name: name, ink: ink) }.overlay { Text(count) }
            """,
            List.of(
                "1: toolTip",
                "2: toolTip",
                "3: toolTip",
                "4: addToolTip",
                "6: toolTip",
                "7: help(",
                "8: an icon-only Button with no .tip(",
                "12: an icon-only Menu with no .tip(",
                "13: an icon-only Button with no .tip("),
            """
            view.tip = "Up One Level"
            func validateMenuItem(_ item: NSMenuItem) -> Bool {
            item.toolTip = command.reason
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.toolTip = title
            let said = "toolTip"
            /// AppKit's toolTip is never used.
            Button(action: go) {
                Image(systemName: "house")
            }
            .buttonStyle(.plain)
            .tip(name, beside: true)
            Button { go() } label: { Text(name) }
            Button(TerminalsWords.rename) { rename() }
            IconButton(.plus, label: name) { add() }
            Menu { Button(out) { leave() } } label: { Avatar(disc: disc) }
            Button { go() } label: { LineIconView(.plus, side: side) }.tip(name)
            let help = ".help(name)"
            """),
        Arguments.of(
            "corners",
            PANE,
            """
            static let corner = 7.0
            static let radius: Double = 7
            layer.cornerRadius = CGFloat(7)
            layer.cornerRadius = big ? 12 : 8
            Draw.box(box, radius: 5, fill: nil, edge: nil)
            raised.radius = 8
            layer.cornerRadius = Look.Corner.control / 2
            let shape = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: side / 2)
            let radii = (card: 12.0, row: Look.Corner.control)
            static let gap = 4.0, rounding = 9.0
            ring.cornerRadius = Look.Corner.control + 4
            let edge = NSBezierPath(roundedRect: box, xRadius: foo - 3, yRadius: foo - 3)
            """,
            List.of(
                "1: corner 7.0",
                "2: radius Double = 7",
                "3: cornerRadius CGFloat(7)",
                "4: cornerRadius big ? 12 : 8",
                "5: radius 5",
                "6: radius 8",
                "7: cornerRadius Look.Corner.control / 2",
                "8: xRadius 3",
                "8: yRadius side / 2",
                "9: radii (card: 12.0, row: Look.Corner.control)",
                "10: rounding 9.0",
                "11: cornerRadius Look.Corner.control + 4",
                "12: xRadius foo - 3",
                "12: yRadius foo - 3"),
            """
            static let side = 20.0, radius = Look.Corner.control, gap = 4.0
            layer.cornerRadius = big ? Look.Corner.panel : Look.Corner.control
            layer.cornerRadius = 0
            layer.shadowRadius = 9
            shadow.shadowBlurRadius = each.blur
            ring.cornerRadius = Look.Corner.panel + StateMarkPaint.ringReach
            let inner = NSBezierPath(roundedRect: box, xRadius: Look.Corner.mark - 1, yRadius: radius + 0.5)
            let foot = Look.Corner.inside(Look.Corner.panel, inset: 8)
            dot.cornerRadius = Look.Corner.full(Double(dot.frame.width))
            let edge = NSBezierPath(roundedRect: box, xRadius: radius - 0.5, yRadius: Look.Corner.control - width / 2)
            func box(_ box: NSRect, radius: Double, corner: Double = Look.Corner.control) {}
            if radius == 7 { return }
            let swatches = steps.map { Swatch(corner: $0.1, look: look) }
            let said = "cornerRadius = 7"
            /// A panel's corner is 10 pt: cornerRadius = 10.
            """),
        Arguments.of(
            "menus",
            PANE,
            """
            let menu = NSMenu(), item = NSMenuItem(title: "Open", action: nil, keyEquivalent: "")
            let bar = NSMenu.init(title: "File"), holder: NSMenuItem = .init()
            let box = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
            let other = AppKit.NSMenu(title: "Edit")
            let bubble = NSPopover(), second: NSPopover = .init()
            """,
            List.of(
                "1: NSMenu(",
                "1: NSMenuItem(",
                "2: NSMenu.init(",
                "2: NSMenuItem = .init(",
                "3: NSPanel(",
                "4: AppKit.NSMenu(",
                "5: NSPopover(",
                "5: NSPopover = .init("),
            """
            let menu = SystemMenu.menu(groups: [[SystemMenu.item("Open", action: nil)]])
            menu.addItem(NSMenuItem.separator())
            func validateMenuItem(_ item: NSMenuItem) -> Bool { true }
            final class RowMenu: NSMenu {}
            let said = "NSMenu()"
            /// Never an NSMenu(), an NSPanel() or an NSPopover() of a screen's own.
            func shown(_ popover: NSPopover) -> Bool { popover.isShown }
            """),
        Arguments.of(
            "type",
            PANE,
            """
            label.font = .systemFont(ofSize: 13)
            label.font = NSFont.systemFont(ofSize: side, weight: .semibold)
            count.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
            title.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            let face = NSFont(name: "Menlo", size: side)
            target.font = ink.codeFont(11.5)
            let hint = mono.font(10, .regular) as NSFont
            mark.image = SymbolInk.image(name, points: 11, weight: .medium)
            let symbol = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            let menu = NSFont.menuFont(ofSize: 12)
            let initial = CTFontCreateCopyWithAttributes(titleFont.font(.title), 24, nil, nil)
            let odd = CTFontCreateWithFontDescriptor(descriptor, side, nil)
            let fallback = CTFontCreateWithName("Menlo" as CFString, style.size, nil)
            let strong = NSFont(descriptor: font.fontDescriptor, size: font.pointSize)
            let near = font.withSize(12.5)
            let grown = NSFontManager.shared.convert(font, toSize: 14)
            let fixed = NSFont.userFixedPitchFont(ofSize: side)
            let said = NSFont.messageFont(ofSize: Self.points)
            let made = NSFont.init(name: "Menlo", size: 12)
            let words = Text("a").font(.system(size: 13))
            let plain = NSFont.systemFont(ofSize: 0)
            let split = NSFont.systemFont(
            """,
            List.of(
                "1: systemFont(ofSize: 13",
                "2: systemFont(ofSize: side",
                "3: monospacedDigitSystemFont(ofSize: size",
                "4: boldSystemFont(ofSize: NSFont.systemFontSize",
                "5: NSFont(name:",
                "6: codeFont(11.5",
                "7: .font(10",
                "8: points: 11",
                "9: pointSize: 13",
                "10: menuFont(ofSize: 12",
                "11: CTFontCreateCopyWithAttributes",
                "12: CTFontCreateWithFontDescriptor",
                "13: CTFontCreateWithName",
                "14: NSFont(descriptor:",
                "15: .withSize",
                "16: toSize:",
                "17: userFixedPitchFont(ofSize: side",
                "18: messageFont(ofSize: Self.points",
                "19: NSFont.init(name:",
                "20: .system(size:",
                "21: systemFont(ofSize: 0",
                "22: systemFont"),
            """
            label.font = .interface(.label)
            count.font = .digits(.micro)
            let hint = mono.font(.key) as NSFont
            title.font = titleFont.font(.title)
            target.font = ink.codeFont
            let menu = NSFont.menuFont(ofSize: 0)
            terminal = try TerminalView(fonts: fonts, points: points)
            let baseline = TextLine.baseline(top: 4, points: TextStyle.key.size)
            if points == 12 { return }
            let used = CTFontCreateForString(faces.font(style), grapheme as CFString, range)
            let slanted = font.stressed(strong: false, emphasis: true)
            let said = "systemFont(ofSize: 13)"
            /// The label is 13 pt: systemFont(ofSize: 13).
            """),
        Arguments.of(
            "kit",
            SCREEN,
            """
            import SwiftUI
            Menu { Button(Words.open) {} } label: { Text(Words.more) }
            Picker(Words.theme, selection: $theme) { Text(Words.dark) }
            list.pickerStyle(.inline)
            row.contextMenu { menu }
            row.popover(isPresented: $open) { Text(Words.more) }
            TextField(Words.name, text: $name)
            SecureField(Words.key, text: $key)
            TextEditor(text: $notes)
            Toggle(Words.on, isOn: $on)
            row.buttonStyle(.plain)
            let ink = Color(red: 1, green: 0, blue: 0)
            row.foregroundStyle(.secondary)
            Image(systemName: "gear")
            SwiftUI.Menu(Words.more) { menu }
            Label(Words.add, systemImage: "plus")
            row.background(Color.accentColor)
            let named = Color(.sRGB, red: 1, green: 0, blue: 0)
            """,
            List.of(
                "2: Menu {",
                "3: Picker(",
                "4: pickerStyle(",
                "5: contextMenu {",
                "6: popover(isPresented:",
                "7: TextField(",
                "8: SecureField(",
                "9: TextEditor(",
                "10: Toggle(",
                "11: buttonStyle(",
                "12: Color(red:",
                "13: foregroundStyle(.secondary",
                "14: Image(systemName:",
                "15: SwiftUI.Menu(",
                "16: systemImage:",
                "17: Color.accentColor",
                "18: Color(.sRGB"),
            """
            import SwiftUI
            struct Menu {}
            Kit.Menu(items) { menu }
            Kit.TextField(Words.name, text: $name)
            let field = SailTextField(look: look)
            let menu = SystemMenu(items)
            let picker = Picker(look: look, mono: mono)
            row.buttonStyle(SailButtonStyle(.primary))
            row.buttonStyle(TileStyle(chosen: chosen))
            row.foregroundStyle(Color(look.text)).background(.clear)
            let words = "Menu { TextField( Image(systemName: .foregroundStyle(.red)"
            """),
        Arguments.of(
            "shortcuts",
            SCREEN,
            """
            import SwiftUI
            item.keyEquivalent = "n"
            item.keyEquivalentModifierMask = [.command]
            let entry = MenuItem(title: Words.open, key: "o")
            let chord = KeyEquivalent("x")
            row.keyboardShortcut(.return)
            let said = Shortcut.said(.open)
            row.onKeyPress("j") { .handled }
            let tip = "Open ⌘O"
            """,
            List.of(
                "2: keyEquivalent",
                "3: keyEquivalentModifierMask = ",
                "4: key: \"",
                "5: KeyEquivalent(",
                "6: keyboardShortcut(",
                "7: Shortcut.said(",
                "8: onKeyPress(",
                "9: a key's glyph in a string"),
            """
            import SwiftUI
            item.keyEquivalent = ""
            item.keyEquivalent = chord.key
            let entry = MenuItem(title: Words.open, key: chord.key)
            row.help(Keys.said(.open, in: look))
            row.onKeyPress(phases: .down) { .handled }
            let text = "Open"
            /// Opens with ⌘O: the registry's.
            """),
        Arguments.of(
            "function-lines",
            KIT,
            function("long", 79, ""),
            List.of("1: long is 81 code lines, over the cap of 80"),
            function("long", 78, "\n    /// a why\n\n")),
        Arguments.of(
            "parameters",
            KIT,
            MANY,
            List.of("1: many takes 7 parameters, over the cap of 6"),
            """
            protocol Asks {
                func asked(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int)
            }
            func six(a: [String: Int], b: (Int, Int) -> Void, c: Dictionary<String, Int>,
                     d: Int = max(1, 2), e: Int, f: Int) {}
            struct Many {
                init(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int, g: Int) {}
            }
            """),
        Arguments.of(
            "nesting",
            KIT,
            DEEP,
            List.of("1: deep nests 5 blocks deep, over the cap of 4"),
            """
            func deep() {
                if a {
                    for b in c {
                        while d {
                            let e = f.map { "{{{\\(g)" }
                        }
                    }
                }
            }
            """),
        Arguments.of(
            "file-lines",
            KIT,
            lets(801, ""),
            List.of("1: the file is 801 code lines, over the cap of 800"),
            lets(800, "\n/// a why\n")),
        Arguments.of(
            "touch",
            PHONE,
            """
            private struct P: ButtonStyle {
                func makeBody(configuration: Configuration) -> some View { configuration.label }
            }
            struct Q: Sendable, PrimitiveButtonStyle {}
            extension R: ButtonStyle {}
            extension Outer.Inner: SwiftUI.PrimitiveButtonStyle {}
            struct Multi:
                Sendable,
                ButtonStyle
            {}
            struct Gen<
                T: View
            >
            : ButtonStyle where T: Sendable {}
            struct Generic<T: Equatable>: ButtonStyle {}
            @available(iOS 17, *) final class C: ButtonStyle {}
            let view = Text(name).shadow(color: c, radius: 2)
            extension Box { struct Nested: ButtonStyle {} }
            enum E: @retroactive ButtonStyle {}
            actor A: ButtonStyle {}
            protocol MyPress: ButtonStyle {}
            class WithArrow: Base<() -> Void>, ButtonStyle {}
            struct WithTuple: Proto<(
                Int,
                String
            )>, ButtonStyle,PrimitiveButtonStyle {}
            struct `default`: ButtonStyle {}
            let sheet = sheet(content: {
                struct LocalPress: ButtonStyle {}
                return LocalPress()
            })
            func regexGuard() -> Any {
                return /a(b/
            }
            struct AfterRegex: ButtonStyle {}
            let bare = Button(action: go) { Text(name) }.buttonStyle(.plain)
            row.buttonStyle(.borderless).buttonStyle(PlainButtonStyle())
            let quiet = BorderlessButtonStyle(), plain: PlainButtonStyle = .plain
            row.buttonStyle(
                .plain
            )
            row.buttonStyle(

                .borderless)
            """,
            List.of(
                "1: ButtonStyle",
                "4: PrimitiveButtonStyle",
                "5: ButtonStyle",
                "6: PrimitiveButtonStyle",
                "9: ButtonStyle",
                "14: ButtonStyle",
                "15: ButtonStyle",
                "16: ButtonStyle",
                "17: shadow(",
                "18: ButtonStyle",
                "19: ButtonStyle",
                "20: ButtonStyle",
                "21: ButtonStyle",
                "22: ButtonStyle",
                "26: ButtonStyle",
                "26: PrimitiveButtonStyle",
                "27: ButtonStyle",
                "29: ButtonStyle",
                "35: ButtonStyle",
                "36: buttonStyle(.plain",
                "37: buttonStyle(.borderless",
                "37: PlainButtonStyle(",
                "38: BorderlessButtonStyle(",
                "38: PlainButtonStyle",
                "40: buttonStyle(.plain",
                "44: buttonStyle(.borderless"),
            """
            let tile = Button(action: open) { Text(name) }.buttonStyle(TouchTilePress())
            let card = Button(action: open) { Text(name) }.buttonStyle(CardButtonStyle(kind: .primary, look: look))
            struct Wrapper<S: ButtonStyle>: View {}
            struct Holder<S>: View where S: ButtonStyle {}
            struct GenericArg: MyProto<any ButtonStyle> {}
            protocol GenericProto: Collection<ButtonStyle> {}
            struct MultiArg:
                MyProto<
                    ButtonStyle
                > {}
            let style: any ButtonStyle = TouchTilePress()
            var `struct`: ButtonStyle = TouchTilePress()
            func makeBody(configuration: ButtonStyleConfiguration) -> some View { configuration.label }
            func apply(class style: ButtonStyle, extension ext: PrimitiveButtonStyle) {}
            func multi(
                class style: ButtonStyle
            ) {}
            extension CardButtonStyle: Sendable {}
            extension ButtonStyle where Self == CardButtonStyle {}
            let shadow = NSMutableString(); shadow.append("x")
            let row = Button(action: open) { Text(name) }.buttonStyle(.row(.card)).buttonStyle(.plainRow)
            let held = MyPlainButtonStyleHolder(), words = text.plain, edge = field.borderless
            row.buttonStyle(
                .row(.card)
            )
            row.buttonStyle(
                kind == .plain ? .dim : .row)
            let next = text
                .plain
            let said = "struct X: ButtonStyle {} .shadow(radius: 2) .buttonStyle(.plain)"
            /// A press style (ButtonStyle) and .shadow(radius: 2).
            """));
  }

  @ParameterizedTest(name = "{0} in {1}")
  @MethodSource("rules")
  void aRuleFindsItsOffendingFixtureAndHoldsOverItsCleanOne(
      String rule, String path, String offending, List<String> found, String clean)
      throws Exception {
    write(path, offending);

    var refused = sh("ci/rules", "run", rule);

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        found.stream()
            .map(line -> line.split(": ", 2))
            .map(at -> path + ":" + at[0] + ": " + rule + ": " + at[1] + ": " + SAY.get(rule))
            .collect(Collectors.joining("\n", "", "\n")),
        refused.out());
    assertEquals(
        found.size() == 1
            ? "ci/rules: 1 finding; its line names its rule.\n"
            : "ci/rules: " + found.size() + " findings; each line names its rule.\n",
        refused.err());

    write(path, clean);

    var held = sh("ci/rules", "run", rule);

    assertEquals(0, held.exit(), held.out() + held.err());
    assertEquals("", held.out());
  }

  @Test
  void whatAppKitDrawsItselfAndTheTwoShadowsAreNamedOnlyByTheFilesThatDrawThem() throws Exception {
    var systems =
        "let words = enabled ? ink : NSColor.disabledControlTextColor\n"
            + "let grey = [NSColor.unemphasizedSelectedContentBackgroundColor,"
            + " .unemphasizedSelectedTextBackgroundColor].contains(color)\n";
    write("clients/SailApp/Sources/SailControls/SailList.swift", systems);
    write(
        "clients/SailApp/Sources/SailControls/Drawing.swift",
        systems + "let ink = NSColor.labelColor\n");
    write("clients/SailApp/Sources/SailControls/ShadowView.swift", "cast.shadowOpacity = 1\n");
    write("clients/SailApp/Sources/SailControls/Tooltip.swift", systems);

    var refused = sh("ci/rules", "run", "colours", "depth");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        List.of(
            "Drawing.swift:3: colours: NSColor.labelColor",
            "Tooltip.swift:1: colours: NSColor.disabledControlTextColor",
            "Tooltip.swift:2: colours: NSColor.unemphasizedSelectedContentBackgroundColor",
            "Tooltip.swift:2: colours: .unemphasizedSelectedTextBackgroundColor"),
        refused
            .out()
            .lines()
            .map(line -> line.replace("clients/SailApp/Sources/SailControls/", ""))
            .map(line -> line.replace(": " + SAY.get("colours"), ""))
            .toList());
  }

  @Test
  void theDesignSystemMayHoldLiteralsAndTheControlsMakeThePrimitives() throws Exception {
    write("clients/SailKit/Sources/SailDesign/Look.swift", "let canvas = RGB(0x0A0E11)\n");
    write("clients/SailKit/Sources/SailVT/Palette.swift", "let ink = RGB(0xF6F1E9)\n");
    write(
        "clients/SailApp/Sources/SailLook/Colours.swift",
        "let c = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)\n");
    write(
        "clients/SailApp/Sources/SailControls/SailButton.swift",
        "final class SailButton: NSButton {}\n");
    write(
        "clients/SailApp/Sources/SailControls/SailList.swift",
        "final class SailList: NSTableView {}\n");
    write(
        "clients/SailApp/Sources/SailDrive/Steps.swift",
        "let gap = NSStackView(); gap.spacing = 40; let a = NSAlert()\n");

    var held = sh("ci/rules", "run", "tokens", "colours", "components", "lists");

    assertEquals(0, held.exit(), held.out() + held.err());
  }

  @Test
  void onlyTheBuilderMakesAMenuAndOnlyThePopoverAndTheTooltipAPanel() throws Exception {
    var menu = "let menu = NSMenu(), item = NSMenuItem()\n";
    var panel =
        "let panel = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)\n";
    write("clients/SailApp/Sources/SailControls/SystemMenu.swift", menu);
    write("clients/SailApp/Sources/SailControls/Popover.swift", panel);
    write("clients/SailApp/Sources/SailControls/Tooltip.swift", panel);

    var held = sh("ci/rules", "run", "menus");

    assertEquals(0, held.exit(), held.out() + held.err());

    write("clients/SailApp/Sources/SailControls/SystemMenu.swift", menu + panel);
    write("clients/SailApp/Sources/SailControls/Popover.swift", panel + menu);
    write("clients/SailApp/Sources/SailControls/SailList.swift", menu);

    var found = sh("ci/rules", "run", "menus");

    assertEquals(1, found.exit(), found.out() + found.err());
    assertEquals(
        Stream.of(
                "Popover.swift:2: menus: NSMenu(",
                "Popover.swift:2: menus: NSMenuItem(",
                "SailList.swift:1: menus: NSMenu(",
                "SailList.swift:1: menus: NSMenuItem(",
                "SystemMenu.swift:2: menus: NSPanel(")
            .map(
                line ->
                    "clients/SailApp/Sources/SailControls/" + line + ": " + SAY.get("menus") + "\n")
            .collect(Collectors.joining()),
        found.out());
  }

  @Test
  void theKitItselfTheToolsAndAFileThatDoesNotImportSwiftUIAreNotTheKitRules() throws Exception {
    var menu = "Menu { Button(Words.open) {} } label: { Text(Words.more) }\n";
    write("clients/SailApp/Sources/SailControls/Kit.swift", "import SwiftUI\n" + menu);
    write("clients/SailApp/Sources/SailGallery/Sheet.swift", "import SwiftUI\n" + menu);
    write(
        PANE,
        "import AppKit\nlet field = TextField(frame: .zero)\nlet toggle = Toggle(look: look)\n");

    var held = sh("ci/rules", "run", "kit");

    assertEquals(new Ran(0, "", "ci/rules: held: kit.\n"), held);
  }

  @Test
  void aFileOnTheKitsAllowlistIsNotJudgedAndTheCommandPrintsTheList() throws Exception {
    write(SCREEN, "import SwiftUI\nToggle(Words.on, isOn: $on)\n");
    write(ALLOWLIST, "# The screens not restyled yet.\n" + SCREEN + "\n");

    assertEquals(new Ran(0, "", "ci/rules: held: kit.\n"), sh("ci/rules", "run", "kit"));
    var listed = sh("ci/rules", "allowlist", "kit");
    assertEquals(0, listed.exit(), listed.err());
    assertEquals(
        List.of(SCREEN), listed.out().lines().filter(line -> !line.startsWith("#")).toList());
  }

  @Test
  void checkFailsOnAFileTheAllowlistNamesThatIsGoneOrThatTheKitRuleFindsNothingIn()
      throws Exception {
    notYetRulesFindOneEach();
    write(SCREEN, "import SwiftUI\nText(Words.on)\n");
    write(ALLOWLIST, "# The screens not restyled yet.\n" + SCREEN + "\nclients/Gone.swift\n");

    assertEquals(
        new Ran(
            1,
            "",
            "ci/rules: ci/kit-allowlist lists "
                + SCREEN
                + ", which the kit rule finds nothing in now: take it off the list, which only"
                + " shrinks.\nci/rules: ci/kit-allowlist lists clients/Gone.swift, which no longer"
                + " exists: take it off the list, which only shrinks.\n"),
        sh("ci/rules", "check"));
  }

  @Test
  void onlyTheInterfacesFaceMakesAFontByItsSize() throws Exception {
    write(
        "clients/SailApp/Sources/SailLook/InterfaceFont.swift",
        "let font = NSFont.systemFont(ofSize: style.size); let spacer = NSFont.systemFont(ofSize: 1)\n");

    var held = sh("ci/rules", "run", "type");

    assertEquals(0, held.exit(), held.out() + held.err());
  }

  @Test
  void theFacesReadFromFilesMakeACoreTextFontAndNothingElse() throws Exception {
    var made = "let font = CTFontCreateWithFontDescriptor(descriptor, style.size, nil)\n";
    for (var maker : List.of("LabelFont", "TitleFont")) {
      write("clients/SailKit/Sources/SailDesign/" + maker + ".swift", made);
    }
    write("clients/SailKit/Sources/SailRenderer/TerminalFonts.swift", made);

    var held = sh("ci/rules", "run", "type");

    assertEquals(0, held.exit(), held.out() + held.err());

    write(
        "clients/SailKit/Sources/SailRenderer/TerminalFonts.swift",
        made + "let other = NSFont.systemFont(ofSize: 12)\n");
    write("clients/SailApp/Sources/SailLook/Colours.swift", made);

    var found = sh("ci/rules", "run", "type");

    assertEquals(1, found.exit(), found.out() + found.err());
    assertTrue(
        found.out().contains("SailRenderer/TerminalFonts.swift:2: type: systemFont(ofSize: 12"),
        found.out());
    assertTrue(
        found.out().contains("SailLook/Colours.swift:1: type: CTFontCreateWithFontDescriptor"),
        found.out());
    assertFalse(found.out().contains("Fonts.swift:1:"), found.out());
    assertFalse(found.out().contains("Font.swift:1:"), found.out());
  }

  @Test
  void aSleepOutsideTheTestsIsNotThisRules() throws Exception {
    write(KIT, "func pause() async throws { try await Task.sleep(for: .seconds(1)) }\n");

    assertEquals(0, sh("ci/rules", "run", "sleeps").exit());
  }

  @Test
  void sailTouchLookMayDeclareButtonStylesAndShadowsOnThePhone() throws Exception {
    write(
        "clients/SailPhone/Sources/SailTouchLook/CardButtonStyle.swift",
        "public struct CardButtonStyle: ButtonStyle {}\n");
    write(
        "clients/SailPhone/Sources/SailTouchLook/Depth.swift",
        "let shaded = view.shadow(color: c, radius: 2)\nlet bare = row.buttonStyle(.plain)\n");
    write(
        "clients/SailPhone/Sources/SailTouchLook/Sub/Nested.swift",
        "struct NestedPress: ButtonStyle {}\nlet shaded = view.shadow(radius: 2)\n");
    write(
        "clients/SailPhone/Tests/SailPhoneTests/PressTests.swift",
        "struct TestPress: ButtonStyle {}\nlet shaded = view.shadow(radius: 2)\n");
    write(
        PANE,
        "struct MacPress: ButtonStyle {}\nlet shaded = view.shadow(radius: 2)\n"
            + "let bare = row.buttonStyle(.plain)\n");

    assertEquals(new Ran(0, "", "ci/rules: held: touch.\n"), sh("ci/rules", "run", "touch"));

    write(
        "clients/SailPhone/Sources/SailPhoneDemo/Demo.swift",
        "private struct DemoPress: ButtonStyle {}\nlet shaded = view.shadow(radius: 2)\n"
            + "let bare = row.buttonStyle(.borderless)\n");
    write(
        "clients/SailPhone/Sources/SailTouchLookExtra/Extra.swift",
        "struct Extra: ButtonStyle {}\n");
    write(
        "clients/SailPhone/Sources/SailPhoneX/SailTouchLook/Impostor.swift",
        "struct Impostor: ButtonStyle {}\n");

    var refused = sh("ci/rules", "run", "touch");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of(
                "SailPhoneDemo/Demo.swift:1: touch: ButtonStyle",
                "SailPhoneDemo/Demo.swift:2: touch: shadow(",
                "SailPhoneDemo/Demo.swift:3: touch: buttonStyle(.borderless",
                "SailPhoneX/SailTouchLook/Impostor.swift:1: touch: ButtonStyle",
                "SailTouchLookExtra/Extra.swift:1: touch: ButtonStyle")
            .map(line -> "clients/SailPhone/Sources/" + line + ": " + SAY.get("touch") + "\n")
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void aDurationIsReadInBothAppsAndNotInTheDesignSystemTheSharedKitTheToolsOrThePhonesDemos()
      throws Exception {
    var timed = "fade.duration = 0.18\n";
    write("clients/SailKit/Sources/SailDesign/Look.swift", timed);
    write("clients/SailApp/Sources/SailLook/LookUI.swift", timed);
    write("clients/SailApp/Sources/SailDrive/Steps.swift", timed);
    write(KIT, timed);
    write("clients/SailPhone/Tests/SailPhoneTests/MotionTests.swift", timed);
    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", timed);
    write("clients/SailPhone/Sources/SailPhoneSessionDemo/DemoServer.swift", timed);
    write("clients/SailPhone/Sources/SailPhoneDemoLaunch/Launch.swift", timed);

    assertEquals(new Ran(0, "", "ci/rules: held: motion.\n"), sh("ci/rules", "run", "motion"));

    write("clients/SailApp/Sources/SailControls/Motion.swift", timed);
    write("clients/SailPhone/Sources/SailPhoneSession/Demo/Screen.swift", timed);
    write("clients/SailPhone/Sources/SailTouchLook/TouchMotion.swift", timed);

    var refused = sh("ci/rules", "run", "motion");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of(
                "SailApp/Sources/SailControls/Motion.swift",
                "SailPhone/Sources/SailPhoneSession/Demo/Screen.swift",
                "SailPhone/Sources/SailTouchLook/TouchMotion.swift")
            .map(
                file ->
                    "clients/" + file + ":1: motion: duration 0.18: " + SAY.get("motion") + "\n")
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void theKitsThatDefineTheCurvesTheDesignSystemAndTheToolsMayNameThem() throws Exception {
    var curved =
        "let enter = Animation.timingCurve(0.16, 1, 0.3, 1, duration: step)\n"
            + "let made = CAMediaTimingFunction(name: .linear)\n";
    write("clients/SailPhone/Sources/SailTouchLook/TouchMotion.swift", curved);
    write("clients/SailPhone/Sources/SailTouchLook/Sub/Settle.swift", curved);
    write("clients/SailApp/Sources/SailControls/Motion.swift", curved);
    write("clients/SailApp/Sources/SailControls/Kit/Kit.swift", curved);
    write("clients/SailApp/Sources/SailLook/LookUI.swift", curved);
    write("clients/SailKit/Sources/SailDesign/Look.swift", curved);
    write("clients/SailApp/Sources/SailDrive/Steps.swift", curved);
    write("clients/SailApp/Sources/SailTestPasskey/Key.swift", curved);
    write("clients/SailPhone/Tests/SailPhoneTests/MotionTests.swift", curved);

    assertEquals(new Ran(0, "", "ci/rules: held: curves.\n"), sh("ci/rules", "run", "curves"));

    write("clients/SailApp/Sources/SailControls/Kit/KitLoader.swift", curved);
    write("clients/SailApp/Sources/SailControls/Sub/Motion.swift", curved);
    write("clients/SailKit/Sources/SailChat/Rows.swift", curved);
    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", curved);

    var refused = sh("ci/rules", "run", "curves");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of(
                "SailApp/Sources/SailControls/Kit/KitLoader.swift",
                "SailApp/Sources/SailControls/Sub/Motion.swift",
                "SailKit/Sources/SailChat/Rows.swift",
                "SailPhone/Sources/SailPhoneDemo/Demo.swift")
            .flatMap(
                file ->
                    Stream.of(
                            ":1: curves: Animation.timingCurve(",
                            ":2: curves: CAMediaTimingFunction(")
                        .map(found -> "clients/" + file + found + ": " + SAY.get("curves") + "\n"))
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void theDrawersOwnSpringSteppedByArithmeticNamesNoCurve() throws Exception {
    write(
        "clients/SailPhone/Sources/SailPhoneShell/DrawerSlide.swift",
        """
        /// The drawer coming to rest: a critically damped spring from where it was let go, as `.smooth` of 0.28.
        struct DrawerSettle {
            static let response = Look.Timing.drawer
            func at(_ elapsed: Double) -> (progress: Double, done: Bool) {
                let omega = 2 * Double.pi / Self.response, decay = exp(-omega * elapsed)
                let away = (from - to + (speed + omega * (from - to)) * elapsed) * decay
                return (to + away, abs(away) < Self.rest)
            }
        }
        let link = CADisplayLink(target: tick, selector: #selector(Tick.tick))
        """);

    assertEquals(new Ran(0, "", "ci/rules: held: curves.\n"), sh("ci/rules", "run", "curves"));
  }

  @Test
  void theKitsThatDrawTheLoaderAndTheSpinnerMayUseTheSystemsOwn() throws Exception {
    var waited = "let wheel = ProgressView()\nlet veiled = words.redacted(reason: .placeholder)\n";
    write("clients/SailPhone/Sources/SailTouchLook/TouchBusyMark.swift", waited);
    write("clients/SailApp/Sources/SailControls/Spinner.swift", waited);
    write("clients/SailApp/Sources/SailControls/Kit/KitLoader.swift", waited);
    write("clients/SailApp/Sources/SailLook/LookUI.swift", waited);
    write("clients/SailApp/Sources/SailDrive/Steps.swift", waited);
    write("clients/SailPhone/Tests/SailPhoneTests/WaitTests.swift", waited);

    assertEquals(new Ran(0, "", "ci/rules: held: waits.\n"), sh("ci/rules", "run", "waits"));

    write(PANE, waited);
    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", waited);
    write("clients/SailPhone/Sources/SailTouchLookExtra/Extra.swift", waited);

    var refused = sh("ci/rules", "run", "waits");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of(
                "SailApp/Sources/SailShell/Pane.swift",
                "SailPhone/Sources/SailPhoneDemo/Demo.swift",
                "SailPhone/Sources/SailTouchLookExtra/Extra.swift")
            .flatMap(
                file ->
                    Stream.of(":1: waits: ProgressView(", ":2: waits: redacted(")
                        .map(found -> "clients/" + file + found + ": " + SAY.get("waits") + "\n"))
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void onlySailTouchLookNamesASystemSymbolOnThePhone() throws Exception {
    var drawn =
        "Image(systemName: Symbol.check.rawValue)\n"
            + "Button(\"Discard\", systemImage: \"trash\", role: .destructive) { discard() }\n"
            + "let image = UIImage(systemName: name, withConfiguration: configuration)\n"
            + "Image(Symbol.check)\n"
            + "Label(\"Close\", symbol: .close)\n"
            + "let said = \"Image(systemName: x)\" // systemImage: y\n";
    write("clients/SailPhone/Sources/SailTouchLook/TouchSymbol.swift", drawn);
    write("clients/SailPhone/Tests/SailPhoneTests/SymbolTests.swift", drawn);
    write(PANE, drawn);
    write(KIT, drawn);

    assertEquals(new Ran(0, "", "ci/rules: held: symbols.\n"), sh("ci/rules", "run", "symbols"));

    write(PHONE, drawn);
    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", drawn);

    var refused = sh("ci/rules", "run", "symbols");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of("SailPhoneDemo/Demo.swift", "SailPhoneX/Pane.swift")
            .flatMap(
                file ->
                    Stream.of(
                            ":1: symbols: systemName:",
                            ":2: symbols: systemImage:",
                            ":3: symbols: systemName:")
                        .map(
                            found ->
                                "clients/SailPhone/Sources/"
                                    + file
                                    + found
                                    + ": "
                                    + SAY.get("symbols")
                                    + "\n"))
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void aPhoneScreenTakesItsSizesAndGapsFromTheKit() throws Exception {
    var measured =
        "static let markHeight = 22.0\n"
            + "VStack(alignment: .leading, spacing: 2) {\n"
            + "static let rowHeight = Look.Size.bar\n"
            + "HStack(spacing: Look.Space.s) {\n";
    write("clients/SailPhone/Sources/SailTouchLook/TouchMeasure.swift", measured);
    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", measured);
    write("clients/SailPhone/Tests/SailPhoneTests/MeasureTests.swift", measured);

    assertEquals(
        new Ran(0, "", "ci/rules: held: sizes spacing.\n"),
        sh("ci/rules", "run", "sizes", "spacing"));

    write(PHONE, measured);

    var refused = sh("ci/rules", "run", "sizes", "spacing");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        PHONE
            + ":1: sizes: markHeight 22.0: "
            + SAY.get("sizes")
            + "\n"
            + PHONE
            + ":2: spacing: spacing 2: "
            + SAY.get("spacing")
            + "\n",
        refused.out());
  }

  @Test
  void onlySailTouchLookNamesAFeedbackGeneratorOnThePhone() throws Exception {
    var felt =
        "UIImpactFeedbackGenerator(style: .light).impactOccurred()\n"
            + "let fed = list.sensoryFeedback(.success, trigger: acted)\n";
    write("clients/SailPhone/Sources/SailTouchLook/Haptic.swift", felt);
    write("clients/SailPhone/Sources/SailTouchLook/Sub/Nested.swift", felt);
    write("clients/SailPhone/Tests/SailPhoneTests/HapticTests.swift", felt);
    write(PANE, felt);
    write(KIT, felt);

    assertEquals(new Ran(0, "", "ci/rules: held: haptics.\n"), sh("ci/rules", "run", "haptics"));

    write("clients/SailPhone/Sources/SailPhoneDemo/Demo.swift", felt);
    write("clients/SailPhone/Sources/SailTouchLookExtra/Extra.swift", felt);

    var refused = sh("ci/rules", "run", "haptics");

    assertEquals(1, refused.exit(), refused.err());
    assertEquals(
        Stream.of("SailPhoneDemo/Demo.swift", "SailTouchLookExtra/Extra.swift")
            .flatMap(
                file ->
                    Stream.of(
                            ":1: haptics: UIImpactFeedbackGenerator(",
                            ":2: haptics: sensoryFeedback(")
                        .map(
                            found ->
                                "clients/SailPhone/Sources/"
                                    + file
                                    + found
                                    + ": "
                                    + SAY.get("haptics")
                                    + "\n"))
            .collect(Collectors.joining()),
        refused.out());
  }

  @Test
  void codeInsideAnInterpolationIsCodeAndNothingElseInAStringIs() throws Exception {
    write(
        PANE,
        """
        let raw = #"NSAlert() "\\(x)" \\#(NSAlert())"#
        let quoted = "a \\"quote\\" and \\(name.map { "NSPanel(" }) then \\(NSAlert())"
        let shader = \"""
            NSAlert() // and a { brace
            \""";
        let match = line.matches(of: /NSAlert\\(/)
        """);

    var ran = sh("ci/rules", "run", "components", "comments");

    assertEquals(
        PANE
            + ":1: components: NSAlert(: "
            + SAY.get("components")
            + "\n"
            + PANE
            + ":2: components: NSAlert(: "
            + SAY.get("components")
            + "\n",
        ran.out());
  }

  @Test
  void aNestedBlockCommentEndsWhereItsOutermostEnds() throws Exception {
    write(PANE, "/* outer /* inner */ still NSAlert() */\nlet alert = NSAlert()\n");

    var ran = sh("ci/rules", "run", "components");

    assertEquals(PANE + ":2: components: NSAlert(: " + SAY.get("components") + "\n", ran.out());
  }

  @Test
  void checkHoldsTheRulesOnAndOnlyCountsTheRulesNotYetOn() throws Exception {
    notYetRulesFindOneEach();

    assertEquals(new Ran(0, "", HELD), sh("ci/rules", "check"));

    write(PANE, "let table = NSTableView()\n");

    assertEquals(
        new Ran(
            1,
            PANE + ":1: lists: NSTableView(: " + SAY.get("lists") + "\n",
            "ci/rules: 1 finding; its line names its rule.\n"),
        sh("ci/rules", "check"));
  }

  @Test
  void aRuleNotYetOnThatFindsNothingFailsCheckUntilItIsSwitchedOn() throws Exception {
    notYetRulesFindOneEach();
    Files.delete(repo.resolve(TEST));

    assertEquals(
        new Ran(
            1,
            "",
            "ci/rules: comments is not yet on and finds nothing now: switch it on, moving it from"
                + " NOT_YET to ON in ci/rules and its row in AGENTS.md to the rules on.\n"),
        sh("ci/rules", "check"));
  }

  @Test
  void theStepBothWorkflowsRunHoldsAPullRequestToItsEntryAndAPushToTheRulesOn() throws Exception {
    var step = ciStep(".github/workflows/ci.yml");
    assertEquals(step, ciStep(".github/workflows/clients.yml"));
    assertEquals(
        "${{ github.event_name == 'pull_request' && steps.base.outputs.base || '' }}", step.get(0));
    notYetRulesFindOneEach();
    var base = commit();
    git("checkout", "-q", "-b", "agent/the-spec");
    write(PANE, "let pane = 1\n");
    commit();

    assertEquals(
        new Ran(
            1,
            "",
            "ci/changelog: this change neither adds nor edits changes/the-spec.md, the entry its"
                + " branch agent/the-spec names (a branch agent/<name> keeps its entry in"
                + " changes/<name>.md): add it, holding its bullets as they would read under the"
                + " version heading (changes/README.md).\n"),
        bash(step.get(1), Map.of("BASE", base)));

    write("changes/the-spec.md", "- **Pane.** One.\n");
    commit();

    assertEquals(new Ran(0, "", HELD_WITH_ENTRY), bash(step.get(1), Map.of("BASE", base)));
    assertEquals(new Ran(0, "", HELD), bash(step.get(1), Map.of("BASE", "")));
  }

  @Test
  void bothWorkflowsHandEveryCheckOfWhatAPullRequestChangedTheOneBaseTheirBaseStepComputes()
      throws Exception {
    var ci = Files.readString(ROOT.resolve(".github/workflows/ci.yml"));
    var clients = Files.readString(ROOT.resolve(".github/workflows/clients.yml"));

    for (var workflow : List.of(ci, clients)) {
      assertTrue(workflow.contains(BASE_STEP), workflow);
      assertTrue(workflow.contains(DIFF_STEP), workflow);
    }
    assertTrue(ci.contains("      base: ${{ steps.base.outputs.base }}\n"), ci);
    assertTrue(ci.contains("          ${{ needs.changes.outputs.base }}\n"), ci);
  }

  @Test
  void aPullRequestMeasuredFromTheMergeItCheckedOutCountsOnlyTheBranchsChanges() throws Exception {
    var rules = ciStep(".github/workflows/ci.yml").get(1);
    notYetRulesFindOneEach();
    write(EXCLUSIONS, "a.Old=GodClass\n");
    var stale = commit();
    git("checkout", "-q", "-b", "agent/the-spec");
    write(PANE, "let pane = 1\n");
    write("changes/the-spec.md", "- **Pane.** One.\n");
    commit();
    git("checkout", "-q", "--detach", stale);
    write(JAVA, "class A {}\n");
    write("changes/other.md", "- **Other.** Merged first.\n");
    write(EXCLUSIONS, "a.Old=GodClass\na.New=GodClass\n");
    var moved = commit();
    git("merge", "-q", "--no-ff", "-m", "merge", "agent/the-spec");

    assertEquals(new Ran(0, "base=" + moved + "\n", ""), sh("ci/check", "base"));
    assertEquals(new Ran(0, "", HELD_WITH_ENTRY), bash(rules, pullRequest(moved)));
    assertEquals(
        new Ran(
            0,
            "clients=true\nmac=true\nsail=false\nci=false\nterminal=false\nswift=true\nbump=false\n"
                + "macos_units=false\n",
            ""),
        sh("ci/changes", "pull_request", moved));
    assertEquals(
        new Ran(
            0,
            "ci/exclusions: every class=rule pair of " + EXCLUSIONS + " is in " + moved + "'s.\n",
            ""),
        sh("ci/check", "exclusions", moved));

    assertEquals(
        new Ran(
            1,
            "",
            "ci/changelog: this change adds changes/other.md, but its branch agent/the-spec names"
                + " its entry changes/the-spec.md (a branch agent/<name> keeps its entry in"
                + " changes/<name>.md): put its bullets there instead.\n"),
        bash(rules, pullRequest(stale)));
    assertEquals(
        new Ran(
            0,
            "clients=true\nmac=true\nsail=true\nci=true\nterminal=true\nswift=true\nbump=false\n"
                + "macos_units=false\n",
            ""),
        sh("ci/changes", "pull_request", stale));
    var exclusionsFromStale =
        new Ran(
            1,
            "",
            "ci/exclusions: "
                + EXCLUSIONS
                + " only shrinks, and these class=rule pairs are not in "
                + stale
                + "'s:\n  a.New=GodClass\nFix the class instead: no class is added to the list and"
                + " no rule to an entry.\n");
    assertEquals(exclusionsFromStale, sh("ci/check", "exclusions", stale));
    assertEquals(exclusionsFromStale, sh("ci/check", "unit", "sail-infra", stale));
  }

  @Test
  void aShallowCloneOfAMergeIsToldToFetchItsHistoryNotThatItIsNoMerge(@TempDir Path elsewhere)
      throws Exception {
    var stale = commit();
    git("checkout", "-q", "-b", "agent/the-spec");
    commit();
    git("checkout", "-q", "-b", "merged", stale);
    commit();
    git("merge", "-q", "--no-ff", "-m", "merge", "agent/the-spec");
    var shallow = elsewhere.resolve("shallow");
    git("clone", "-q", "--depth", "1", "--branch", "merged", "file://" + repo, shallow.toString());

    assertEquals(
        new Ran(
            1,
            "",
            "ci/check: this clone is shallow, so HEAD's parents are not here: check it out with"
                + " fetch-depth: 0.\n"),
        run(List.of("bash", "ci/check", "base"), shallow, Map.of()));
  }

  @Test
  void aCommitThatIsNoMergeHoldsNoPullRequestsBase() throws Exception {
    commit();
    commit();

    assertEquals(
        new Ran(
            1,
            "",
            "ci/check: HEAD is no merge, so it holds no pull request's base: run this on the merge"
                + " a pull request's run checks out.\n"),
        sh("ci/check", "base"));
  }

  @Test
  void theReleasesFoldPassesTheStepAPushToMainRuns() throws Exception {
    var step = ciStep(".github/workflows/ci.yml");
    notYetRulesFindOneEach();
    write("CHANGELOG.md", "# Changelog\n");
    write("changes/one.md", "- **One.** Unreleased.\n");
    write("changes/two.md", "- **Two.** Unreleased.\n");
    commit();

    assertEquals(0, sh("ci/changelog", "0.77.0").exit());
    commit();

    assertEquals(new Ran(0, "", HELD), bash(step.get(1), Map.of("BASE", "")));
    assertEquals(0, sh("ci/changelog", "released", "0.77.0").exit());
  }

  @Test
  void theLocalCommandHoldsABranchThatLeftMainBeforeItsLastRelease() throws Exception {
    assertTrue(Files.readString(ROOT.resolve("CONTRIBUTING.md")).contains(LOCAL));
    assertTrue(Files.readString(ROOT.resolve("AGENTS.md")).contains(LOCAL));
    notYetRulesFindOneEach();
    write("CHANGELOG.md", "# Changelog\n");
    write("changes/old.md", "- **Old.** Unreleased.\n");
    var left = commit();
    git("checkout", "-q", "-b", "agent/fresh");
    write("changes/fresh.md", "- **Fresh.** New.\n");
    commit();
    git("checkout", "-q", "-b", "released", left);
    git("rm", "-q", "changes/old.md");
    write("CHANGELOG.md", "# Changelog\n\n## 0.76.0\n\n- **Old.** Unreleased.\n");
    git("update-ref", "refs/remotes/origin/main", commit());
    git("checkout", "-q", "agent/fresh");

    assertEquals(new Ran(0, "", HELD_WITH_ENTRY), bash(LOCAL, Map.of()));
    assertEquals(1, sh("ci/check", "rules", "origin/main").exit());
  }

  @Test
  void aBaseThatNamesNoCommitIsRefusedNeverHeld() throws Exception {
    notYetRulesFindOneEach();

    assertEquals(
        new Ran(
            1,
            "",
            "ci/changelog: BASE no-such-ref names no commit in this clone: fetch it, or give the"
                + " commit the change left, git merge-base origin/main HEAD.\n"),
        sh("ci/check", "rules", "no-such-ref"));
  }

  @Test
  void aRuleThatIsNoneIsRefusedNamingTheList() throws Exception {
    var ran = sh("ci/rules", "run", "spelling");

    assertEquals(2, ran.exit());
    assertEquals("ci/rules: 'spelling' is no rule; 'ci/rules list' names them.\n", ran.err());
  }

  @Test
  void theListSaysOfEveryRuleWhetherItIsOnAndItsSentence() throws Exception {
    assertEquals(
        new Ran(
            0,
            Stream.of(
                    "ellipsis (on)",
                    "lists (on)",
                    "tooltips (on)",
                    "corners (on)",
                    "colours (on)",
                    "depth (on)",
                    "motion (on)",
                    "curves (on)",
                    "waits (on)",
                    "type (on)",
                    "menus (on)",
                    "spacing (on)",
                    "sizes (on)",
                    "kit (on)",
                    "shortcuts (on)",
                    "touch (on)",
                    "haptics (on)",
                    "symbols (on)",
                    "sleeps (on)",
                    "changes (on)",
                    "comments (not yet on)",
                    "tokens (not yet on)",
                    "components (not yet on)",
                    "function-lines (not yet on)",
                    "parameters (not yet on)",
                    "nesting (not yet on)",
                    "file-lines (not yet on)")
                .map(
                    rule ->
                        rule
                            + ": "
                            + SAY.getOrDefault(rule.substring(0, rule.indexOf(' ')), CHANGES))
                .collect(Collectors.joining("\n", "", "\n")),
            ""),
        sh("ci/rules", "list"));
  }

  @Test
  void everyRuleOnHoldsInThisRepositoryAndEveryRuleNotYetOnStillFindsSomething() throws Exception {
    var ran = here("check");

    assertEquals(new Ran(0, "", HELD), ran);
  }

  private static String function(String name, int statements, String between) {
    return "func "
        + name
        + "() {\n"
        + IntStream.range(0, statements)
            .mapToObj(index -> "    let a" + index + " = " + index + "\n")
            .collect(Collectors.joining(between))
        + "}\n";
  }

  private static String lets(int count, String between) {
    return IntStream.range(0, count)
        .mapToObj(index -> "let a" + index + " = " + index + "\n")
        .collect(Collectors.joining(between));
  }

  private void notYetRulesFindOneEach() throws IOException {
    write(TEST, "// a note\n@Test func waits() async throws {}\n");
    write(
        KIT,
        "stack.spacing = 6\nlet alert = NSAlert()\n"
            + MANY
            + DEEP
            + function("long", 79, "")
            + lets(801, ""));
  }

  private static Map<String, String> pullRequest(String base) {
    return Map.of("BASE", base, "GITHUB_HEAD_REF", "agent/the-spec");
  }

  private static List<String> ciStep(String workflow) throws IOException {
    var step = CI_STEP.matcher(Files.readString(ROOT.resolve(workflow)));
    assertTrue(step.find(), workflow + " has no step 'The rules a script decides'");
    return List.of(step.group(1), step.group(2));
  }

  private Ran here(String... args) throws Exception {
    var command = new ArrayList<>(List.of("bash", ROOT.resolve("ci/rules").toString()));
    command.addAll(Arrays.asList(args));
    return run(command, ROOT, Map.of());
  }

  private String commit() throws Exception {
    git("add", "-A");
    git("commit", "-q", "--allow-empty", "-m", "change");
    return git("rev-parse", "HEAD").out().strip();
  }

  private void write(String path, String content) throws IOException {
    var file = repo.resolve(path);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
  }

  private Ran git(String... args) throws Exception {
    var command =
        new ArrayList<>(List.of("git", "-c", "user.name=CI", "-c", "user.email=ci@example.com"));
    command.addAll(Arrays.asList(args));
    var ran = run(command, repo, Map.of());
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.err());
    return ran;
  }

  private Ran sh(String... args) throws Exception {
    var command = new ArrayList<>(List.of("bash"));
    command.addAll(Arrays.asList(args));
    return run(command, repo, Map.of());
  }

  private Ran bash(String line, Map<String, String> env) throws Exception {
    return run(List.of("bash", "-c", line), repo, env);
  }

  private Ran run(List<String> command, Path directory, Map<String, String> env) throws Exception {
    var builder = new ProcessBuilder(command).directory(directory.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    builder.environment().remove("GITHUB_HEAD_REF");
    builder.environment().putAll(env);
    var ran = Child.run(builder);
    return new Ran(ran.exit(), ran.stdout(), ran.stderr());
  }
}
