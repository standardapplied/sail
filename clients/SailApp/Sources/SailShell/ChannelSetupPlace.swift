import Foundation
import Observation
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// A channel's setup in the Channels section: the kit's model of the channel shown, which holds what it reads only while its page
/// shows, where its rows and its offers lead, and the keys its page is given.
@Observable
@MainActor
package final class ChannelSetupPlace {
    /// The setup shown; nil while none is.
    package private(set) var model: ChannelSetupModel?
    /// How many times the page was given the keys.
    package private(set) var keysAsked = 0
    /// The keys were given to the page and it has not taken them: one still to appear takes them as it does.
    @ObservationIgnored private var keysWait = false

    /// What the person may do, as their sign-in says it.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    /// A row pressed: its own page in Settings.
    @ObservationIgnored package var onPlace: @MainActor (ConfigurePlace) -> Void = { _ in }
    /// New agent or Add a connector pressed: that page's form for a new one of the channel, by the channel's id.
    @ObservationIgnored package var onNew: @MainActor (ConfigurePage, String) -> Void = { _, _ in }
    /// Open Environment pressed, by the channel's id.
    @ObservationIgnored package var onEnvironment: @MainActor (String) -> Void = { _ in }
    /// Escape on the page: the keys given back to the side panel's list.
    @ObservationIgnored package var onLeave: @MainActor () -> Void = {}
    @ObservationIgnored private weak var store: SessionStore?

    package init() {}

    /// The setup of `channel` as `store` holds it shows; nil, none does, and what was held is let go.
    package func show(_ channel: String?, of store: SessionStore?) {
        guard channel != model?.channel || store !== self.store else { return }
        let left = model
        (model, self.store, keysWait) = (nil, store, false)
        left?.stop()
        guard let channel, let store else { return }
        let made = ChannelSetupModel(store: store, channel: channel, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, now: { [weak self] in self?.now() ?? Date() })
        made.onAgent = { [weak self] in self?.onPlace(ConfigurePlace(.agents, open: .row($0))) }
        made.onSkill = { [weak self] in self?.onPlace(ConfigurePlace(.skills, open: .row($0))) }
        made.onConnector = { [weak self] in self?.onPlace(ConfigurePlace(.connectors, open: .row($0))) }
        made.onNewAgent = { [weak self] in self?.onNew(.agents, $0) }
        made.onNewConnector = { [weak self] in self?.onNew(.connectors, $0) }
        made.onEnvironment = { [weak self] in self?.onEnvironment($0) }
        model = made
        made.start()
    }

    /// The store, or what the person may do, changed.
    package func heard() {
        model?.heard()
    }

    /// The page is given the keys, which it takes once: now, or as it appears where it does not show yet.
    func takeKeys() {
        keysWait = true
        keysAsked += 1
    }

    /// Whether the page was given keys it has not taken, which it now has.
    func takeAsked() -> Bool {
        defer { keysWait = false }
        return keysWait
    }
}

/// The page of the channel's setup as the Channels section hosts it, in the look the window is drawn in.
package struct ChannelSetupSurface: View {
    let shell: ShellModel
    let place: ChannelSetupPlace
    let mono: MonoFaces

    package init(shell: ShellModel, place: ChannelSetupPlace, mono: MonoFaces) {
        self.shell = shell
        self.place = place
        self.mono = mono
    }

    package var body: some View {
        ZStack {
            if let model = place.model { ChannelSetupView(model: model, place: place).id(model.channel) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(shell.look.surface))
        .environment(\.look, shell.look)
        .environment(\.mono, mono)
    }
}
