import SailDesign
import SailTouch
import UIKit

/// The touch kit's sheet: every component in each state it has, from the real controls, in one
/// frame a look. What a reviewer compares with the design's contract.
@MainActor
final class KitSheet: UIViewController {
    private let type: TouchType

    init(type: TouchType) {
        self.type = type
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("KitSheet is made in code")
    }

    /// Every control under `view`: what a finger can land on.
    static func controls(in view: UIView) -> [UIControl] {
        view.subviews.flatMap { ($0 as? UIControl).map { [$0] } ?? controls(in: $0) }.filter { !($0 is UITextField) && !($0 is TouchLink) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        let busy = TouchButton("Connecting", .primary, type: type), off = TouchButton("Continue", .primary, type: type)
        busy.busy = true
        off.isEnabled = false
        let pressed = TouchButton("Pressed", .secondary, type: type)
        pressed.isHighlighted = true
        let field = TouchField(label: "Control plane", placeholder: "sail.example.com", secure: false, type: type)
        field.help = "The address your admin gave you."
        let refused = TouchField(label: "Control plane", placeholder: "sail.example.com", secure: false, type: type)
        refused.input.text = "sail.harbor.dev"
        refused.refusal = ["Can’t reach sail.harbor.dev.", "Check the address and your network, then try again."]
        var project = TouchRow.Content(name: "harbor")
        project.strong = true
        project.letter = "h"
        project.lead = .disclosure(open: true)
        var running = TouchRow.Content(name: "dock")
        running.nested = true
        running.opens = true
        var stopped = running
        stopped.name = "quay"
        stopped.end = RunState.stopped.said
        var shut = TouchRow.Content(name: "tide")
        shut.strong = true
        shut.letter = "t"
        shut.lead = .disclosure(open: false)
        var session = TouchRow.Content(name: "Add berth sizes")
        session.detail = "Claude Code · Chat"
        let list = TouchList(type: type)
        list.show([
            TouchList.Group(head: "sail.harbor.dev", rows: [project, running, stopped, shut].map { TouchRow($0, type: type) {} }),
            TouchList.Group(head: "Sessions", rows: [TouchRow(session, type: type)], words: ["Can’t reach the control plane. This list may be old."]),
        ])
        let marks = UIStackView(arrangedSubviews: [Mark(), Spinner(), Icon(.cloud, side: FieldSize.mark), TouchLink("Enroll with a Ticket", type: type) {}, Avatar("U", type: type) {}])
        marks.spacing = Look.Space.l
        marks.alignment = .center
        let buttons = UIStackView(arrangedSubviews: [TouchButton("Secondary", .secondary, type: type), pressed, TouchButton("Quiet", .quiet, type: type)])
        buttons.spacing = Look.Space.s
        buttons.distribution = .fillEqually
        let column = UIStackView(arrangedSubviews: [
            type.title("Workspaces", .pageTitle), type.words("Run Claude Code, Codex and your shells in workspaces that keep going.", .body) { $0.textSecondary }, marks.atLeading(),
            TouchButton("Sign In with Passkey", .primary, type: type), busy, off, buttons, TouchButton("Delete", .destructive, type: type), field, refused,
        ])
        column.axis = .vertical
        column.spacing = Look.Space.m
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        view.addSubview(list)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: safe.topAnchor), column.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Look.Space.l),
            column.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -Look.Space.l),
            list.topAnchor.constraint(equalTo: column.bottomAnchor, constant: Look.Space.s), list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor), list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}
