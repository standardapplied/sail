import SailAPI
import SailLook
import SwiftUI

extension Kit {
    /// A banner (DESIGN-SYSTEM.md section 5, Banner): the `well` under a 1 px `line` at a box's corner, padded 12; its icon 16 in
    /// `ink-2`, its title in `label` 500 `ink` and its sentence in `small` `ink-2`, an error's icon and title in the danger; its actions
    /// as secondary S buttons at its end, and a close (an IconButton 20) where it may be dismissed.
    public struct Banner<Actions: View>: View {
        let tone: BannerTone
        let title: String
        let sentence: String?
        let dismiss: (() -> Void)?
        let actions: Actions
        @Environment(\.look) private var look

        public init(_ tone: BannerTone = .info, title: String, sentence: String? = nil, dismiss: (() -> Void)? = nil, @ViewBuilder actions: () -> Actions) {
            self.tone = tone
            self.title = title
            self.sentence = sentence
            self.dismiss = dismiss
            self.actions = actions()
        }

        public var body: some View {
            let paint = BannerPaint(tone, look: look), box = RoundedRectangle(cornerRadius: Look.Corner.box)
            HStack(alignment: .top, spacing: Look.Space.m) {
                Kit.Icon(.line(tone.icon), side: ListRowMeasure.glyph)
                    .foregroundStyle(Color(paint.mark))
                    .padding(.top, (TextStyle.label.lineHeight - ListRowMeasure.glyph) / 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.interface(.label)).foregroundStyle(Color(paint.title))
                    if let sentence { Text(sentence).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
                }
                Spacer(minLength: 0)
                HStack(spacing: Look.Space.s) {
                    actions
                    if let dismiss { Kit.IconButton(.symbol(.close), tip: KitWords.dismiss, size: .row, action: dismiss) }
                }
            }
            .padding(Look.Space.m)
            .background(box.fill(Color(look.fillWell)))
            .overlay(box.strokeBorder(Color(look.separator), lineWidth: Look.hairline))
            .accessibilityElement(children: .contain)
        }
    }

    /// What was wrong, under the field or row it is about (DESIGN-SYSTEM.md section 5, Inline error): a 12 error icon and `small`
    /// words in the danger, the remedy under them in `ink-2`, both wrapping in one column beside the icon.
    public struct InlineError: View {
        let words: String
        let remedy: String?
        @Environment(\.look) private var look

        public init(_ words: String, remedy: String? = nil) {
            self.words = words
            self.remedy = remedy
        }

        public init(_ problem: FieldProblem) {
            self.init(problem.said, remedy: problem.remedy)
        }

