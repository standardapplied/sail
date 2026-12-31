import SailControls
import SailAPI
import SailLook
import SwiftUI

/// S3.7: the field in each state and size, and the band's search line.
struct FieldPage: View {
    @State private var empty = ""
    @State private var infra = "infra"
    @State private var wrong = "Design Review"
    @State private var server = "sail.standardapplied.com"

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Stage {
                HStack(alignment: .top, spacing: Look.Space.xxl) {
                    field("Live · rest") { Kit.TextField("Channel name", text: $empty, placeholder: "design-review", helper: "Lowercase, no spaces") }
                    field("Hover · line-3", shows: KitShows(hovered: true)) { Kit.TextField("Channel name", text: $empty, placeholder: "design-review", helper: "Lowercase, no spaces") }
                    field("Focus · ink edge + 20% halo", shows: KitShows(focused: true)) { Kit.TextField("Channel name", text: $infra, helper: "Lowercase, no spaces") }
                    field("Error · remedy under it") { Kit.TextField("Channel name", text: $wrong, error: FieldProblem("Names are lowercase with no spaces", remedy: "Try design-review")) }
                }
                HStack(alignment: .top, spacing: Look.Space.xxl) {
                    field("Disabled · label stays readable") { Kit.TextField("Channel name", text: .constant("sail"), helper: "Only an admin can rename it").disabled(true) }
                    field("Read-only · well ground") { Kit.TextField("Server", text: $server, helper: "Change it from the account menu", readOnly: true) }
                }
                .padding(.top, Look.Space.l)
                HStack(alignment: .top, spacing: Look.Space.xxl) {
                    field("Row 20 / 6", width: 180) { Kit.TextField(text: .constant("Row rename 20"), size: .row) }
                    field("S 28 / 8 · leading icon", width: 180) { Kit.TextField(text: $empty, placeholder: "Filter", size: .small, icon: .symbol(.lens)) }
                    field("M 32 / 10", width: 180) { Kit.TextField(text: $empty, placeholder: "M 32 / 10") }
                    field("L 36 / 10", width: 180) { Kit.TextField(text: $empty, placeholder: "L 36 / 10", size: .large) }
                }
                .padding(.top, Look.Space.xl)
            }
            Stage(.chrome) {
                HStack(alignment: .top, spacing: Look.Space.xxl) {
                    Specimen("Live · rest (hover: selected fill)") { Kit.SearchField("Search Standard Applied") {}.frame(width: Look.readableWidth) }
                    Specimen("Hover", shows: KitShows(hovered: true)) { Kit.SearchField("Search Standard Applied") {}.frame(width: 300) }
                }
            }
        }
    }

    private func field(_ caption: String, shows: KitShows = KitShows(), width: Double = 240, @ViewBuilder _ content: () -> some View) -> some View {
        Specimen(caption, shows: shows) { content().frame(width: width) }
    }
}
