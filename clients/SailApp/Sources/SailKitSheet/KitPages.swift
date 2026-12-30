import SailControls
import SailLook
import SailVT
import SwiftUI

/// The kit's pages: one for each component section of the design's gallery (`sail-plan/design/gallery`, S3), every state of each
/// component side by side, drawn from the kit's own views, named as the gallery's sections are. `SailShots` draws them offscreen and
/// the drive's kit gallery window shows them for real frames.
@MainActor
public enum KitPages {
    /// The pages, in the gallery's order: its section label and the page.
    public static let pages: [(name: String, page: AnyView)] = [
        ("S3.1-Button", AnyView(ButtonPage())), ("S3.2-IconButton", AnyView(IconButtonPage())), ("S3.3-Tabs", AnyView(TabsPage())),
        ("S3.4-Segmented", AnyView(SegmentedPage())), ("S3.5-Menu", AnyView(MenuPage())), ("S3.6-Tooltip", AnyView(TooltipPage())),
        ("S3.7-TextField", AnyView(FieldPage())), ("S3.8-ListRow", AnyView(RowPage())), ("S3.9-SectionHead", AnyView(HeadPage())),
        ("S3.10-Badge", AnyView(BadgePage())), ("S3.11-Card", AnyView(CardPage())), ("S3.12-EmptyState", AnyView(EmptyPage())),
        ("S3.13-Banner", AnyView(BannerPage())), ("S3.14-Avatar", AnyView(AvatarPage())), ("S3.15-Toast", AnyView(ToastPage())),
        ("S3.16-Loading", AnyView(LoadingPage())), ("S3.17-TextArea", AnyView(TextAreaPage())), ("S3.18-Select", AnyView(SelectPage())),
        ("S3.19-Switch", AnyView(SwitchPage())), ("S3.20-Secret", AnyView(SecretPage())), ("S3.21-Form", AnyView(FormSheetPage())),
    ]

    /// The page's width, the gallery's column.
    public static let width = 1180.0

    /// `page` in `look`, on the main ground, at the sheet's width.
    public static func framed(_ page: AnyView, look: Look, mono: MonoFaces, serif: SerifFaces, rightToLeft: Bool = false) -> some View {
        page
            .padding(Look.Space.xxl)
            .frame(width: width, alignment: .topLeading)
            .background(Color(look.surface))
            .environment(\.look, look)
            .environment(\.mono, mono)
            .environment(\.serif, serif)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }
}

/// A specimen and its caption under it.
struct Specimen<Content: View>: View {
    let caption: String
    let shows: KitShows
    let content: Content
    @Environment(\.look) private var look

    init(_ caption: String, shows: KitShows = KitShows(), @ViewBuilder content: () -> Content) {
        self.caption = caption
        self.shows = shows
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            content.environment(\.kitShows, shows)
            Text(caption).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).fixedSize()
        }
    }
}

/// A stage of specimens on a ground: the page's, the panel's or the chrome's, under a hairline at a box's corner.
struct Stage<Content: View>: View {
    enum Ground {
        case main, panel, chrome
    }

    let ground: Ground
    let content: Content
    @Environment(\.look) private var look

    init(_ ground: Ground = .main, @ViewBuilder content: () -> Content) {
        self.ground = ground
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(Look.Space.xxl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Look.Corner.box).fill(Color(fill)))
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
    }

    private var fill: RGB {
        switch ground {
        case .main: look.surface
        case .panel: look.panel
        case .chrome: look.chrome
        }
    }
}

/// A side panel's width of rows on the panel's ground, as the gallery's row specimens stand.
struct Panel<Content: View>: View {
    let content: Content
    @Environment(\.look) private var look

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.vertical, ListRowMeasure.tileInset)
            .frame(width: ShellMeasure.sidePanel)
            .background(RoundedRectangle(cornerRadius: Look.Corner.panel).fill(Color(look.panel)))
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.panel).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
    }
}

/// The states the gallery's tables show, in its order.
enum Shown: CaseIterable {
    case rest, hover, pressed, focus, disabled

    var caption: String {
        switch self {
        case .rest: "Rest"
        case .hover: "Hover"
        case .pressed: "Pressed"
        case .focus: "Focus"
        case .disabled: "Disabled"
        }
    }

    var shows: KitShows {
        KitShows(hovered: self == .hover || self == .pressed, pressed: self == .pressed, focused: self == .focus)
    }
}
