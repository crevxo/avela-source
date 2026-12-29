import AVFoundation

/// Small sounds for what can be missed when you look elsewhere.
@MainActor
final class Sounds {
    enum Name: String, CaseIterable { case start, end, heard, done, ask, trouble, note, close }
    static let shared = Sounds()

    var on: Bool {
        get { UserDefaults.standard.object(forKey: "sounds") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sounds") }
    }
    var quiet = false
    private var players: [Name: AVAudioPlayer] = [:]
    private var last = Date.distantPast

    private init() {
        let folder = Bundle.main.resourceURL?.appending(path: "Sounds")
        for name in Name.allCases {
            guard let url = folder?.appending(path: name.rawValue + ".wav"), let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.prepareToPlay()
            players[name] = player
        }
    }
    func play(_ name: Name) {
        guard on, !quiet, let player = players[name] else { return }
        // Two at once sound like a mistake. A question always gets through.
        guard name == .ask || Date.now.timeIntervalSince(last) > 0.12 else { return }
        last = .now
        player.currentTime = 0
        player.play()
    }
}
