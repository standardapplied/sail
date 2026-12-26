import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// One skill's page, pushed from Skills (``SkillPageModel``), read-only: its name in the title's serif and what it is for, Every
/// channel takes it where it attaches by itself, what it says to an agent as it is written (its Markdown, in the code face, in a
/// well), and at the foot its version, when it last changed and who changed it, where the server names them. It holds the company's
/// skills and the person's own while it shows, so an edit on the server reaches it; one deleted says so.
struct SkillScreen: View {
    let session: PhoneSession
    let skill: String
    @State private var holds: ConfigureHolds
    @Environment(\.look) private var look

    init(session: PhoneSession, skill: String) {
        self.session = session
        self.skill = skill
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations))
    }

    var body: some View {
        Watching(session, .skills) { store in
            content(SkillPageModel(skill, read: store.foundations.skills, personal: store.foundations.personalSkills, now: Date()))
        }
        .background(Color(look.surface).ignoresSafeArea())
        .barTitle(ConfigurePlace.skill(skill).title)
        .onAppear { holds.appear() }
        .onDisappear { holds.disappear() }
        .accessibilityIdentifier("configure-skill")
    }

    @ViewBuilder private func content(_ page: SkillPageModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch page.state {
                case .reading: ConfigureLoader(rows: 3, said: FoundationWords.reading(FoundationWords.skills))
                case let .failed(words, again):
                    ConfigureLack(title: FoundationWords.unread(FoundationWords.skills), words: words, retry: again ? { session.store.readFoundationsAgain() } : nil)
                case .gone: ConfigureLack(title: SkillWords.gone, words: SkillWords.goneSaid)
                case .shown: shown(page)
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
    }

    @ViewBuilder private func shown(_ page: SkillPageModel) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(page.name).sailTitle(.heading).foregroundStyle(Color(look.text)).fixedSize(horizontal: false, vertical: true)
            if let description = page.description {
                Text(description).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            if page.auto {
                Text(FoundationWords.everyChannel).sailText(.small).foregroundStyle(Color(look.textTertiary)).padding(.top, Look.Space.xs)
            }
        }
        .padding(.horizontal, ConfigureMeasure.inset)
        .padding(.top, Look.Space.l)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        if let content = page.content {
            Text(content)
                .sailMono(.code)
                .foregroundStyle(Color(look.text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Look.Space.m)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
                .padding(.horizontal, Look.Space.l)
                .padding(.top, Look.Space.l)
                .accessibilityIdentifier("configure-skill-content")
        }
        if let version = page.version {
            Text(version)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, ConfigureMeasure.inset)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Look.Space.m)
                .accessibilityIdentifier("configure-skill-version")
        }
    }
}

/// What a skill's page says where the skill is gone.
enum SkillWords {
    static let gone = "This skill is gone"
    static let goneSaid = "It was deleted on the server."
}
