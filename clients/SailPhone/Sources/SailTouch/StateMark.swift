import SailDesign
import UIKit

/// The one state mark where a chat needs the person: the square in the accent with its soft ring
/// round it (`NeedsYouPaint`), the same wherever a session is listed. It keeps the ring's room, so
/// what stands beside it is never drawn over.
@MainActor
public final class NeedsYouMark: UIView {
    public let square = UIView(), ring = UIView()

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        let side = NeedsYouPaint.side + 2 * NeedsYouPaint.ring
        ring.backgroundColor = .ink(NeedsYouPaint.ring)
        ring.layer.cornerRadius = NeedsYouPaint.radius + NeedsYouPaint.ring
        square.backgroundColor = .ink(NeedsYouPaint.fill)
        square.layer.cornerRadius = NeedsYouPaint.radius
        addSubview(ring)
        addSubview(square)
        ring.fill(self)
        square.fill(self, inset: NeedsYouPaint.ring)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("NeedsYouMark is made in code")
    }
}
