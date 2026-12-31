import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// The Account page as the card's main surface hosts it, in the look the window is drawn in.
package struct AccountSurface: View {
    let shell: ShellModel
    let account: AccountModel
    let alerts: TerminalAlerts
    let mono: MonoFaces

    package init(shell: ShellModel, account: AccountModel, alerts: TerminalAlerts, mono: MonoFaces) {
        self.shell = shell
        self.account = account
        self.alerts = alerts
        self.mono = mono
    }

    package var body: some View {
        AccountPageView(shell: shell, account: account, alerts: alerts)
            .environment(\.look, shell.look)
            .environment(\.mono, mono)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ShellIDs.accountPage)
    }
}

/// The Account page, the page kit's: its head with Sign out at its end, who is signed in, then the control plane, the passkeys,
/// the keys, and this Mac's settings (its theme, and what a terminal that wants the person does), each a section drawn from ``AccountModel``. No button here is primary; each Remove is the
/// destructive one and asks first in its sheet. Signed out it is the bare surface.
struct AccountPageView: View {
    let shell: ShellModel
    let account: AccountModel
    let alerts: TerminalAlerts
    @Environment(\.look) private var look

    var body: some View {
        if account.standing != nil {
            PageFrame(AccountWords.account) {
                Kit.Button(UserMenuContent.Item.signOut.rawValue, icon: .line(.out)) { account.signOut() }
                    .disabled(account.flowActing)
                    .accessibilityIdentifier(ShellIDs.accountSignOut)
            } content: {
                VStack(alignment: .leading, spacing: Look.Space.s) {
                    PagePerson(account.content.name, detail: account.email)
                    if !account.signOutLines.isEmpty {
                        Kit.InlineError(account.signOutLines.joined(separator: " "))
                    }
                }
                PlaneSection(account: account)
                PasskeysSection(account: account)
                KeysSection(account: account)
                ThisMacSection(shell: shell, account: account, alerts: alerts)
            }
        } else {
            Color(look.surface)
        }
    }
}

/// The control plane: its address and how long the session has left (its end on the tooltip, in the ink under three days, with
/// Sign in again); under it, why it cannot be reached or why Sign in again was refused, in a banner, with Try again where asking
/// again may mend it.
private struct PlaneSection: View {
    let account: AccountModel

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            PageSection(AccountPage.controlPlane) {
                let ending = account.ending
                PageRow(account.place, detail: ending?.said, glyph: .line(.cloud), address: true, warns: ending?.soon == true, detailTip: ending?.until) {
                    if account.offersSignInAgain {
                        Kit.Button(Said.signInAgain, size: .small) { account.signInAgainNow() }
                            .disabled(account.flowActing)
                            .accessibilityIdentifier(ShellIDs.accountSignInAgain)
                    }
                }
                .accessibilityIdentifier(ShellIDs.accountPlane)
            }
            let lines = account.planeLines
            if let first = lines.first {
                let rest = lines.dropFirst().joined(separator: " ")
                Kit.Banner(.error, title: first, sentence: rest.isEmpty ? nil : rest) {
                    if let again = account.tryAgain {
                        Kit.Button(again, size: .small, busy: account.trying) { account.askAgain() }
                            .disabled(account.busy)
                            .accessibilityIdentifier(ShellIDs.accountTryAgain)
                    }
                }
                .accessibilityIdentifier(ShellIDs.accountBanner)
            }
        }
    }
}

/// The person's passkeys, each with Remove.
private struct PasskeysSection: View {
    let account: AccountModel

    var body: some View {
        GroupSection(
            title: AccountPage.passkeysHead, rows: account.passkeyList, count: account.passkeyCount, waiting: account.passkeys.waiting,
            dimmed: account.passkeys.dimmed, failure: account.passkeys.failure, note: nil, glyph: .line(.fingerprint), account: account
        )
    }
}

/// The harnesses' keys, each with Add key or Replace, and Remove; what storing a key said under them.
private struct KeysSection: View {
    let account: AccountModel

