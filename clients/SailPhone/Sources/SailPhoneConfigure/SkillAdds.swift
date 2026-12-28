import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What Configure offers to make a skill, and the page a skill's text opens.
enum SkillAdds {
    /// The kinds of skill the person may make: a company skill an admin's alone, one of their own anyone's who writes.
    static func scopes(_ standing: AgentsStanding) -> [SkillScope] {
        [SkillScope.company, .personal].filter { SkillMay($0, standing: standing).writes }
    }

    /// The page of `key`: someone else's version, or the skill's text in the editor over its page; nothing where no page holds it.
    @MainActor
    static func text(_ key: String, drafts: SkillDrafts, person: String) -> AnyView {
        if let id = SkillTextKey.theirsOf(key) { return AnyView(SkillTheirsScreen(notice: drafts.kept(id)?.form.notice)) }
        guard let draft = drafts.kept(key) else { return AnyView(EmptyView()) }
        return AnyView(SkillTextScreen(draft: draft, person: person))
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
