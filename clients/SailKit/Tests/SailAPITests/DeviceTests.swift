import Foundation
import SailAPI
import Testing

/// The words that name the device, said in one place: a Mac's as they always were, an iPhone's and
/// an iPad's their own, Face ID or Touch ID as the device unlocks; and each screen that names the
/// device says it in the words of the device it is shown on.
@Suite struct DeviceTests {
    @Test(arguments: [
        (Device.mac, ["Mac", "this Mac", "This Mac", "Touch ID", "macOS", "System Settings"]),
        (.iPhone(.faceID), ["iPhone", "this iPhone", "This iPhone", "Face ID", "iOS", "Settings"]),
        (.iPhone(.touchID), ["iPhone", "this iPhone", "This iPhone", "Touch ID", "iOS", "Settings"]),
        (.iPad(.faceID), ["iPad", "this iPad", "This iPad", "Face ID", "iPadOS", "Settings"]),
        (.iPad(.touchID), ["iPad", "this iPad", "This iPad", "Touch ID", "iPadOS", "Settings"]),
    ])
    func eachDeviceSaysItsOwnWords(_ device: Device, _ words: [String]) {
        #expect([device.name, device.this, device.thisAtStart, device.unlock, device.system, device.settings] == words)
    }

    /// A person's other client is of a kind no one knows: a Mac says it as it always did, while an
    /// iPhone or an iPad, whose person most likely works on a Mac too, says "device", and only a
    /// Mac has other windows of its own.
    @Test(arguments: [
        (Device.mac, ["another Mac", "in another window or on another Mac", "your other window or Mac"]),
        (.iPhone(.faceID), ["another device", "on another device", "your other device"]),
        (.iPad(.touchID), ["another device", "on another device", "your other device"]),
    ])
    func theirOtherClientIsSaidWithoutGuessingItsKind(_ device: Device, _ words: [String]) {
        #expect([device.another, device.elsewhere, device.yourOther] == words)
    }

    /// Only a Mac runs shells of its own (its terminal host); an iPhone and an iPad reach the runner's.
    @Test func onlyAMacHasShellsOfItsOwn() {
        #expect(Device.mac.hasLocalShells && !Device.iPhone(.faceID).hasLocalShells && !Device.iPad(.touchID).hasLocalShells)
    }

    /// Only a Mac's welcome speaks of closing the lid; an iPhone's and an iPad's say the workspaces
    /// keep going and no more.
    @Test func onlyAMacsWelcomeClosesTheLid() {
        let rest = "Start with your team's control plane."
        #expect(Welcome(plane: nil, person: nil, on: .mac).lede == "Run Claude Code, Codex and your shells in workspaces that keep going when you close the lid. \(rest)")
        #expect(Welcome(plane: nil, person: nil, on: .iPhone(.faceID)).lede == "Run Claude Code, Codex and your shells in workspaces that keep going. \(rest)")
        #expect(Welcome(plane: nil, person: nil, on: .iPad(.touchID)).lede == "Run Claude Code, Codex and your shells in workspaces that keep going. \(rest)")
    }

    /// Only a Mac, which has shells of its own, says anything under the address: its way to this Mac's terminals.
    @Test func theAddressHasAQuietLineOnAMacAlone() {
        #expect(Welcome(plane: nil, person: nil, on: .mac).other == Welcome.Other(before: "No control plane yet?", link: Welcome.terminalsLink, after: "for shells on this Mac."))
        #expect(Welcome(plane: nil, person: nil, on: .iPhone(.faceID)).other == nil)
        #expect(Welcome(plane: nil, person: nil, on: .iPad(.touchID)).other == nil)
        #expect(Welcome.signInLink == "Sign in with passkey" && Welcome.enrollLink == "Enroll with a ticket")
    }

    @Test func enrollingAndSigningInNameTheDeviceAndHowItUnlocks() throws {
        let plane = try ControlPlane(address: example)
        var enroll = Welcome(plane: plane, person: nil, on: .iPhone(.faceID))
        #expect(enroll.title == "Enroll this iPhone")
        enroll.began(.creating)
        #expect(enroll.note == Welcome.Note(created: false, words: "Confirm with Face ID to create your passkey."))
        var back = Welcome(plane: plane, person: RememberedSignIn(handle: "mara", name: "Mara Quill"), on: .iPad(.touchID))
        #expect(back.other == Welcome.Other(before: "New on this iPad?", link: "Enroll with a ticket", after: nil))
        back.began(.signingIn)
        #expect(back.note == Welcome.Note(created: false, words: "Confirm with Touch ID."))
        #expect(Account.passkeyLabel(on: .iPhone(.faceID)) == "Sail for iPhone" && Account.passkeyLabel(on: .mac) == "Sail for Mac")
    }

    @Test func aRefusalIsSaidInTheWordsOfTheDeviceItIsShownOn() throws {
        let plane = try ControlPlane(address: example)
        let cannot = AccountRefusal(.cannotCreate, at: plane)
        #expect(cannot.lines(on: .iPhone(.faceID)) == ["This iPhone cannot make passkeys right now.", "Turn on iCloud Keychain in Settings."])
        #expect(cannot.lines(on: .mac) == ["This Mac cannot make passkeys right now.", "Turn on iCloud Keychain in System Settings."])
        #expect(AccountRefusal(.associationNotConfirmed, at: plane).sentence(on: .iPad(.faceID)) == "iPadOS could not confirm that Sail may use passkeys for sail.standardapplied.com.")
        #expect(AccountRefusal(.authenticatorFailed, at: plane).sentence(on: .iPhone(.touchID)) == "iOS did not finish the passkey request.")
        #expect(AccountRefusal(.alreadyHeld, at: plane).sentence(on: .iPad(.touchID)) == "This iPad already holds your passkey for \(example).")
        #expect(AccountRefusal(.unreachable, at: plane).remedy(on: .iPhone(.faceID)) == "Check that this iPhone is on its network and the address is right.")
        #expect(AccountPage.unreachable(at: "sail.example.com", on: .iPad(.faceID)) == ["Sail cannot reach sail.example.com.", "Check that this iPad is on its network."])
    }
}
