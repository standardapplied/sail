import SailDesign
import SwiftUI
import UIKit

/// A row of a ``TouchMenuCard``: a place or a view the card leads to, its glyph and its name, a quiet value at its end where it has one,
/// the current one filled, a chevron where it opens a page.
public struct TouchMenuItem: Identifiable, Equatable {
    public let id: String
    public let symbol: Symbol
    public let title: String
    /// Trailing quiet text; nil draws nothing.
    public var value: String?
    /// The filled row: the view shown now.
    public var isCurrent: Bool
    /// A trailing chevron: it opens a page.
    public var goes: Bool

    public init(id: String, symbol: Symbol, title: String, value: String? = nil, isCurrent: Bool = false, goes: Bool = false) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.value = value
        self.isCurrent = isCurrent
        self.goes = goes
    }
}

/// One of the bordered buttons in a row under the card's head.
public struct TouchMenuAction: Identifiable, Equatable {
    public let id: String
    public let symbol: Symbol
    public let title: String

    public init(id: String, symbol: Symbol, title: String) {
        self.id = id
        self.symbol = symbol
        self.title = title
    }
}

/// A place's menu, opened by tapping its title: a glass card floating under the status bar, its corner large and continuous. Its head
/// is the cross that closes it, the place's name and a quiet line under it; then, where there are any, bordered buttons in a row; then
/// its groups of rows, set apart by space, never by rules, the current row filled. A whole row is its target; VoiceOver reads the current
/// one as selected.
public struct TouchMenuCard: View {
    let title: String
    let detail: String?
    let actions: [TouchMenuAction]
    let groups: [[TouchMenuItem]]
    let close: () -> Void
    let act: (String) -> Void
    let pick: (String) -> Void
    @Environment(\.look) private var look

