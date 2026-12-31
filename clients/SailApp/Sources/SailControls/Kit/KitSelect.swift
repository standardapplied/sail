import SailLook
import SwiftUI

extension Kit {
    /// One of many (DESIGN-SYSTEM.md section 5, Menu, "Pop-up button"): a secondary M button saying the value chosen, or `placeholder`
    /// while none is, with a chevron; pressed, or ↓ or ↑ while it holds the keys, it opens the kit's menu under it, the value in force
    /// checked and highlighted. The menu's keys are the menu's. For 2 to 4 values that fit on a
    /// line, ``Segmented`` instead. A value's row says a word of its state after it (`detail`: a machine that is offline). VoiceOver hears a pop-up button named `name` with the value chosen.
    public struct Select<Value: Hashable>: View {
        let name: String
        let values: [(value: Value, title: String)]
        @Binding var chosen: Value?
        let placeholder: String
        let id: String?
        let detail: (Value) -> String?
        @State private var open = false

        public init(_ name: String, _ values: [(value: Value, title: String)], chosen: Binding<Value?>, placeholder: String = "", id: String? = nil, detail: @escaping (Value) -> String? = { _ in nil }) {
            self.name = name
            self.values = values
            _chosen = chosen
            self.placeholder = placeholder
            self.id = id
            self.detail = detail
        }

        public var body: some View {
            Kit.Button(Self.said(chosen, among: values) ?? placeholder, chevron: true) { open = true }
                .kitMenu(isPresented: $open, from: .popUp, items: Self.items(values, chosen: chosen, detail: detail)) { picked in
                    if let value = Self.value(picked, among: values) { chosen = value }
                }
                .onKeyPress(keys: [.downArrow, .upArrow]) { _ in
                    open = true
                    return .handled
                }
                .accessibilityLabel(name)
                .accessibilityValue(Self.said(chosen, among: values) ?? placeholder)
                .accessibilityIdentifier(id ?? "")
        }

        /// What the button says of `chosen`: its title among `values`; nil while none is chosen, or it is none of them.
        static func said(_ chosen: Value?, among values: [(value: Value, title: String)]) -> String? {
            values.first { $0.value == chosen }?.title
        }

        /// The menu's rows: a row a value, by its place among them, the one chosen checked.
        static func items(_ values: [(value: Value, title: String)], chosen: Value?, detail: (Value) -> String? = { _ in nil }) -> [MenuItem] {
            values.enumerated().map { place, value in .row(MenuChoice(String(place), value.title, detail: detail(value.value), checked: value.value == chosen)) }
        }

        /// The value of the row picked, by its place.
        static func value(_ picked: String, among values: [(value: Value, title: String)]) -> Value? {
            Int(picked).flatMap { values.indices.contains($0) ? values[$0].value : nil }
        }
    }
}
