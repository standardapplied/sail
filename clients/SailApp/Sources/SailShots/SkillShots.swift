import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SailShell
import SwiftUI

/// Configure ▸ Skills' writes as the shots draw them, through what the person would do: the list with its New skill; a skill's page
/// with Edit, Delete, its channels and its history, as an admin and as a member; a version opened from its history; the form for a
/// new skill as it opens, filled, refused by the server and with its save under way; the form that changes a skill, its long
/// Markdown raw and read; and the form after someone else changed the skill too, with the question a save then asks. The shots'
/// control plane answers each as its stage asks (``answer(_:)``).
@MainActor
enum SkillShots {
    /// Where a shot puts Skills.
    enum Stage: Sendable {
        case list, page, version, new, filled, refused, busy, edit, preview, changed
    }

    /// The stage of the scene being drawn, which the control plane answers by; nil for a scene that is not one of these.
    static var stage: Stage?
    /// Someone else has changed the skill since it was first read: the next read says so.
    static var theirs = false
    /// The skill whose page the shots open, the company's, attached by hand, with three versions; and the one whose form they open,
    /// its Markdown long.
    static let skill = "s4", long = "s2"

    static let checks = "# Deploy checks\n\nBefore a deploy to production:\n\n1. CI is green on `main`.\n2. The migration ran on staging.\n3. Someone is on call.\n"

    static let text = """
    # House style

    How Standard Applied writes, for anything a customer or a teammate reads.

    ## Words

    - Plain words. "Use", not "utilize"; "about", not "approximately".
    - Short sentences. One idea each.
    - Say what is true now, not what was planned.

    ## Shape

    1. Lead with the answer.
    2. Then the one reason that matters most.
    3. Then what to do next, if anything.

    ## Numbers and names

    Write a number with its unit: `12 ms`, `3 of 8 sandboxes`. Name a thing the
    way the product names it, every time: a *channel*, a *thread*, a *skill*.

    ## Before you send

    - Read it aloud once.
    - Cut the first sentence if the second says it better.
    - Check every link.

    ## Never

    - Exclamation marks.
    - "Simply", "just", "obviously".
    - A promise about a date nobody has agreed to.

    """

    static func skills(theirs: Bool) -> [String: Any] {
        var house: [String: Any] = [
            "id": long, "slug": "house-style", "name": "House style", "description": "How Standard Applied writes: plain words, short sentences.",
            "auto_attach": false, "version": 3, "updated_by": "p3", "updated_by_name": "Uday Chandra", "updated_at": ConfigureDesk.at(-86400), "content_md": text,
            "channels": [["id": "c1", "name": "sail"]],
        ]
        if theirs {
            house.merge([
                "version": 4, "updated_by": "p2", "updated_by_name": "Grace Hopper", "updated_at": ConfigureDesk.at(-30),
                "content_md": text.replacingOccurrences(of: "- Exclamation marks.\n", with: "- Exclamation marks.\n- Emoji.\n"),
            ]) { $1 }
        }
        return [
            "schema_version": 1,
            "skills": [
                [
                    "id": "s1", "slug": "release-notes", "name": "Release notes", "description": "Draft user-facing release notes from merged commits.",
                    "auto_attach": true, "version": 3, "updated_by": "p1", "updated_by_name": "Ada Lovelace", "updated_at": ConfigureDesk.at(-3600), "channels": [] as [Any],
                    "content_md": "# Release notes\n\nSummarize **user-visible** changes, newest first.\n\n- One line a change\n- Link the pull request\n",
                ],
                house,
                [
                    "id": skill, "slug": "deploy-checks", "name": "Deploy checks", "description": "What to verify before a deploy to production.",
                    "auto_attach": false, "version": 3, "updated_by": "p3", "updated_by_name": "Uday Chandra", "updated_at": ConfigureDesk.at(-86400), "content_md": checks,
                    "channels": [["id": "c2", "name": "infra"]],
                ],
            ],
        ]
    }

    static var versions: [String: Any] {
        let version = { (number: Int, by: String, name: String, at: Double, said: String) -> [String: Any] in
            [
                "skill_id": skill, "version": number, "name": "Deploy checks", "description": "What to verify before a deploy to production.",
                "content_md": said, "content_sha256": String(repeating: "0", count: 64), "created_by": by, "created_by_name": name, "created_at": ConfigureDesk.at(at),
            ]
        }
        let first = "# Deploy checks\n\nCI is green on `main`.\n"
        let second = "# Deploy checks\n\nBefore a deploy to production:\n\n1. CI is green on `main`.\n2. The migration ran on staging.\n"
        return [
            "schema_version": 1,
            "versions": [
                version(3, "p3", "Uday Chandra", -86400, checks), version(2, "p1", "Ada Lovelace", -6 * 86400, second), version(1, "p1", "Ada Lovelace", -30 * 86400, first),
            ],
        ]
    }

    /// The server's refusal of a new skill whose slug is taken.
    static var taken: [String: Any] { [
        "schema_version": 1,
        "error": [
            "code": "conflict", "message": "Skill slug 'onboarding-notes' already exists.",
            "field_errors": [["field": "slug", "message": "Skill slug 'onboarding-notes' already exists."]],
        ],
    ] }

