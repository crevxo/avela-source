import SwiftUI

/// The logo: a voice wave carved into one stroke of glass.
struct Mark: Shape {
    static let source = "M932 336C940 406 882 430 822 430H758C640 430 662 221 552 221C440 221 430 600 351 600C298 600 297 463 222 495C163 521 230 796 348 796C478 796 494 411 555 411C600 411 602 594 763 594H860C924 594 942 624 925 699C878 906 764 950 488 950C143 950 64 868 64 518C64 169 153 74 507 74C774 74 910 134 932 336Z"
    static let path = SVGPath.parse(source)!
    static let hue = Color(red: 0.11, green: 0.55, blue: 1)

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        return Self.path.applying(
            CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2)
                .scaledBy(x: side / 1024, y: side / 1024)
        )
    }
}
