import SwiftUI

/// Buttons that answer to the mouse: they grow under it, give when they are pressed, and
/// spring back.
struct Springy: ButtonStyle {
    /// How much larger it gets. Wide ones need less.
    var grows = 1.2
    /// When somebody else already knows whether the mouse is there.
    var over: Bool?

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: Springy, configuration: Configuration
        @State private var near = false
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            let over = style.over ?? near, pressed = configuration.isPressed
            configuration.label
                .brightness(over && !pressed ? 0.08 : 0)
                .scaleEffect(still ? 1 : pressed ? 1 - (style.grows - 1) * 0.9 : over ? style.grows : 1)
                .background { if style.over == nil { Nearby(over: $near) } }
                .animation(.spring(duration: 0.28, bounce: 0.5), value: over)
                // Down at once, and back with a swing.
                .animation(pressed ? .easeOut(duration: 0.07) : .spring(duration: 0.35, bounce: 0.6), value: pressed)
        }
    }
}
