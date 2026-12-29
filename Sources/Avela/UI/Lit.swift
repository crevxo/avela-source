import SwiftUI

/// Buttons that light up softly under the mouse. Pressed, they light up a little more and
/// grow by a hair.
struct Lit<Outline: Shape>: ButtonStyle {
    var shape: Outline
    /// When somebody else already knows whether the mouse is there.
    var over: Bool?

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: Lit, configuration: Configuration
        @State private var near = false
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            let over = style.over ?? near, light = configuration.isPressed ? 0.30 : over ? 0.16 : 0
            configuration.label
                .overlay { style.shape.fill(.white.opacity(light)).blendMode(.plusLighter).allowsHitTesting(false) }
                // White ones can't get any lighter, but they can glow.
                .shadow(color: .white.opacity(light * 1.6), radius: 5)
                .scaleEffect(configuration.isPressed && !still ? 1.08 : 1)
                .background { if style.over == nil { Nearby(over: $near) } }
                .animation(.easeOut(duration: 0.18), value: over)
                // There at once, so that a quick click shows it too.
                .animation(configuration.isPressed ? .easeOut(duration: 0.06) : .spring(duration: 0.35, bounce: 0.3), value: configuration.isPressed)
        }
    }
}
extension ButtonStyle where Self == Lit<Circle> {
    static var lit: Lit<Circle> { Lit(shape: Circle()) }
    static func lit(over: Bool) -> Lit<Circle> { Lit(shape: Circle(), over: over) }
}
extension ButtonStyle where Self == Lit<Capsule> {
    static var litCapsule: Lit<Capsule> { Lit(shape: Capsule()) }
}
