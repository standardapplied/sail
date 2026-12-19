import AppKit
import Foundation
import SailAccount
import SailAPI
import SailControls
import SailKitTestSupport
import SailShell
import SailTestPasskey

/// The app, driven: `--drive <script.json> --out <directory> [--steps <prefix,…>]`, the software
/// passkey in the platform's place, its credentials kept in `SAIL_DRIVE_PASSKEY` (beside the output
/// when unset) so a later launch signs in with them; `SAIL_DRIVE_PRIVATE` names the run's private
/// folder, where the drive makes the files its steps use; `SAIL_SIGNING=on` says the build is signed;
/// `SAIL_DRIVE_GOLDENS=on` answers every control-plane call from the server's goldens;
/// `SAIL_DRIVE_TIMING=report` says a missed wall-clock budget is said and not gated (a shared
/// runner's; ``Budgets``), every other budget gating as ever;
/// `SAIL_DRIVE_LOCAL=on` says it runs on a build Mac, not CI's runner; `--steps` runs the script's
/// opening and then only the chosen steps (``Script/plan(choosing:)``), whose numbers it writes to
/// `<out>/plan`, so `ci/drive` knows which step a run is in. Never shipped: it is its own
/// executable, bundled only for CI's drive runs.
LineBuffered.standardOutput()
ExitWatch.watchExceptions()
let arguments = CommandLine.arguments
func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

guard let scriptPath = value(after: "--drive"), let outPath = value(after: "--out") else {
    FileHandle.standardError.write(Data("usage: SailDrive --drive <script.json> --out <directory>\n".utf8))
    exit(2)
}
let out = URL(filePath: outPath)
let environment = ProcessInfo.processInfo.environment
var isFolder: ObjCBool = false
guard Driver.privateFolder.hasPrefix("/"), FileManager.default.fileExists(atPath: Driver.privateFolder, isDirectory: &isFolder), isFolder.boolValue else {
    FileHandle.standardError.write(Data("SAIL_DRIVE_PRIVATE names no folder: the drive makes its steps' files in the run's private folder, which ci/drive makes\n".utf8))
    exit(2)
}
let script: Script
do {
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    script = try JSONDecoder().decode(Script.self, from: Data(contentsOf: URL(filePath: scriptPath)))
} catch {
    FileHandle.standardError.write(Data("the drive script \(scriptPath) cannot be read: \(error)\n".utf8))
    exit(2)
}
let plan: [Int]
do throws(PlanRefused) {
    plan = try script.plan(choosing: value(after: "--steps").map { $0.split(separator: ",").map(String.init) })
} catch {
    FileHandle.standardError.write(Data("the drive script \(scriptPath) cannot run the steps asked: \(error.reason)\n".utf8))
    exit(2)
}
do {
    try plan.map { "\($0 + 1)\n" }.joined().write(to: out.appending(path: "plan"), atomically: true, encoding: .utf8)
} catch {
    FileHandle.standardError.write(Data("the drive cannot write its plan into \(out.path): \(error)\n".utf8))
    exit(2)
}
ExitMark.arm(at: out.appending(path: "exited"))
let passkey = SoftwarePasskey(
    file: environment["SAIL_DRIVE_PASSKEY"].map { URL(filePath: $0) } ?? out.deletingLastPathComponent().appending(path: "software-passkey.json")
)

let goldens = environment["SAIL_DRIVE_GOLDENS"] == "on"
let local = environment["SAIL_DRIVE_LOCAL"] == "on"
let signed = environment["SAIL_SIGNING"] == "on"
let gatesTiming = environment["SAIL_DRIVE_TIMING"] != "report"
/// An unsigned build cannot keep a sign-in in the data-protection keychain
/// (errSecMissingEntitlement), and a build Mac holds no signing identity; there a run on the
/// goldens, whose control plane is the goldens, keeps its sign-in in memory for the launch, so the
/// parts of the script after its sign-in run, and a later launch signs in again.
let vault: any TokenVault = local && goldens && !signed ? MemoryVault() : KeychainVault()
ShellApp.run(passkeys: { _ in passkey }, connect: { plane in
    goldens ? GoldenDesk.shared as any Transport : URLSessionTransport(base: plane.url)
}, longPoll: { plane in
    goldens ? GoldenDesk.shared as any Transport : URLSessionTransport.longPoll(base: plane.url)
}, vault: vault) { shell in
    SailList.stopsOnMisuse = true
    Hover.driven = { _ in nil }
    // A drive makes no sound and posts no notification: one would ask the system's leave over the window a step reads.
    shell.alerts.sound = nil
    shell.alerts.notices = nil
    MenuBalance.shared.start()
    let driver = Driver(shell: shell, passkey: passkey, signed: signed, local: local, gatesTiming: gatesTiming, script: script, plan: plan, out: out)
    Task { @MainActor in driver.start() }
}
