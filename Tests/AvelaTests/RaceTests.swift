import Foundation
import Testing
@testable import Avela

/// Times the real AIs on a picture. Only with AVELA_RACE=picture.jpg, because it uses the plans.
@MainActor
struct RaceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AVELA_RACE"] != nil))
    func race() async throws {
        let picture = try Data(contentsOf: URL(filePath: ProcessInfo.processInfo.environment["AVELA_RACE"]!))
        let shot = Shot(jpeg: picture, area: CGRect(x: 0, y: 0, width: 1600, height: 960), display: 0, look: 0)
        let tasks: [(String, Double, Double)] = [
            ("make the mouse as quick as it can go", 699, 441), ("turn the sounds off", 721, 747), ("I want a different model", 598, 282),
            ("have it start by itself when I log in", 720, 827), ("change when it stops listening", 640, 520), ("turn off fast answers", 720, 361),
        ]
        func run(_ name: String, _ make: @MainActor @escaping () -> any Thinker) async {
            var times: [Double] = [], good = 0, lines: [String] = []
            for (words, x, y) in tasks {
                let mind = make()
                mind.fast = true
                try? await mind.warm()
                try? await Task.sleep(for: .seconds(1.5))
                let start = Date()
                final class Seen: @unchecked Sendable { var step: Step?; var at = 0.0 }
                let seen = Seen()
                do {
                    _ = try await mind.ask("(said aloud) " + words, shot: shot, act: { arguments in
                        seen.step = try Steps.parse(arguments).first
                        seen.at = Date().timeIntervalSince(start)
                        throw CancellationError()
                    }, said: { _ in })
                } catch is CancellationError {} catch { lines.append("  ! \(words): \(error.localizedDescription)") }
                mind.close()
                guard let step = seen.step else { lines.append("  x \(words): no step"); continue }
                times.append(seen.at)
                let ok = step.action == .click && abs((step.x ?? -999) - x) < 50 && abs((step.y ?? -999) - y) < 25
                if ok { good += 1 } else { lines.append("  x \(words): \(step.action) \(Int(step.x ?? -1)),\(Int(step.y ?? -1)) instead of \(Int(x)),\(Int(y))") }
            }
            times.sort()
            print("RACE \(name): \(good) of \(tasks.count) on the spot | median \(String(format: "%.2f", times.isEmpty ? 0 : times[times.count / 2])) s, slowest \(String(format: "%.2f", times.last ?? 0)) s\n" + lines.joined(separator: "\n"))
        }
        async let a: Void = run("Haiku") { ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: "claude-haiku-5-5") }
        async let b: Void = run("Sonnet") { ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: "claude-sonnet-5-6") }
        async let c: Void = run("Terra") { let mind = Mind(instructions: Steps.instructions, tool: Steps.schema); mind.model = Mind.recommended; return mind }
        _ = await (a, b, c)
    }
}
