import SailControls
import SailAPI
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
                Kit.EmptyState(tile: .missing, title: "No machine to run on", sentence: "Open Sail on your Mac or add a Cloud server.", button: Kit.EmptyAction("Open Compute") {})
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
                    Kit.TextField("Snapshot name", text: $name, error: FieldProblem("A snapshot named pre resize exists")).frame(width: 320)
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

/// S3.16: loading (DESIGN-SYSTEM.md section 3.6): a skeleton in the shape of each list it stands for, a page's rows under its
/// title, a conversation's messages, the line a slow wait adds after 3 s, and a busy button's compact spinner; then the wait
/// that owns a whole surface (section 3.7): Sail's mark drawing itself with its line, its slow line, the mark still and
/// drawing, and the one spinner. Drawn still: the sheet shows each stage, not the clock.
struct LoadingPage: View {
    static let threads = Array(repeating: SkeletonRow.list(level: 1, glyph: true), count: 3)
    static let cloud: [SkeletonRow] = [.subHead, .list(level: 1, glyph: true), .list(level: 1, glyph: true)]

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.l) {
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage(.panel) {
                    Specimen("Home · a channel's threads · 3 rows at level 1") { loader(Self.threads, .skeleton).frame(width: LoadingMeasure.panel) }
                }
                Stage(.panel) {
                    Specimen("Inbox · two-line rows") { loader(Array(repeating: .twoLine, count: 2), .skeleton).frame(width: LoadingMeasure.panel) }
                }
                Stage(.panel) {
                    Specimen("Terminals · Cloud · sub-head and 2 rows") { loader(Self.cloud, .skeleton).frame(width: LoadingMeasure.panel) }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage {
                    Specimen("A page's rows under its real title") {
                        PageSection("Routines") { loader(Array(repeating: .page(glyph: false), count: 3), .skeleton) }.frame(width: LoadingMeasure.page)
                    }
                }
                Stage {
                    Specimen("A thread's conversation · two messages") { loader([.message(lines: 2), .message(lines: 3)], .skeleton).frame(width: LoadingMeasure.page) }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage(.panel) {
                    Specimen("After 3 s · one line says what it waits on") { loader(Self.threads, .slow).frame(width: LoadingMeasure.panel) }
                }
                Stage {
                    Specimen("Busy · the spinner in the icon's place after 150 ms, label and width held") {
                        HStack(spacing: Look.Space.l) {
                            Kit.Button("Push to main", icon: .symbol(.send)) {}
                            Kit.Button("Push to main", icon: .symbol(.send), busy: true) {}
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage {
                    Specimen("A surface starting · Sail's mark drawing itself, one line under it") { starting(.skeleton) }
                }
                Stage {
                    Specimen("After 3 s · a second line says what it waits on") { starting(.slow) }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage {
                    Specimen("The mark · still on its tile, and drawing") {
                        HStack(spacing: Look.Space.xl) {
                            Kit.Mark(.still, said: "Sail")
                            Kit.Mark(.drawing, said: "Starting")
                        }
                    }
                }
                Stage {
                    Specimen("The spinner · one ring, in a control and on its own") {
                        HStack(spacing: Look.Space.xl) {
                            Kit.Spinner()
                            Kit.Spinner(side: SpinnerRing.size)
                        }
                    }
                }
            }
        }
    }

    private func starting(_ stage: LoadingStage) -> some View {
        Kit.MarkLoader("Starting this thread's computer", waitsOn: "Waiting for the server", identifier: "kit.markLoader", standing: stage)
            .frame(width: LoadingMeasure.page, height: LoadingMeasure.surface)
    }

    private func loader(_ rows: [SkeletonRow], _ stage: LoadingStage) -> some View {
        Kit.Loader(rows, waitsOn: "Waiting for the server", said: "Loading…", identifier: "kit.loader", standing: stage)
    }

    enum LoadingMeasure {
        static let panel = 260.0, page = 420.0, surface = 160.0
    }
}