    var body: some View {
        GroupSection(
            title: AccountPage.keysHead, rows: account.keyList, count: account.keyCount, waiting: account.keys.waiting, dimmed: account.keys.dimmed,
            failure: account.keys.failure, note: account.storedLine, glyph: .symbol(.agent), account: account
        )
    }
}

/// A group of the server's rows: its head and count, its rows a hairline apart, a skeleton of its rows until its first answer, its
/// rows dimmed and the failure said under them while its call fails. A row holding the keys removes by ⌘⌫ as its Remove does.
private struct GroupSection: View {
    let title: String
    let rows: [AccountModel.Row]
    let count: Int?
    let waiting: Bool
    let dimmed: Bool
    let failure: [String]?
    let note: String?
    let glyph: KitIcon
    let account: AccountModel
    /// The skeleton of its first read showed, so the rows that take its place fade in.
    @State private var arrived = false

    /// Its rows being read: two of them, each with its icon.
    static let reading = Array(repeating: SkeletonRow.page(glyph: true), count: 2)

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            PageSection(title, count: count, note: note, dimmed: dimmed) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Hairline(.across) }
                    AccountRow(row: row, glyph: glyph, account: account).transition(Kit.arrival(arrived))
                }
                if waiting {
                    Kit.Loader(Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, identifier: ShellIDs.accountLoader(title)) { arrived = true }
                        .onDisappear { DispatchQueue.main.async { arrived = false } }
                }
            }
            if let failure {
                Kit.InlineError(failure.joined(separator: " "))
            }
        }
    }
}

/// A row of the Passkeys or the Keys: its words, what it offers at its end, and its refusal under it.
private struct AccountRow: View {
    let row: AccountModel.Row
    let glyph: KitIcon
    let account: AccountModel

    var body: some View {
        PageRow(row.title, detail: row.detail, failed: row.refused.map { FieldProblem($0.joined(separator: " ")) }, glyph: glyph) {
            HStack(spacing: Look.Space.s) {
                if let store = row.store {
                    Kit.Button(store, size: .small, icon: store == AccountWords.addKey ? .symbol(.plus) : nil) { account.store(row.id) }
                        .accessibilityLabel("\(store), \(row.title)")
                        .accessibilityIdentifier(ShellIDs.accountStore(row.id))
                }
                if row.removes {
                    Kit.Button(AccountWords.remove, kind: .destructive, size: .small, busy: row.removing) { account.remove(row.id) }
                        .disabled(row.removing)
                        .accessibilityLabel("\(AccountWords.remove), \(row.title)")
                        .accessibilityIdentifier(ShellIDs.accountRemove(row.id))
                }
            }
        }
        .onKey(Keys.chord(.delete)) { row.removes && account.remove(row.id) }
        .accessibilityIdentifier(ShellIDs.accountRow(row.id))
    }
}

/// This Mac's settings: its theme, the kit's segmented control (← and → choose, as in the account's menu); then what a terminal that
/// wants the person does, a sound and a notification, each on or off in the same control.
private struct ThisMacSection: View {
    let shell: ShellModel
    let account: AccountModel
    @Bindable var alerts: TerminalAlerts

    var body: some View {
        PageSection(AccountWords.thisMac) {
            PageRow(AccountWords.theme) {
                Kit.Segmented(AccountWords.theme, Appearance.allCases.map { ($0, $0.said) }, chosen: Binding(get: { shell.theme }, set: { account.chooseTheme($0) }))
                    .accessibilityIdentifier(ShellIDs.accountTheme)
            }
            Hairline(.across)
            PageRow(AccountWords.terminalSound) {
                Kit.Segmented(AccountWords.terminalSound, AccountWords.onOrOff, chosen: $alerts.sounds).accessibilityIdentifier(ShellIDs.accountTerminalSound)
            }
            Hairline(.across)
            PageRow(AccountWords.terminalNotices) {
                Kit.Segmented(AccountWords.terminalNotices, AccountWords.onOrOff, chosen: $alerts.notifies).accessibilityIdentifier(ShellIDs.accountTerminalNotices)
            }
        }
    }
}
