import SwiftUI

/// Buttons whose symbol gets brighter under the mouse. What it lies on stays as it is.
/// Pressed, they grow by a hair.
struct Lit: ButtonStyle {
    /// When somebody else already knows whether the mouse is there.
    var over: Bool?

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: Lit, configuration: Configuration
        @State private var near = false
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            let over = style.over ?? near, pressed = configuration.isPressed
            configuration.label
                .environment(\.isLit, over || pressed)
                .scaleEffect(pressed && !still ? 1.08 : 1)
                .background { if style.over == nil { Nearby(over: $near) } }
                .animation(.easeOut(duration: 0.18), value: over)
                // There at once, so that a quick click shows it too.
                .animation(pressed ? .easeOut(duration: 0.06) : .spring(duration: 0.35, bounce: 0.3), value: pressed)
        }
    }
}
extension ButtonStyle where Self == Lit {
    static var lit: Lit { Lit() }
    static func lit(over: Bool) -> Lit { Lit(over: over) }
}
extension EnvironmentValues { @Entry var isLit = false }

/// The part of a button that lights up.
private struct Glyph: ViewModifier {
    @Environment(\.isLit) private var isLit
    let dim: Double
    func body(content: Content) -> some View { content.opacity(isLit ? 1 : dim) }
}
extension View {
    func lightsUp(from dim: Double = 0.62) -> some View { modifier(Glyph(dim: dim)) }
}
