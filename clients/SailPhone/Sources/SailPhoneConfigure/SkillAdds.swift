import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What Configure offers to make a skill, and the page a skill's text opens.
enum SkillAdds {
    /// The kinds of skill the person may make: a company skill an admin's alone, one of their own anyone's who writes.
    static func scopes(_ standing: AgentsStanding) -> [SkillScope] {
        [SkillScope.company, .personal].filter { SkillMay($0, standing: standing).writes }
    }

    /// The page of `key`: someone else's version, or the skill's text in the editor over its page.
    @MainActor
    static func text(_ key: String, drafts: SkillDrafts, context: LiveScreens.Destinations.Context, standing: @escaping @MainActor () -> AgentsStanding) -> AnyView {
        if let id = SkillTextKey.theirsOf(key) { return AnyView(SkillTheirsScreen(notice: drafts.kept(id, session: context.session)?.form.notice)) }
        return AnyView(SkillTextPage(page: SkillPage(key: key), drafts: drafts, session: context.session, person: context.me.person.id, standing: standing))
    }
}

/// The bar's plus on Skills: a new skill of the one kind the person may make, or a menu of the two (the company's, their own).
struct SkillAddButton: View {
    let scopes: [SkillScope]
    @Environment(\.phoneShell) private var shell

    var body: some View {
        if scopes.count == 1, let only = scopes.first {
            Button { shell?.push(.configure(.newSkill(only))) } label: { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                .tip(SkillFormWords.newSkill)
                .accessibilityLabel(SkillFormWords.newSkill)
                .accessibilityIdentifier("skill-new")
        } else {
            Menu {
                ForEach(scopes, id: \.self) { scope in
                    Button(scope == .company ? SkillFormWords.companySkill : SkillFormWords.yourSkill) { shell?.push(.configure(.newSkill(scope))) }
                        .accessibilityIdentifier("skill-new-" + scope.rawValue)
                }
            } label: {
                LineIconView(icon: .plus, size: TouchIcon.barLine)
            }
            .tip(SkillFormWords.newSkill)
            .accessibilityLabel(SkillFormWords.newSkill)
            .accessibilityIdentifier("skill-new")
        }
    }
}

/// A skill's text page with its draft: the one its page keeps, or, opened before its page made one, one made once the skill is held.
/// It holds the skills while it shows, so the skill is read where its page did not read it first.
struct SkillTextPage: View {
    let page: SkillPage
    let drafts: SkillDrafts
    let session: PhoneSession
    let person: String
    let standing: @MainActor () -> AgentsStanding
    @State private var holds: ConfigureHolds
    @Environment(\.look) private var look

    init(page: SkillPage, drafts: SkillDrafts, session: PhoneSession, person: String, standing: @escaping @MainActor () -> AgentsStanding) {
        self.page = page
        self.drafts = drafts
        self.session = session
        self.person = person
        self.standing = standing
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations))
    }

    var body: some View {
        Watching(session, .skills) { _ in
            let draft = drafts.keptOrMade(page, session: session, standing: standing())
            Group {
                if let draft { SkillTextScreen(draft: draft, person: person) }
            }
            .configureLoader(reading: draft == nil, rows: 6, said: FoundationWords.reading(FoundationWords.skills))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(look.ground).ignoresSafeArea())
        }
        .onAppear { holds.appear() }
        .onDisappear { holds.disappear() }
    }
}
