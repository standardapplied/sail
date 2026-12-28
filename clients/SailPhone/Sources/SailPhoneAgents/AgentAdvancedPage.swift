import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// An agent's Advanced, a page of its edit page: what one run may spend, where each run writes, what runs it, its model, a check run
/// before each run, and whether it says nothing when there is nothing to report. `cloak_mode` is not offered: WIRE says only how it is
/// inherited, nothing a person can act on.
struct AgentAdvancedPage: View {
    let editor: AgentEditor
    @Binding var sheet: AgentEditSheet?
    @Environment(\.look) private var look

    var body: some View {
        let values = editor.values
        let form = editor.form
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    AgentRow(AgentFormWords.runBudget, value: values.budgetCents.map { AgentWords.money($0) }) { sheet = .field(.budget) }
                        .accessibilityIdentifier("agent-run-budget")
                    AgentRow(AgentFormWords.runsIn, value: AgentFormWords.threadMode(values.threadMode)) { sheet = .pick(.runsIn) }
                        .accessibilityIdentifier("agent-runs-in")
                }
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    AgentRow(AgentFormWords.engine, value: engine(values)) { sheet = .pick(.engine) }
                        .accessibilityIdentifier("agent-engine")
                    AgentRow(AgentFormWords.model, value: values.model.isEmpty ? nil : values.model) { sheet = .field(.model) }
                        .accessibilityIdentifier("agent-model")
                }
                .padding(.top, TouchCard.apart)
                TouchCardGroup(ruleInset: TouchCard.lead) {
                    Button { sheet = .field(.precheck) } label: { precheck(values) }
                        .buttonStyle(TouchCardPress())
                        .accessibilityIdentifier("agent-precheck")
                    AgentSwitchRow(title: AgentFormWords.silent, on: Binding(get: { editor.values.silentOnNoop }, set: { editor.values.silentOnNoop = $0 }))
                        .accessibilityIdentifier("agent-silent")
                }
                .padding(.top, TouchCard.apart)
                AgentRefusals([.budget, .threadMode, .runtime, .agent, .model, .precheck, .silent].compactMap { form?.refusals[$0] })
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
        }
        .allowsHitTesting(form?.saving != true)
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(AgentFormWords.advanced)
        .accessibilityIdentifier("agent-advanced-page")
    }

    private func engine(_ values: AgentValues) -> String {
        guard values.runtime != .known(.helios) else { return AgentFormWords.runtime(.helios, harness: nil) }
        let named = values.agent.flatMap { agent in editor.harnesses.first { $0.id == agent }?.name } ?? values.agent
        return AgentFormWords.runtime(.harness, harness: named)
    }

    /// The check, in the code face under its title where one is set, what it does said where none is.
    private func precheck(_ values: AgentValues) -> some View {
        HStack(spacing: TouchCard.gap) {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                Text(AgentFormWords.precheck).sailText(.body).foregroundStyle(Color(look.text))
                if values.precheck.isEmpty {
                    Text(AgentFormWords.precheckSaid).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(values.precheck).sailMono(.code).foregroundStyle(Color(look.textSecondary)).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: Symbol.chevronTrailing.rawValue)
                .sailSymbol(TouchCard.chevron, weight: .semibold)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: TouchCard.row, alignment: .leading)
        .contentShape(Rectangle())
    }
}
