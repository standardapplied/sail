import SwiftUI

private struct Depth: ViewModifier {
    let depth: Look.Shadow
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        depth.layers(look).reduce(AnyView(content)) { shaded, layer in
            let blur = layer.blur / 2
            return AnyView(shaded.shadow(color: Color(layer.color), radius: blur, x: 0, y: layer.y))
        }
    }
}

public extension View {
    /// Casts the shadow of one of the two depths a floating thing takes, as the Mac's `Kit` does.
    func sailDepth(_ depth: Look.Shadow) -> some View {
        modifier(Depth(depth: depth))
    }
}
