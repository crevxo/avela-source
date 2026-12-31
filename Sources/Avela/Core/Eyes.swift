import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes pictures of a screen for the AI.
actor Eyes {
    /// Long enough to read small text, short enough to send quickly.
    static let longSide = 1440.0

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    static func ask() { CGRequestScreenCaptureAccess() }

    private var content: (value: SCShareableContent, at: ContinuousClock.Instant)?
    private var looks: [CGDirectDisplayID: Look] = [:]
    /// Windows that stayed unread, and since when.
    private var stuck: (parts: [CGRect], at: ContinuousClock.Instant)?

    func look(at display: CGDirectDisplayID, window: Hands.Window? = nil) async throws -> Shot {
        guard Self.allowed else {
            throw Trouble("Avela can't see the screen yet. Allow it in System Settings under Screen & System Audio Recording.")
        }
        let area = window?.frame ?? CGDisplayBounds(display)
        guard !area.isEmpty else { throw Trouble("That screen isn't connected any more.") }
        // Read before and after the picture, because a page can move in between.
        async let early = Scan.read(area, only: window)
        var raw = try await take(display, area, window)
        var scan = await early
        if !scan.unread.isEmpty {
            // Some of them can't be read at all. Waiting for those once is enough.
            if stuck.map({ $0.parts == scan.unread && $0.at.duration(to: .now) < .seconds(30) }) != true {
                scan = await Scan.patient(area, only: window)
                stuck = scan.unread.isEmpty ? nil : (scan.unread, .now)
            }
            raw = try await take(display, area, window)
        }
        let late = window == nil && scan.secrets.isEmpty ? Scan.Result()
            : await Scan.read(area, time: window == nil ? 0.12 : 1.2, only: window, controls: false)
        if let window, window.current != window { throw Trouble("The task window moved or closed.") }
        guard scan.hidden.isEmpty, late.hidden.isEmpty else {
            throw Trouble("A password field is in use, so Avela isn't looking at the screen. Leave the field and try again.")
        }
        // Drawing the black boxes must not fail quietly.
        // What couldn't be read may have a password in it, so it is covered too.
        let unread = scan.unread + (window == nil ? [] : late.unread)
        guard let image = Self.cover(raw, (scan.secrets + late.secrets).map(\.frame) + unread, area), let jpeg = Self.jpeg(image), let look = Look(raw) else {
            throw Trouble("The picture of the screen didn't work. Try again.")
        }
        // Compare with the picture that set the look, so slow changes still add up.
        let same = looks[display].flatMap { $0.matches(look) ? $0 : nil } ?? look
        looks[display] = same
        return Shot(jpeg: jpeg, area: area, display: display, look: same.hash, controls: scan.controls)
    }
    /// Only whether the screen looks as before. This picture never leaves here.
    func glance(at display: CGDirectDisplayID, window: Hands.Window? = nil) async throws -> Int {
        let area = window?.frame ?? CGDisplayBounds(display)
        guard Self.allowed, !area.isEmpty, let look = Look(try await take(display, area, window)) else {
            throw Trouble("The picture of the screen didn't work. Try again.")
        }
        let same = looks[display].flatMap { $0.matches(look) ? $0 : nil } ?? look
        looks[display] = same
        return same.hash
    }
    private func take(_ display: CGDirectDisplayID, _ area: CGRect, _ window: Hands.Window?) async throws -> CGImage {
        do {
            return try await capture(display, area, window)
        } catch {
            // The list of screens may have been out of date. A second try gets a new one.
            try Task.checkCancellation()
            content = nil
            return try await capture(display, area, window)
        }
    }
    /// Paints over parts of a picture, given in global points from the top left.
    static func cover(_ image: CGImage, _ parts: [CGRect], _ area: CGRect) -> CGImage? {
        let parts = parts.map { $0.insetBy(dx: -4, dy: -4).intersection(area) }.filter { !$0.isNull && !$0.isEmpty }
        if parts.isEmpty { return image }
        let w = Double(image.width), h = Double(image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for part in parts {
            let x = (part.minX - area.minX) / area.width * w, y = (part.minY - area.minY) / area.height * h
            let wide = part.width / area.width * w, tall = part.height / area.height * h
            // Pictures count up from the bottom.
            context.fill(CGRect(x: x, y: h - y - tall, width: wide, height: tall).integral)
        }
        return context.makeImage()
    }

    private func capture(_ display: CGDirectDisplayID, _ area: CGRect, _ window: Hands.Window?) async throws -> CGImage {
        let setup = SCStreamConfiguration()
        let filter: SCContentFilter
        if let window {
            let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let item = list.windows.first(where: { $0.windowID == window.id && $0.owningApplication?.processID == window.owner }),
                  item.frame == area else { throw Trouble("The task window moved or closed.") }
            let overlays = window.pops
            let pops = list.windows.filter { item in
                item.owningApplication?.processID == window.owner &&
                    overlays.contains { $0.id == item.windowID && $0.frame == item.frame }
            }
            if !pops.isEmpty, let screen = list.displays.first(where: { $0.frame.contains(area) }) {
                // With the menu that is open over it, and nothing else that is there.
                filter = SCContentFilter(display: screen, including: [item] + pops)
                setup.sourceRect = area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            } else {
                filter = SCContentFilter(desktopIndependentWindow: item)
                setup.ignoreShadowsSingleWindow = true
            }
        } else {
            let (screen, own) = try await find(display, area)
            filter = SCContentFilter(display: screen, excludingApplications: own, exceptingWindows: [])
        }
        let size = Self.size(for: area.size, scale: Double(filter.pointPixelScale))
        setup.width = Int(size.width)
        setup.height = Int(size.height)
        setup.scalesToFit = true
        setup.showsCursor = false
        setup.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: setup)
    }

    /// Asking for the list takes longer than the picture itself, so it's kept for a few seconds.
    private func find(_ display: CGDirectDisplayID, _ area: CGRect) async throws -> (SCDisplay, [SCRunningApplication]) {
        func pick(_ list: SCShareableContent) -> (SCDisplay, [SCRunningApplication])? {
            guard let screen = list.displays.first(where: { $0.displayID == display }), screen.frame == area
            else { return nil }
            let me = ProcessInfo.processInfo.processIdentifier, id = Bundle.main.bundleIdentifier
            let own = list.applications.filter { $0.processID == me || (id != nil && $0.bundleIdentifier == id) }
            return (screen, own)
        }
        // Without our own app in it, the kept list may be from before the first window.
        if let content, content.at.duration(to: .now) < .seconds(10), let found = pick(content.value), !found.1.isEmpty {
            return found
        }
        let list = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        content = (list, .now)
        guard let found = pick(list) else { throw Trouble("That screen can't be captured right now.") }
        return found
    }

    /// Never larger than the screen's own pixels.
    static func size(for points: CGSize, scale: Double) -> CGSize {
        let long = max(points.width, points.height) * scale
        let factor = scale * min(1, longSide / max(1, long))
        return CGSize(width: max(1, (points.width * factor).rounded()), height: max(1, (points.height * factor).rounded()))
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

/// A tiny gray copy of a picture. A blinking cursor barely changes it, a new window does.
struct Look: Equatable {
    static let columns = 64, rows = 40
    let grays: [UInt8]
    let hash: Int

    init(grays: [UInt8]) {
        self.grays = grays
        // FNV-1a, because Swift's own hashes differ from launch to launch.
        hash = Int(truncatingIfNeeded: grays.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 })
    }
    init?(_ image: CGImage) {
        var grays = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        let drawn = grays.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: Self.columns, height: Self.rows, bitsPerComponent: 8,
                bytesPerRow: Self.columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
            return true
        }
        guard drawn else { return nil }
        self.init(grays: grays)
    }
    func matches(_ other: Look) -> Bool {
        grays.count == other.grays.count && zip(grays, other.grays).allSatisfy { abs(Int($0) - Int($1)) <= 6 }
    }
}

/// What macOS allows a copy of Avela that starts now.
enum Fresh {
    static let see = "--may-see", click = "--may-click"
    static func allowed(_ what: String) async -> Bool {
        guard let program = Bundle.main.executableURL else { return false }
        return await withCheckedContinuation { next in
            let process = Process()
            process.executableURL = program
            process.arguments = [what]
            process.terminationHandler = { next.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                next.resume(returning: false)
            }
        }
    }
}
