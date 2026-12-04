import SailDesign
import UIKit

/// The one state mark where a chat needs the person: the square in the accent with its soft ring
/// round it (`StateMarkPaint.needsYou`), the same wherever a session is listed. It keeps the ring's room, so
/// what stands beside it is never drawn over.
@MainActor
public final class NeedsYouMark: UIView {
    public let square = UIView(), ring = UIView()

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        let side = StateMarkPaint.side + 2 * StateMarkPaint.ringReach
        ring.backgroundColor = .ink { $0.textSelection }
        ring.layer.cornerRadius = StateMarkPaint.radius + StateMarkPaint.ringReach
        square.backgroundColor = .ink { Tint($0.accent) }
        square.layer.cornerRadius = StateMarkPaint.radius
        addSubview(ring)
        addSubview(square)
        ring.fill(self)
        square.fill(self, inset: StateMarkPaint.ringReach)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("NeedsYouMark is made in code")
    }
}
