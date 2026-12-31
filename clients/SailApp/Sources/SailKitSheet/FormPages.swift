import SailControls
import SailAPI
import SailLook
import SwiftUI

/// S3.17: the text area in each state, and grown to what it holds.
struct TextAreaPage: View {
    @State private var empty = ""
    @State private var brief = "Every weekday morning, read the open tasks and the approvals waiting on someone.\nPost one briefing in # sail."
    @State private var long = (1 ... 9).map { "\($0). Check the release branch builds before anything is tagged." }.joined(separator: "\n")

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                area("Rest · 5 lines") { Kit.TextArea("Instructions", text: $empty, placeholder: "What this agent does, in your words", helper: "Markdown is read as written") }
                area("Hover · line-3", shows: KitShows(hovered: true)) { Kit.TextArea("Instructions", text: $empty, placeholder: "What this agent does, in your words") }
                area("Focus · ink edge + 20% halo", shows: KitShows(focused: true)) { Kit.TextArea("Instructions", text: $brief) }
            }
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                area("Error · remedy under it") { Kit.TextArea("Instructions", text: $brief, error: FieldProblem("Instructions are at most 8,000 characters", remedy: "This is 212 over")) }
                area("Disabled · label stays readable") { Kit.TextArea("Instructions", text: $brief, helper: "Only its owner changes them").disabled(true) }
                area("Grows with its lines, to 12, then scrolls") { Kit.TextArea("Checklist", text: $long, code: true) }
            }
            .padding(.top, Look.Space.xl)
        }
    }

    private func area(_ caption: String, shows: KitShows = KitShows(), @ViewBuilder _ content: () -> some View) -> some View {
        Specimen(caption, shows: shows) { content().frame(width: 320) }
    }
}

/// S3.18: the select, a pop-up button of the value chosen, in each state.
struct SelectPage: View {
    private static let channels: [(value: String, title: String)] = [("c1", "# sail"), ("c2", "# infra"), ("c3", "# design-review")]
    @State private var chosen: String? = "c1"
    @State private var none: String?

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                ForEach(Shown.allCases, id: \.self) { shown in
                    Specimen(shown.caption, shows: shown.shows) { Kit.Select("Home channel", Self.channels, chosen: $chosen).disabled(shown == .disabled) }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                Specimen("None chosen · says what to choose") { Kit.Select("Home channel", Self.channels, chosen: $none, placeholder: "Choose a channel") }
                Specimen("In a form's row") {
                    Kit.FormField("Home channel", helper: "Where it posts unless told otherwise") { Kit.Select("Home channel", Self.channels, chosen: $chosen) }
                }
            }
            .padding(.top, Look.Space.xl)
        }
    }
}

/// S3.19: the switch, off and on, in each state.
struct SwitchPage: View {
    @State private var off = false
    @State private var on = true

    var body: some View {
        Stage {
            ForEach([false, true], id: \.self) { value in
                HStack(alignment: .top, spacing: Look.Space.xxl) {
                    ForEach(Shown.allCases, id: \.self) { shown in
                        Specimen("\(value ? "On" : "Off") · \(shown.caption.lowercased())", shows: shown.shows) {
                            Kit.Switch("Every channel", on: value ? $on : $off).frame(width: 170).disabled(shown == .disabled)
                        }
                    }
                }
                .padding(.top, value ? Look.Space.xl : 0)
            }
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                Specimen("With its helper line") {
                    Kit.Switch("Say nothing when there is nothing to say", helper: "A run that finds nothing new posts no message.", on: $on).frame(width: Look.readableWidth)
                }
            }
            .padding(.top, Look.Space.xl)
        }
    }
}

/// S3.20: words shown once, to copy: a secret, and what leads to one.
struct SecretPage: View {
    var body: some View {
        Stage {
            VStack(alignment: .leading, spacing: Look.Space.l) {
                Specimen("A secret · drawn masked, not selectable, Copy takes it whole (concealed on the pasteboard)") {
                    Kit.SecretRow("Token", value: "sail_run_a0specimen0not0a0real0token000", shown: "sail_" + String(repeating: "•", count: 24)).frame(width: Look.readableWidth)
                }
                Specimen("Not a secret · whole, selectable, copied as plain words") {
                    Kit.SecretRow("Address", value: "wss://sail.standardapplied.com/v1/runner/connect").frame(width: Look.readableWidth)
                }
                Specimen("Long words wrap whole") {
                    Kit.SecretRow("Webhook address", value: "https://sail.standardapplied.com/v1/hooks/routines/00000000-0000-7000-8000-000000000128/triggers/t2", helper: "Post to it to wake this agent")
                        .frame(width: Look.readableWidth)
                }
            }
        }
    }
}

/// S3.21: a form as a page: its head's acts, a refusal over its sections, a section's words, and each control in its row; then the
/// same form while its write is under way.
struct FormSheetPage: View {
    private static let kinds: [(value: Int, title: String)] = [(0, "A Mac"), (1, "A cloud server")]
    private static let channels: [(value: String, title: String)] = [("c1", "# sail"), ("c2", "# infra")]
    @State private var name = "Release captain"
    @State private var slug = "Release Captain"
    @State private var kind = 1
    @State private var channel: String? = "c2"
    @State private var words = "Cut the release branch on Thursdays.\nPost the notes in # sail once the build is green."
    @State private var quiet = true
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            page("Rest · Cancel, then the one primary", acts: FormActs("Create agent", cancel: "Cancel", submit: {}), refusal: nil)
            page("Refused · the server's words over the form, a field's under it", acts: FormActs("Create agent", cancel: "Cancel", submit: {}), refusal: "Only an admin creates an agent in # infra.", failed: true)
            page("Its write under way · the primary busy, every field off", acts: FormActs("Create agent", busy: "Creating", cancel: "Cancel", submit: {}), refusal: nil)
            page("Not yet sendable · the primary off", acts: FormActs("Create agent", enabled: false, cancel: "Cancel", submit: {}), refusal: nil, short: true)
        }
    }

    private func page(_ caption: String, acts: FormActs, refusal: String?, failed: Bool = false, short: Bool = false) -> some View {
        Specimen(caption) {
            FormPage("New agent", crumb: Kit.PlaceLine.Crumb("Agents", identifier: "") {}, acts: acts, refusal: refusal.map { FieldProblem($0) }) {
                Kit.FormSection("Identity") {
                    Kit.TextField("Name", text: short ? .constant("") : $name, placeholder: "Release captain")
                    if !short {
                        Kit.TextField("Short name", text: $slug, helper: "Lowercase, no spaces", error: failed ? FieldProblem("Short names are lowercase with no spaces", remedy: "Try release-captain") : nil)
                        Kit.FormField("Kind", helper: "Runs sandboxes for everyone.") { Kit.Segmented("Kind", Self.kinds, chosen: $kind) }
                        Kit.FormField("Home channel") { Kit.Select("Home channel", Self.channels, chosen: $channel) }
                    }
                }
                if !short {
                    Kit.FormSection("Instructions", note: "What it does each time it wakes.") {
                        Kit.TextArea(text: $words)
                        Kit.Switch("Say nothing when there is nothing to say", helper: "A run that finds nothing new posts no message.", on: $quiet)
                    }
                }
            }
            .frame(height: short ? 200 : failed ? 760 : 700)
            .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box))
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
        }
    }
}
