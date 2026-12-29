import AppKit
import Security

/// Keeps Avela up to date by itself. It looks at the releases on GitHub, gets a
/// newer one ready in the background, and swaps it in while nobody is using it.
@MainActor
final class Updater {
    static let shared = Updater()
    /// The releases are there. The source is in a repository of its own.
    nonisolated static let feed = URL(string: "https://api.github.com/repos/crevxo/avela/releases/latest")!

    struct Release: Equatable, Sendable {
        let version: String
        let zip: URL
    }
    /// A checked copy that only has to be put in place.
    struct Ready: Sendable {
        let version: String
        let app: URL, folder: URL
    }

    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "updates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "updates") }
    }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev" }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private(set) var ready: Ready?
    /// Whether nobody would notice if it opened again now.
    var free: () -> Bool = { false }
    /// Whether the bar is out, so that it comes back the same way.
    var isOut: () -> Bool = { false }
    private var round: Task<Void, Never>?
    private var swapping = false

    /// Only a copy in its own place can replace itself, and only one that is signed
    /// can tell whether the next one is from the same person.
    static var works: Bool {
        let app = Bundle.main.bundleURL
        return app.pathExtension == "app" && !app.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) && requirement(of: app) != nil
    }

    func start() {
        guard round == nil, Self.works else { return }
        round = Task {
            var asked: ContinuousClock.Instant?, quiet = 0
            while !Task.isCancelled {
                // Not while it is still opening, and then twice a day.
                try? await Task.sleep(for: .seconds(30))
                if Self.on, ready == nil, asked.map({ $0.duration(to: .now) > .seconds(12 * 3600) }) ?? true {
                    asked = .now
                    await look()
                }
                quiet = free() ? quiet + 1 : 0
                // Five minutes without anything going on.
                if Self.on, ready != nil, quiet >= 10 { install() }
            }
        }
    }
    /// Without a connection or a release, it just tries again later.
    private func look() async {
        guard let release = try? await Self.latest(), Self.isNewer(release.version, than: Self.version) else { return }
        ready = try? await Self.fetch(release)
    }

    // MARK: Getting it

    private struct Answer: Decodable {
        struct Asset: Decodable { let name: String, browser_download_url: URL }
        let tag_name: String, assets: [Asset]
    }
    nonisolated static func release(in data: Data) throws -> Release {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard let zip = answer.assets.first(where: { $0.name == "Avela.zip" }), zip.browser_download_url.scheme == "https" else { throw Trouble("That release has no Avela.zip.") }
        return Release(version: answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name, zip: zip.browser_download_url)
    }
    nonisolated static func latest() async throws -> Release {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Avela", forHTTPHeaderField: "User-Agent")
        let (data, answer) = try await URLSession.shared.data(for: request)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Trouble("GitHub didn’t answer.") }
        return try release(in: data)
    }
    /// 1.10 is newer than 1.9, and 1.2 is the same as 1.2.0.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let (a, b) = (a.split(separator: ".").map { Int($0) }, b.split(separator: ".").map { Int($0) })
        guard !a.isEmpty, !a.contains(nil), !b.contains(nil) else { return false }
        for i in 0..<max(a.count, b.count) {
            let (x, y) = (i < a.count ? a[i]! : 0, i < b.count ? b[i]! : 0)
            if x != y { return x > y }
        }
        return false
    }
    nonisolated static func fetch(_ release: Release) async throws -> Ready {
        let (file, answer) = try await URLSession.shared.download(from: release.zip)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Trouble("The update couldn’t be downloaded.") }
        return try await unpack(file, version: release.version, like: Bundle.main.bundleURL)
    }
    /// Unpacks it into a folder of its own and checks it. `old` is the app it replaces.
    nonisolated static func unpack(_ zip: URL, version: String, like old: URL) async throws -> Ready {
        let folder = FileManager.default.temporaryDirectory.appending(path: "avela-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            guard try await run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path]) else { throw Trouble("The update couldn’t be opened.") }
            let app = folder.appending(path: "Avela.app")
            try check(app, version: version, like: old)
            return Ready(version: version, app: app, folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    nonisolated private static func run(_ tool: String, _ arguments: [String]) async throws -> Bool {
        try await withCheckedThrowingContinuation { next in
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.terminationHandler = { next.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                next.resume(throwing: error)
            }
        }
    }

    // MARK: Checking it

    /// Whole, the right version, and signed with the same certificate as `old`. That
    /// last part is what counts: whoever changes a release still can't sign it.
    nonisolated static func check(_ app: URL, version: String, like old: URL) throws {
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version,
              info?["CFBundleIdentifier"] as? String == NSDictionary(contentsOf: old.appending(path: "Contents/Info.plist"))?["CFBundleIdentifier"] as? String
        else { throw Trouble("The update isn’t what it says it is.") }
        guard let same = requirement(of: old) else { throw Trouble("This Avela isn’t signed, so it can’t check an update.") }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, same) == errSecSuccess
        else { throw Trouble("The update isn’t signed by the same person.") }
    }
    /// What macOS knows this app by. Nil without a certificate, because then it only
    /// fits this one build.
    nonisolated static func requirement(of app: URL) -> SecRequirement? {
        var code: SecStaticCode?, found: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &found) == errSecSuccess, let found,
              SecRequirementCopyString(found, [], &text) == errSecSuccess, let text = text as String?, text.contains("certificate")
        else { return nil }
        return found
    }

    // MARK: Putting it in place

    /// Quits, and a small script does the rest, because an app can't replace itself
    /// while it runs.
    func install(opens: Bool = true) {
        guard let ready, !swapping else { return }
        do {
            // It has been lying around for a while.
            try Self.check(ready.app, version: ready.version, like: Bundle.main.bundleURL)
            try Self.swap(ready, for: Bundle.main.bundleURL, after: getpid(), opens: opens ? (isOut() ? [] : ["--tucked"]) : nil)
        } catch {
            try? FileManager.default.removeItem(at: ready.folder)
            return self.ready = nil
        }
        swapping = true
        if opens { NSApp.terminate(nil) }
    }
    /// `opens` are the words to open it with, or nil to leave it closed. If anything
    /// goes wrong, the old one is put back.
    @discardableResult
    nonisolated static func swap(_ ready: Ready, for old: URL, after pid: pid_t, opens: [String]?) throws -> Process {
        let script = """
        pid="$1"; new="$2"; old="$3"; folder="$4"; opens="$5"; shift 5
        for _ in $(seq 1 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
        kill -0 "$pid" 2>/dev/null && exit 1
        beside="$(dirname "$old")/.avela-$$"
        mkdir "$beside" || exit 1
        done=1
        if ditto "$new" "$beside/new.app" && mv "$old" "$beside/old.app"; then
          if mv "$beside/new.app" "$old"; then done=0; else mv "$beside/old.app" "$old"; fi
        fi
        [ -d "$old" ] && rm -rf "$beside" "$folder"
        [ "$opens" = yes ] && open "$old" --args "$@"
        exit $done
        """
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = ["-c", script, "avela-update", "\(pid)", ready.app.path, old.path, ready.folder.path, opens == nil ? "no" : "yes"] + (opens ?? [])
        try process.run()
        return process
    }
}
