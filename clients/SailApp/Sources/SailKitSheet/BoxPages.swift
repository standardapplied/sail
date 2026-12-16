import SailControls
import SailLook
import SwiftUI

/// S3.11: a board card at rest, hovered, pressed, with the keys, dragged, and cut at two lines.
struct CardPage: View {
    static let more = Kit.RowAction.more([]) { _ in }

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                ForEach(Array([("Rest", KitShows()), ("Hover · line-3 edge, ⋯ shows", KitShows(hovered: true)), ("Pressed · hover fill", KitShows(hovered: true, pressed: true)), ("Focus · keys on the board", KitShows(focused: true))].enumerated()), id: \.offset) { _, state in
                    Specimen(state.0, shows: state.1) { card() }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                Specimen("Dragging · lifted copy, dashed place") {
                    ZStack(alignment: .topLeading) {
                        Kit.CardPlace().frame(width: CardMeasure.width, height: CardMeasure.lifted)
                        card(lifted: true).rotationEffect(.degrees(CardMeasure.tilt)).offset(x: Look.Space.m, y: Look.Space.l)
                    }
                    .padding(.bottom, Look.Space.l)
                }
                Specimen("Two lines at most, then cut · Failed in danger") {
                    Kit.Card(glyph: .failed, said: "Failed", title: "Drive in both looks failed at step 14 of 22 while opening the account menu", claim: "# sail · Claude Code on Cloud", assignee: "Claude", age: "3m", more: Self.more)
                        .frame(width: CardMeasure.width)
                }
            }
            .padding(.top, Look.Space.xxl)
        }
    }

    private func card(lifted: Bool = false) -> some View {
        Kit.Card(glyph: .working, said: "Working", title: "V8c shell polish", claim: "# sail · Claude Code on Cloud", assignee: "Claude", age: "12m", more: Self.more, lifted: lifted)
            .frame(width: CardMeasure.width)
    }

    /// A board column's width, the dragged card's place, and its tilt as the gallery draws it.
    enum CardMeasure {
        static let width = 260.0, lifted = 92.0, tilt = -1.5
    }
}

/// S3.12: the empty state, only empty and with something missing.
struct EmptyPage: View {
    var body: some View {
        HStack(alignment: .top, spacing: Look.Space.l) {
            Stage {
                Kit.EmptyState(tile: .empty, title: "No threads yet", sentence: "Threads in sail show here once someone starts one.", button: Kit.EmptyAction("New thread", primary: true) {})
                    .padding(.vertical, Look.Space.l)
                Caption("Only empty · solid edge · primary (the view's main action)").frame(maxWidth: .infinity)
            }
            Stage {
                Kit.EmptyState(tile: .missing, title: "No computer to run on", sentence: "Open Sail on your Mac or start a Cloud computer.", button: Kit.EmptyAction("Open Computers") {})
                    .padding(.vertical, Look.Space.l)
                Caption("Something missing · dashed line-3 · secondary M").frame(maxWidth: .infinity)
            }
        }
    }
}

/// S3.13: a banner that tells, one that says what went wrong, and an inline error under its field.
struct BannerPage: View {
    @State private var name = "pre resize"

    var body: some View {
        Stage {
            VStack(alignment: .leading, spacing: Look.Space.m) {
                Kit.Banner(title: "The drive is running on sail-drive", sentence: "Screens update when it finishes. 14 of 22 steps done.", dismiss: {}) {
                    Kit.Button("Show steps", size: .small) {}
                }
                Kit.Banner(.error, title: "Could not reach Uday's Mac", sentence: "Open Sail on your Mac to reconnect.") {
                    Kit.Button("Try again", size: .small) {}
                }
                VStack(alignment: .leading, spacing: FieldSize.gap) {
                    Kit.TextField("Snapshot name", text: $name, error: "A snapshot named pre resize exists").frame(width: 320)
                    Kit.Button("Use pre-resize-2", kind: .quiet, size: .small) {}
                }
                .padding(.top, Look.Space.s)
            }
        }
    }
}

/// S3.14: avatars at their sizes and states, and the company's tile.
struct AvatarPage: View {
    var body: some View {
        Stage(.chrome) {
            HStack(alignment: .center, spacing: Look.Space.xxl) {
                Specimen("16") { Kit.Avatar("Uday", side: AvatarMeasure.small) }
                Specimen("20") { Kit.Avatar("Uday", side: AvatarMeasure.medium) }
                Specimen("28") { Kit.Avatar("Uday Dewan", opens: true) }
                Specimen("Hover", shows: KitShows(hovered: true)) { Kit.Avatar("Uday Dewan", opens: true) }
                Specimen("Focus", shows: KitShows(focused: true)) { Kit.Avatar("Uday Dewan", opens: true) }
                Specimen("Monogram") { Kit.CompanyTile("Standard Applied") }.padding(.leading, Look.Space.xxl)
                Specimen("Hover", shows: KitShows(hovered: true)) { Kit.CompanyTile("Standard Applied") }
                Specimen("Open") { Kit.CompanyTile("Standard Applied", open: true) }
                Specimen("Focus", shows: KitShows(focused: true)) { Kit.CompanyTile("Standard Applied") }
            }
        }
    }
}

/// S3.15: a toast, turned over to ink.
struct ToastPage: View {
    var body: some View {
        Stage {
            Specimen("Inverse box · content in the other look") {
                Kit.Toast("Pushing agent/v8c to main", detail: "3 of 5 checks passed", action: ("Show", {}), close: {})
            }
        }
    }
}
