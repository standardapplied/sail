import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The channels section as the shell draws it alone: the Channels head and the person's channels, each a row that chooses it. What
/// a feature's ``PhoneScreens/channels(model:me:)`` replaces.
public struct BareChannels: View {
    let model: PhoneShellModel
    let me: Me
    @Environment(\.look) private var look

    public init(model: PhoneShellModel, me: Me) {
        self.model = model
        self.me = me
    }

    public var body: some View {
        head
        ForEach(me.channels) { channel in row(channel) }
    }

    private var head: some View {
        Text(ShellWords.channels.uppercased())
            .sailMono(.eyebrow)
            .foregroundStyle(Color(look.textTertiary))
            .padding(.horizontal, Look.Space.m)
            .padding(.top, Look.Space.l)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ channel: Channel) -> some View {
        let unread = channel.unread == true
        return SideRow(
            channel.name, isSelected: model.selection == .channel(channel.id), isUnread: unread, identifier: "side-channel-" + channel.name,
            action: { model.select(.channel(channel.id)) },
            leading: { RowSymbol(name: Symbol.hash.rawValue) },
            trailing: {
                if channel.needsYou == true {
                    Circle().fill(Color(look.accent)).frame(width: 8, height: 8).accessibilityLabel("Needs you")
                } else if unread {
                    Circle().fill(Color(look.text)).frame(width: 8, height: 8).accessibilityLabel("Unread")
                }
            }
        )
    }
}