    /// What the control plane answers `request` with while a skills shot is drawn; nil for a request the shots' own answers cover.
    /// A save whose shot shows it under way is never answered.
    static func answer(_ request: HTTPRequest) async -> HTTPResponse? {
        guard let stage else { return nil }
        let route = "\(request.method.rawValue) \(request.path.prefix { $0 != "?" })"
        let body: [String: Any], status: Int
        switch route {
        case "GET /v1/skills": (body, status) = (skills(theirs: theirs), 200)
        case "GET /v1/skills/\(skill)/versions": (body, status) = (versions, 200)
        case "POST /v1/skills":
            if stage == .busy { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in } }
            (body, status) = (taken, 409)
        default: return nil
        }
        return HTTPResponse(status: status, headers: ["seq": "1"], body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    /// A scene begins: the control plane answers by `stage`, and no one has changed the skill yet.
    static func begin(_ stage: Stage?) {
        (self.stage, theirs) = (stage, false)
    }

    /// What `stage` opens over Skills' list.
    static func opened(_ stage: Stage) -> ConfigureOpened? {
        switch stage {
        case .list: nil
        case .page, .version: .row(skill)
        case .new, .filled, .refused, .busy: .new
        case .edit, .preview, .changed: .edit(long)
        }
    }

    /// Skills put where `stage` says, through what the person would do.
    static func put(_ pages: ConfigurePages, at stage: Stage) async {
        let skills = pages.skills, editor = skills.editor
        switch stage {
        case .list, .new, .edit:
            break
        case .page:
            await until { skills.acts?.history.state == .listed }
        case .version:
            await until { skills.acts?.history.state == .listed }
            skills.open(version: 2)
        case .filled, .refused, .busy:
            editor.name = "Onboarding notes"
            editor.summary = "When someone new joins a channel and asks where things are"
            editor.text = "# Onboarding notes\n\nPoint a new teammate at what they need on day one.\n\n- The channel's Environment and how to start a sandbox\n- Who to ask for access\n- The three threads worth reading first\n"
            guard stage != .filled else { return }
            editor.submit()
            await until { stage == .busy ? editor.busy : !editor.busy }
        case .preview:
            editor.chosen = .preview
        case .changed:
            editor.text = text.replacingOccurrences(of: "- Exclamation marks.\n", with: "- Exclamation marks, ever.\n")
            theirs = true
            pages.readAgain()
            await until { editor.form?.notice != nil }
        }
    }

    /// Waits, a turn at a time, until `holds`, and no longer than twice the floor the store keeps between two reads of a list: a
    /// read asked again waits that floor out.
    static func until(_ holds: () -> Bool) async {
        let end = ContinuousClock.now + SessionStore.agentsFloor * 2
        while !holds(), ContinuousClock.now < end {
            await Task.yield()
        }
    }

    /// The pages whose Markdown the offscreen renderer cannot draw as the app does (it draws no AppKit view: neither the blocks an
    /// agent's words are drawn in nor the text view), drawn as a window draws them, the page alone with no shell round it: a skill's
    /// page, and its form raw and read.
    static func windowed(into folder: URL) async throws {
        for (name, stage) in [("skill", Stage.page), ("edit", .edit), ("edit-preview", .preview)] {
            for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
                let scene = Shots.Scene(name: name, destination: .configure, signedIn: true, admin: true, page: .skills, open: opened(stage), skill: stage)
                let (shell, _, _, configure, pages) = await Shots.models(scene, look: look)
                pages.labels = Shots.labels
                let page = ConfigurePageView(configure: configure, shell: shell, pages: pages)
                    .environment(\.look, look)
                    .environment(\.mono, Shots.mono)
                    .frame(width: Shots.size.width - Look.Size.bar * 6, height: Shots.size.height)
                try Shots.hosted(page, look: look, to: folder.appending(path: "skills-\(name)-window-\(lookName).png"))
            }
        }
    }

    /// The question a save asks once someone else changed the skill too, as the window's sheet draws it, in both looks, beside the
    /// form's own shot.
    static func asks(into folder: URL) throws {
        let ask = ConfigureAsk(title: SkillFormWords.replaceAsk("Grace Hopper"), body: SkillFormWords.replaceNote, confirm: SkillFormWords.replace, weight: .discards)
        let fonts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fonts").standardized
        for (name, look) in [("light", Look.light), ("dark", Look.dark)] {
            let sheet = Sheet(title: ask.title, body: ask.body, confirm: ask.confirm, cancel: ask.cancel, kind: .destructive, look: look, titleFont: try TitleFont(directory: fonts))
            guard let content = sheet.window.contentView else { continue }
            sheet.window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
            content.layoutSubtreeIfNeeded()
            let scale = 2.0
            guard let image = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(Double(content.bounds.width) * scale), pixelsHigh: Int(Double(content.bounds.height) * scale), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { throw CocoaError(.fileWriteUnknown) }
            image.size = content.bounds.size
            content.cacheDisplay(in: content.bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            let url = folder.appending(path: "skills-replace-ask-\(name).png")
            try png.write(to: url)
            print(url.path)
        }
    }
}
