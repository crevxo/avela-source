import SwiftUI

/// The Dock icon: a light tile with the drop in it. The drop that flies out is the
/// same one, so everything here is measured in parts of the icon's side.
enum Slot {
    /// How wide the drop is, and the tile around it.
    static let drop = 0.60, tile = 0.8047
    /// How much of the place that the Dock gives an icon the icon fills.
    static let share = 0.927
    /// How wide the logo is in the drop.
    static let mark = 0.56

    static func paper(_ side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: side * 0.182, style: .continuous)
            .fill(LinearGradient(colors: [.white, Color(red: 0.86, green: 0.91, blue: 0.97)], startPoint: .top, endPoint: .bottom))
            .frame(width: side * tile, height: side * tile)
    }
    /// While the drop is out: the hollow it lies in.
    static func empty(_ side: CGFloat) -> some View {
        ZStack {
            paper(side)
            Circle()
                .fill(
                    Color(red: 0.70, green: 0.80, blue: 0.92)
                        .shadow(.inner(color: Color(red: 0.16, green: 0.30, blue: 0.52).opacity(0.55), radius: side * 0.03, y: side * 0.018))
                )
                .frame(width: side * drop, height: side * drop)
        }
        .frame(width: side, height: side)
    }
    static func ball(_ side: CGFloat, mark: Double, time: Float = 2.2) -> some View {
        ZStack {
            if let image = Renderer.still(Int(side * drop * 1.5), time: time) {
                // In a light tile its own shadow would look like dirt.
                Circle().fill(Color(red: 0.10, green: 0.30, blue: 0.62).opacity(0.42))
                    .frame(width: side * drop * 0.94, height: side * drop * 0.94)
                    .blur(radius: side * 0.022).offset(y: side * 0.026)
                Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: side * drop * 1.5, height: side * drop * 1.5)
                    .mask(Circle().frame(width: side * drop, height: side * drop))
            }
            if mark > 0 {
                Mark().fill(.white).frame(width: side * drop * mark, height: side * drop * mark)
                    .shadow(color: Color(red: 0, green: 0.16, blue: 0.5).opacity(0.35), radius: side * 0.008, y: side * 0.006)
            }
        }
        .frame(width: side, height: side)
    }
    /// The drop with the bit of tile that shows through it.
    static func inIcon(_ side: CGFloat) -> some View {
        ZStack {
            paper(side).mask(Circle().frame(width: side * drop, height: side * drop))
            ball(side, mark: mark)
        }
        .frame(width: side, height: side)
    }
    @MainActor static func draw(into folder: String) {
        func save(_ view: some View, _ name: String) {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            guard let image = renderer.cgImage else { return print("couldn't draw", name) }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        save(ball(1024, mark: 0), "drop")
        // macOS puts the picture on a tile of its own, so only that part is drawn.
        save(ball(1024 / tile, mark: mark).frame(width: 1024, height: 1024).clipped(), "drop-mark")
        // What lies behind the icons in the disk image, 640 by 400, once and twice as large.
        for scale in [1.0, 2.0] {
            let renderer = ImageRenderer(content: Disk())
            renderer.scale = scale
            guard let image = renderer.cgImage else { continue }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: scale == 1 ? "disk.png" : "disk@2x.png"))
        }
        func row(_ side: CGFloat) -> some View {
            HStack(spacing: side * 0.1) {
                ZStack { paper(side); ball(side, mark: 0) }.frame(width: side, height: side)
                ZStack { paper(side); ball(side, mark: 0.56) }.frame(width: side, height: side)
                empty(side)
            }
        }
        save(VStack { row(320); row(110); row(64) }.padding(20).background(Color(white: 0.22)), "compare")
    }
}

/// Avela on the left, an arrow, and Applications on the right.
private struct Disk: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.93, green: 0.96, blue: 1), Color(red: 0.80, green: 0.89, blue: 0.99)], startPoint: .top, endPoint: .bottom)
            Path { path in
                path.move(to: CGPoint(x: 268, y: 186))
                path.addLine(to: CGPoint(x: 366, y: 186))
                path.move(to: CGPoint(x: 346, y: 166))
                path.addLine(to: CGPoint(x: 368, y: 186))
                path.addLine(to: CGPoint(x: 346, y: 206))
            }
            .stroke(Color(red: 0.12, green: 0.45, blue: 0.95), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            Text("Drag Avela into Applications").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color(red: 0.10, green: 0.17, blue: 0.30)).position(x: 320, y: 318)
        }
        .frame(width: 640, height: 400)
    }
}