    public init(
        title: String, detail: String?, actions: [TouchMenuAction] = [], groups: [[TouchMenuItem]], close: @escaping () -> Void,
        act: @escaping (String) -> Void, pick: @escaping (String) -> Void
    ) {
        self.title = title
        self.detail = detail
        self.actions = actions
        self.groups = groups
        self.close = close
        self.act = act
        self.pick = pick
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if !actions.isEmpty { actionRow }
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Spacer().frame(height: Look.Space.s) }
                ForEach(group) { item in row(item) }
            }
        }
        .padding(.top, Look.Space.s)
        .padding(.bottom, Look.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: TouchMenu.shape)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var head: some View {
        HStack(spacing: Look.Space.s) {
            Button(action: close) {
                Image(systemName: Symbol.close.rawValue)
                    .sailSymbol(.xl, weight: .medium)
                    .foregroundStyle(Color(look.text))
                    .frame(width: Look.Size.bar, height: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Close")
            .accessibilityLabel("Close")
            .accessibilityIdentifier("menu-card-close")
            VStack(alignment: .leading, spacing: 0) {
                Text(title).sailText(.labelStrong).foregroundStyle(Color(look.text)).lineLimit(1)
                if let detail {
                    Text(detail).sailText(.small).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Look.Space.s)
        .padding(.bottom, Look.Space.s)
    }

    private var actionRow: some View {
        HStack(spacing: Look.Space.s) {
            ForEach(actions) { action in
                Button { act(action.id) } label: {
                    HStack(spacing: Look.Space.s) {
                        Image(systemName: action.symbol.rawValue).sailSymbol(.m, weight: .medium)
                        Text(action.title).sailText(.labelStrong).lineLimit(1)
                    }
                    .foregroundStyle(Color(look.text))
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar)
                    .overlay(TouchMenu.row.strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
                    .contentShape(TouchMenu.row)
                }
                .buttonStyle(TouchCardPress())
                .accessibilityIdentifier("menu-card-action-" + action.id)
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.bottom, Look.Space.m)
    }

    private func row(_ item: TouchMenuItem) -> some View {
        Button { pick(item.id) } label: {
            HStack(spacing: Look.Space.m) {
                Image(systemName: item.symbol.rawValue)
                    .sailSymbol(.l, weight: .medium)
                    .symbolInk(item.symbol, Color(item.isCurrent ? look.text : look.textSecondary))
                    .frame(width: TouchCard.glyphBox)
                    .accessibilityHidden(true)
                Text(item.title)
                    .sailText(item.isCurrent ? .label.weighted(.semibold) : .label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let value = item.value {
                    Text(value).sailText(.label).monospacedDigit().foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                }
                if item.goes {
                    Image(systemName: Symbol.chevronTrailing.rawValue)
                        .sailSymbol(TouchCard.chevron, weight: .semibold)
                        .foregroundStyle(Color(look.textTertiary))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Look.Space.m)
            .frame(maxWidth: .infinity, minHeight: TouchMenu.rowHeight, alignment: .leading)
            .background(item.isCurrent ? Color(look.fillWellStrong) : Color.clear, in: TouchMenu.row)
            .contentShape(TouchMenu.row)
        }
        .buttonStyle(TouchCardPress())
        .padding(.horizontal, Look.Space.xs)
        .accessibilityLabel(item.value.map { "\(item.title), \($0)" } ?? item.title)
        .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
        .accessibilityIdentifier("menu-card-" + item.id)
    }
}

/// The card's measures: its corner, a row's and a button's shape inside it, a row's height.
enum TouchMenu {
    static let corner = Look.Corner.touchCard + Look.Space.xs
    static let rowCorner = Look.Corner.box + Look.Space.xs / 2
    static let rowHeight = 48.0
    /// How far the page under the card is washed back.
    static let wash = 0.6
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: corner, style: .continuous) }
    static var row: RoundedRectangle { RoundedRectangle(cornerRadius: rowCorner, style: .continuous) }
}

public extension View {
    /// Presents the card under the top bar over a scrim; tap outside or X closes; eases in, no motion under Reduce Motion.
    func touchMenuCard<Card: View>(isPresented: Binding<Bool>, @ViewBuilder card: @escaping () -> Card) -> some View {
        modifier(TouchMenuPresenter(isPresented: isPresented, card: card))
    }
}

/// Holds the card over everything, the page's bar too: a presentation over the full screen that keeps the page drawn under it (UIKit's
/// `overFullScreen`; SwiftUI's own cover takes the page away under it), with no ground and no slide of its own, put up and taken down at
/// once while the card and its wash ease in it. The page's look goes with it.
private struct TouchMenuPresenter<Card: View>: ViewModifier {
    @Binding var isPresented: Bool
    let card: () -> Card
    @State private var covered = false
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        content
            .background {
                OverScreen(shown: covered) {
                    TouchMenuStage(isPresented: $isPresented, covered: $covered, card: card).environment(\.look, look)
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
            .onChange(of: isPresented, initial: true) { _, shown in
                if shown, !covered { covered = true }
            }
    }
}

/// What `content` is presented over the full screen by, while `shown`: a hosting controller the page's own controller presents at once,
/// its ground clear, dismissed at once when no longer shown.
private struct OverScreen<Stage: View>: UIViewControllerRepresentable {
    let shown: Bool
    @ViewBuilder let content: () -> Stage

    func makeUIViewController(context _: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ holder: UIViewController, context _: Context) {
        let presented = holder.presentedViewController as? UIHostingController<Stage>
        if shown {
            if let presented {
                presented.rootView = content()
            } else if holder.view.window != nil {
                let stage = UIHostingController(rootView: content())
                stage.modalPresentationStyle = .overFullScreen
                stage.view.backgroundColor = .clear
                stage.view.isOpaque = false
                holder.present(stage, animated: false)
            }
        } else if presented != nil {
            holder.dismiss(animated: false)
        }
    }
}

private struct TouchMenuStage<Card: View>: View {
    @Binding var isPresented: Bool
    @Binding var covered: Bool
    let card: () -> Card
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.look) private var look

    var body: some View {
        ZStack(alignment: .top) {
            // The page under it washed back in its own ground, as the drawing has it, so the glass reads light on a light page.
            Color(look.surface).opacity(shown ? TouchMenu.wash : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { isPresented = false }
                .accessibilityHidden(true)
            if shown {
                card()
                    .padding(.horizontal, Look.Space.s)
                    .padding(.top, Look.Space.xs)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .onAppear {
            withAnimation(TouchMotion.step(reduced: reduced)) { shown = true }
        }
        .onChange(of: isPresented) { _, open in
            guard !open else { return }
            withAnimation(TouchMotion.step(reduced: reduced)) { shown = false } completion: { covered = false }
        }
    }
}