        public var body: some View {
            HStack(alignment: .top, spacing: FieldSize.gap) {
                // As tall as one line of the words, so the mark stands beside the first however far they wrap.
                Text(verbatim: " ")
                    .hidden()
                    .frame(width: FieldSize.errorMark)
                    .overlay { Kit.Icon(.line(.error), side: FieldSize.errorMark).foregroundStyle(Color(look.error)) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(words).foregroundStyle(Color(look.error))
                    if let remedy { Text(remedy).foregroundStyle(Color(look.textSecondary)) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.interface(.small))
            .accessibilityElement(children: .combine)
        }
    }

    /// A toast (DESIGN-SYSTEM.md section 5, Toast): work under way or done in the background, in an `inverse` box at a floating
    /// thing's corner with the floating shadow, 340 wide, drawn in the other look: what is happening in `label`, how far in `small`,
    /// one secondary S action and a close. It never takes the keys.
    public struct Toast: View {
        let words: String
        let detail: String?
        let action: (title: String, press: () -> Void)?
        let close: (() -> Void)?
        @Environment(\.look) private var look

        public init(_ words: String, detail: String? = nil, action: (title: String, press: () -> Void)? = nil, close: (() -> Void)? = nil) {
            self.words = words
            self.detail = detail
            self.action = action
            self.close = close
        }

        public var body: some View {
            let over = look.turnedOver
            HStack(spacing: Look.Space.m) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(words).font(.interface(ToastMeasure.words)).foregroundStyle(Color(over.text))
                    if let detail { Text(detail).font(.digits(ToastMeasure.detail)).foregroundStyle(Color(over.textSecondary)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let action { Kit.Button(action.title, size: .small, action: action.press) }
                if let close { Kit.IconButton(.symbol(.close), tip: KitWords.close, size: .row, action: close) }
            }
            .environment(\.look, over)
            .padding(.vertical, Look.Space.m)
            .padding(.leading, Look.Space.l)
            .padding(.trailing, Look.Space.s)
            .frame(width: ToastMeasure.width)
            .background(RoundedRectangle(cornerRadius: Look.Corner.panel).fill(Color(look.inverse)))
            .depth(.floating)
            .accessibilityElement(children: .contain)
        }
    }

    /// A person's disc (DESIGN-SYSTEM.md section 5, Avatar): 16, 20 or 28; initials on `well-2` in `small` 500 `ink-2` (one letter
    /// under 28, two at 28), or no one's (signed out): a person's outline in `ink-2` inside a `line-2` ring; a `hover` ring 2 pt
    /// outside it under the pointer where it opens something, a `selected` one while what it opens shows; the focus ring.
    public struct Avatar: View {
        let name: String?
        let side: Double
        let opens: Bool
        let on: Bool
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        /// `name` nil: no one is signed in.
        public init(_ name: String?, side: Double = AvatarMeasure.large, opens: Bool = false, on: Bool = false) {
            self.name = name
            self.side = side
            self.opens = opens
            self.on = on
        }

        public static func initials(_ name: String, two: Bool) -> String {
            let words = name.split(whereSeparator: \.isWhitespace)
            let letters = two && words.count > 1 ? [words[0].first, words[1].first] : two ? Array(name.prefix(2)).map(Optional.some) : [name.first]
            return String(letters.compactMap(\.self)).uppercased()
        }

        public var body: some View {
            Group {
                if let name {
                    Text(Self.initials(name, two: side >= AvatarMeasure.large))
                        .font(.interface(TextStyle.small.weighted(.medium)))
                        .background(Circle().fill(Color(look.fillWellStrong)).frame(width: side, height: side))
                } else {
                    Kit.Icon(.symbol(.person), side: ButtonSize.mark)
                        .background(Circle().strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline).frame(width: side, height: side))
                }
            }
            .foregroundStyle(Color(look.textSecondary))
            .frame(width: side, height: side)
            .background(Circle().strokeBorder(ring, lineWidth: AvatarMeasure.ring).padding(-AvatarMeasure.ring))
            .focusRing(shows.focused, radius: Look.Corner.full(side))
            .onHover { hovering = $0 }
            .accessibilityLabel(name ?? "")
        }

        private var ring: Color {
            guard opens else { return .clear }
            return on ? Color(look.fillChosen) : hovering || shows.hovered ? Color(look.fillHover) : .clear
        }
    }

    /// What a press on an avatar or the company's tile does: it is then a button, its tooltip `tip` beside it on the rail, and
    /// it answers the press as ``PressStyle`` does.
    public struct Pressed<Face: View>: View {
        let face: Face
        let tip: String
        let beside: Bool
        let press: () -> Void

        public init(tip: String, beside: Bool = false, press: @escaping () -> Void, @ViewBuilder face: () -> Face) {
            self.face = face()
            self.tip = tip
            self.beside = beside
            self.press = press
        }

        public var body: some View {
            SwiftUI.Button(action: press) { face }
                .buttonStyle(PressStyle())
                .tip(tip, beside: beside)
                .accessibilityLabel(tip)
        }
    }

    /// The company's tile (DESIGN-SYSTEM.md section 5, CompanyTile): 32 at the tile's corner, a two-letter monogram on `inverse` in
    /// `label` 600 `on-inverse` (or its logo on `main` under a `line` edge); a 2 pt `line-2` ring 2 pt outside it under the pointer,
    /// `line-3` while its switcher shows. Its name is its tooltip.
    public struct CompanyTile<Logo: View>: View {
        let name: String
        let open: Bool
        let logo: Logo?
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        public init(_ name: String, open: Bool = false, logo: Logo?) {
            self.name = name
            self.open = open
            self.logo = logo
        }

        public var body: some View {
            let tile = RoundedRectangle(cornerRadius: Look.Corner.tile)
            Group {
                if let logo {
                    logo.background(tile.fill(Color(look.surface))).overlay(tile.strokeBorder(Color(look.separator), lineWidth: Look.hairline))
                } else {
                    Text(Kit.Avatar.initials(name, two: true))
                        .font(.interface(.labelStrong))
                        .foregroundStyle(Color(look.onInverse))
                        .frame(width: Look.Size.railTile, height: Look.Size.railTile)
                        .background(tile.fill(Color(look.inverse)))
                }
            }
            .frame(width: Look.Size.railTile, height: Look.Size.railTile)
            .clipShape(tile)
            .overlay {
                if open || hovering || shows.hovered {
                    RoundedRectangle(cornerRadius: Look.Corner.tile + AvatarMeasure.reach)
                        .strokeBorder(Color(open ? look.separatorDashed : look.separatorStrong), lineWidth: AvatarMeasure.ring)
                        .padding(-AvatarMeasure.reach)
                }
            }
            .focusRing(shows.focused, radius: Look.Corner.tile)
            .onHover { hovering = $0 }
            .accessibilityLabel(name)
        }
    }
}

public extension Kit.CompanyTile where Logo == EmptyView {
    init(_ name: String, open: Bool = false) {
        self.init(name, open: open, logo: nil)
    }
}

public extension Kit.Banner where Actions == EmptyView {
    init(_ tone: BannerTone = .info, title: String, sentence: String? = nil, dismiss: (() -> Void)? = nil) {
        self.init(tone, title: title, sentence: sentence, dismiss: dismiss) { EmptyView() }
    }
}

/// An avatar's sides and its hover ring's width.
public enum AvatarMeasure {
    public static let small = 16.0, medium = 20.0, large = Look.Size.avatar, ring = 2.0, reach = 4.0
}
