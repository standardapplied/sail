import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The choices of a new thread, in a row just above its composer: the channel it starts in and, once the channel's members are
/// read and it has agents, who answers. Each opens its short sheet. The row scrolls sideways where the chips do not fit (large
/// type), never wrapping, so the composer under it keeps its place; a chip that comes is added at the row's end, moving none before it.
struct NewThreadChips: View {
    /// The channel's name; nil until one is chosen.
    let channel: String?
    /// Who answers, where the agent chip shows; nil, it does not.
    let answers: Answers?
    let chooseChannel: () -> Void
    let chooseAgent: () -> Void

    /// The answer chip's facts: the agent's face and name, or that no agent answers.
    enum Answers: Equatable {
        case agent(Member)
        case nobody
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Look.Space.s) {
                NewThreadChip(label: NewThreadWords.channel, value: channel ?? NewThreadWords.pickChannel, action: chooseChannel) {
                    if channel != nil {
                        Text("#").sailText(.small.weighted(.medium)).accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("new-thread-channel")
                if let answers {
                    NewThreadChip(label: NewThreadWords.answers, value: answers.name, action: chooseAgent) {
                        if case let .agent(member) = answers { PeopleFaceView(face: member.face, side: Look.Size.tileS) }
                    }
                    .accessibilityIdentifier("new-thread-agent")
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // The row runs to the page's edges as it scrolls, its chips starting on the composer's margin.
        .contentMargins(.horizontal, Look.Space.l, for: .scrollContent)
        .padding(.horizontal, -Look.Space.l)
    }
}

extension NewThreadChips.Answers {
    var name: String {
        switch self {
        case let .agent(member): member.name
        case .nobody: NewThreadWords.noOne
        }
    }
}

extension Member {
    /// Its face as People and agents draws it.
    var face: PeopleRoster.Face {
        kind == .known(.companyAgent) ? .companyAgent(name) : .agent(name, harness: harness?.rawValue ?? id)
    }
}

/// One chip: what leads it, the choice in small medium words, and a chevron, in a capsule with a hairline edge, 32 tall to the eye
/// and 44 to the finger. VoiceOver reads what it chooses, then the choice: "Channel, app".
private struct NewThreadChip<Lead: View>: View {
    let label: String
    let value: String
    let action: () -> Void
    @ViewBuilder let lead: Lead
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.xs) {
                lead
                    .foregroundStyle(Color(look.textSecondary))
                Text(value)
                    .sailText(.small.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .sailSymbol(.xs, weight: .medium)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Look.Space.m)
            // Room above and below grows with large type, so the capsule never clips the agent's mark.
            .padding(.vertical, Look.Space.xs / 2)
            .frame(minHeight: Look.Size.controlRegular)
            .overlay(Capsule().stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}
