import SwiftUI
import Testing
@testable import Avela

@MainActor struct SettingsTests {
    /// A row that is too wide pushes everything over the left edge.
    @Test(arguments: Maker.allCases) func everythingFitsTheWindow(_ maker: Maker) {
        for (live, newer) in [("", nil), (Live.Model.mini.rawValue, "0.10.12")] {
            let desk = Settings.Desk(
                maker: { maker }, models: { [(maker.recommended ?? "a", "Claude Sonnet 5.6"), ("b", "GPT-6.1 Terra")] }, model: { maker.recommended ?? "a" },
                live: { live }, newer: { newer }
            )
            let size = NSHostingView(rootView: Settings(desk: desk).rows.fixedSize()).fittingSize
            #expect(size.width > 200 && size.width <= windowWidth - 64, "\(maker.name) needs \(size.width)")
        }
    }
    /// The smallest Macs leave about 780 points between the menu bar and the Dock.
    @Test func theWindowsFitASmallScreen() {
        let guide = NSHostingView(rootView: Guide(shortcut: "⌃Space")).fittingSize, settings = NSHostingView(rootView: Settings(desk: .init(maker: { .claudeCode }))).fittingSize
        #expect(guide.height < 780)
        #expect(settings.height < 780)
    }
}
