import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A Cloud terminal's row: what runs in it as the design's mark, its title, the folder it is in or what it runs, how long since it
/// was opened or asked something, and, where it asks something of the person, one line saying so: the one strong mark in the flare
/// for what needs them, the danger's for a failure, quiet ones for done and a bell.
struct TerminalRow: View {
    let row: CloudTerminalsModel.Row
    var isChosen = false
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(alignment: .top, spacing: Look.Space.m) {
            LineIconView(icon: row.program.icon, size: 22)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                // At an accessibility size the age goes under the title, which may then take two lines, so neither is cut to nothing.
                let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Look.Space.s))
                layout {
                    Text(row.title)
                        .sailText(.label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
                    if !dynamicType.isAccessibilitySize { Spacer(minLength: Look.Space.s) }
                    Text(Ago.short(Date.now.timeIntervalSince(row.wants?.at ?? row.createdAt)))
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                        .monospacedDigit()
                }
                if let detail = row.detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(dynamicType.isAccessibilitySize ? 3 : 1)
                }
                if let wants = row.wants { AttentionLine(wants: wants).padding(.top, 2) }
            }
        }
        .padding(.vertical, Look.Space.s)
        .frame(minHeight: Look.Size.bar, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityIdentifier("terminal-row-" + row.session)
    }

    private var label: String {
        [row.title, row.program.said, row.detail, row.wants?.said].compactMap(\.self).joined(separator: ", ")
    }
}

/// What a terminal asks of the person, in a line.
struct AttentionLine: View {
    let wants: CloudTerminalsModel.Wants
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.xs + 2) {
            mark
            Text(wants.said)
                .sailText(.small.weighted(wants.mark == .needsYou ? .semibold : .regular))
                .foregroundStyle(ink)
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch wants.mark {
        case .needsYou:
            Circle().fill(Color(look.accent)).frame(width: 8, height: 8)
        case .failed:
            LineIconView(icon: .error, size: 14).foregroundStyle(Color(look.error))
        case .done:
            LineIconView(icon: .check, size: 14).foregroundStyle(Color(look.textTertiary))
        case .bell:
            Image(systemName: "bell").font(.system(size: 12, weight: .regular)).foregroundStyle(Color(look.textTertiary)).accessibilityHidden(true)
        }
    }

    private var ink: Color {
        switch wants.mark {
        case .needsYou: Color(look.text)
        case .failed: Color(look.error)
        case .done, .bell: Color(look.textSecondary)
        }
    }
}

/// A computer's head: its channel, small, over its thread's title.
struct ComputerHead: View {
    let group: CloudTerminalsModel.Group
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let channel = group.channelSaid {
                Text(channel.uppercased())
                    .sailMono(.eyebrow)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(1)
            }
            Text(group.title)
                .sailText(.labelStrong)
                .foregroundStyle(Color(look.text))
                .lineLimit(dynamicType.isAccessibilitySize ? 3 : 1)
        }
        .textCase(nil)
        .padding(.vertical, Look.Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(group.said)
        .accessibilityAddTraits(.isHeader)
    }
}
