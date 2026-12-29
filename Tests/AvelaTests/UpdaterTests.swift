import Foundation
import Testing
@testable import Avela

/// Real apps in a folder of their own, signed with a certificate made for the test.
struct UpdaterTests {
    @Test func aHigherNumberIsNewer() {
        #expect(Updater.isNewer("1.10", than: "1.9") && Updater.isNewer("0.2.1", than: "0.2") && Updater.isNewer("2", than: "1.9.9"))
        #expect(!Updater.isNewer("1.2.0", than: "1.2") && !Updater.isNewer("0.1", than: "0.2") && !Updater.isNewer("", than: "0.1") && !Updater.isNewer("1.x", than: "0.1"))
    }
    @Test func aReleaseIsReadFromGitHubsAnswer() throws {
        func answer(_ name: String, _ url: String) -> Data { Data(#"{"tag_name":"v1.2","assets":[{"name":"Avela.dmg","browser_download_url":"https://a.b/Avela.dmg"},{"name":"\#(name)","browser_download_url":"\#(url)"}]}"#.utf8) }
        #expect(try Updater.release(in: answer("Avela.zip", "https://a.b/Avela.zip")) == .init(version: "1.2", zip: URL(string: "https://a.b/Avela.zip")!))
        #expect(throws: (any Error).self) { try Updater.release(in: answer("other.zip", "https://a.b/other.zip")) }
        #expect(throws: (any Error).self) { try Updater.release(in: answer("Avela.zip", "http://a.b/Avela.zip")) }
        #expect(throws: (any Error).self) { try Updater.release(in: Data(#"{"message":"Not Found"}"#.utf8)) }
    }
    private let folder = FileManager.default.temporaryDirectory.appending(path: "avela-updater-\(UUID().uuidString)")
    private func app(_ path: String, _ version: String) throws -> URL {
        let app = folder.appending(path: path), inside = app.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: inside.appending(path: "Avela"))
        let info: NSDictionary = ["CFBundleIdentifier": "com.avela.test", "CFBundleExecutable": "Avela", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: app.appending(path: "Contents/Info.plist"))
        return app
    }
    @discardableResult private func tool(_ path: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    private func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

    @Test func anAppWithoutTheSameCertificateIsTurnedDown() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try app("old/Avela.app", "1.0"), new = try app("new/Avela.app", "1.1")
        for app in [old, new] { #expect(try tool("/usr/bin/codesign", "--force", "--sign", "-", app.path) == 0) }
        // Only signed for this Mac: it can't say who made it, so nothing can take its place.
        #expect(Updater.requirement(of: old) == nil)
        #expect(throws: (any Error).self) { try Updater.check(new, version: "1.1", like: old) }
        // Apple's own app is signed properly, but by someone else.
        #expect(Updater.requirement(of: URL(filePath: "/System/Applications/Calculator.app")) == nil || refused(new))
    }
    private func refused(_ app: URL) -> Bool { (try? Updater.check(app, version: "1.1", like: URL(filePath: "/System/Applications/Calculator.app"))) == nil }

    @Test func theNewOneTakesThePlaceOfTheOldOne() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try app("here/Avela.app", "1.0"), new = try app("new/Avela.app", "1.1")
        let done = Process()
        done.executableURL = URL(filePath: "/usr/bin/true")
        try done.run(); done.waitUntilExit()
        let ready = Updater.Ready(version: "1.1", app: new, folder: folder.appending(path: "new"))
        let swap = try Updater.swap(ready, for: old, after: done.processIdentifier, opens: nil)
        swap.waitUntilExit()
        #expect(swap.terminationStatus == 0 && version(old) == "1.1")
        // Nothing is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["here"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "here").path) == ["Avela.app"])
    }
    @Test func itMovesOutOfTheDownloadAndOverAnOldOne() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let new = try app("disk/Avela.app", "2.0"), place = folder.appending(path: "Applications/Avela.app")
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Move.put(new, at: place)
        #expect(version(place) == "2.0" && version(new) == "2.0")
        try Move.put(try app("other/Avela.app", "3.0"), at: place)
        #expect(version(place) == "3.0")
        #expect(throws: (any Error).self) { try Move.put(folder.appending(path: "none.app"), at: place) }
        let left = try FileManager.default.contentsOfDirectory(atPath: place.deletingLastPathComponent().path)
        #expect(version(place) == "3.0" && left == ["Avela.app"])
        for path in ["/Volumes/Avela/Avela.app", "/private/var/folders/x/AppTranslocation/1/d/Avela.app", "/Users/a/Downloads/Avela.app"] { #expect(Move.isNeeded(path, home: "/Users/a"), "\(path)") }
        for path in ["/Applications/Avela.app", "/Users/a/Applications/Avela.app", "/Users/a/avela/.build/debug", "/Users/a/Developer/avela/dist/dmg/Avela.app"] { #expect(!Move.isNeeded(path, home: "/Users/a"), "\(path)") }
    }
    @Test func anOldDownloadLeavesANewerOneAlone() {
        #expect(Move.keeps("0.6", over: "0.5") && Move.keeps("0.5", over: "0.5.0"))
        #expect(!Move.keeps("0.4.1", over: "0.5") && !Move.keeps(nil, over: "0.5"))
    }
    @Test func theOldOneStaysWhenTheNewOneIsGone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try app("here/Avela.app", "1.0"), done = Process()
        done.executableURL = URL(filePath: "/usr/bin/true")
        try done.run(); done.waitUntilExit()
        let ready = Updater.Ready(version: "1.1", app: folder.appending(path: "gone/Avela.app"), folder: folder.appending(path: "gone"))
        let swap = try Updater.swap(ready, for: old, after: done.processIdentifier, opens: nil)
        swap.waitUntilExit()
        #expect(swap.terminationStatus == 1 && version(old) == "1.0")
    }
    /// The files of a real release, once release.sh has made them.
    private static let zip = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../dist/Avela.zip").standardizedFileURL
    private static let installed = URL(filePath: "/Applications/Avela.app")
    @Test(.enabled(if: FileManager.default.fileExists(atPath: zip.path) && Updater.requirement(of: installed) != nil))
    func aRealReleaseIsTakenAndAChangedOneIsNot() async throws {
        let info = NSDictionary(contentsOf: Self.zip.deletingLastPathComponent().appending(path: "dmg/Avela.app/Contents/Info.plist"))
        let version = try #require(info?["CFBundleShortVersionString"] as? String)
        let ready = try await Updater.unpack(Self.zip, version: version, like: Self.installed)
        defer { try? FileManager.default.removeItem(at: ready.folder) }
        await #expect(throws: (any Error).self) { try await Updater.unpack(Self.zip, version: "99", like: Self.installed) }
        // Signed again by someone else.
        #expect(try tool("/usr/bin/codesign", "--force", "--sign", "-", ready.app.path) == 0)
        #expect(throws: (any Error).self) { try Updater.check(ready.app, version: version, like: Self.installed) }
    }
}
