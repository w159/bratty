import AppKit
import CryptoKit
import Security

// "Check for Updates…": the latest GitHub release of the fork, verified and swapped in place.
// Runs only on the user's click; nothing here runs at launch or on a timer.

enum Updater {
    static let repository = "w159/bratty"
    static let maxDownload = 300 << 20
    private static var releasesPage: URL { URL(string: "https://github.com/\(repository)/releases/latest")! }

    struct Version: Comparable {
        let parts: [Int]
        /// `X.Y.Z`, with or without the tag's `v`.
        init?(_ text: String) {
            let fields = (text.hasPrefix("v") ? String(text.dropFirst()) : text)
                .split(separator: ".", omittingEmptySubsequences: false)
            let numbers = fields.compactMap { f in f.allSatisfy { "0"..."9" ~= $0 } ? Int(f) : nil }
            guard fields.count == 3, numbers.count == 3 else { return nil }
            parts = numbers
        }
        var text: String { parts.map(String.init).joined(separator: ".") }
        static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
    }

    struct Release: Equatable {
        var version: String
        var notes: String
        var page: URL
        var zip: URL?
        var sums: URL?
        var zipName: String { "bratty-\(version)-arm64.zip" }
        var sumsName: String { "bratty-\(version)-arm64.sha256.txt" }
    }

    enum Outcome: Equatable {
        case upToDate(String)
        case available(Release)
    }

    enum Failure: LocalizedError, Equatable {
        case network(String), rateLimited, noReleases, badResponse, noAsset(String), refusedURL(String), tooLarge
        case checksum, contents, signature(String), bundleID(String), team, sameVersion, olderVersion
        case noTeam, translocated, readOnly, notWritable, install(String), stranded(String), unsupportedArchitecture

        var errorDescription: String? {
            switch self {
            case .unsupportedArchitecture: "Bratty updates are for Apple silicon (arm64) only; this Mac cannot update."
            case .network(let why): "Could not reach GitHub. \(why)"
            case .rateLimited: "GitHub's rate limit was reached. Try again later."
            case .noReleases: "There are no releases yet."
            case .badResponse: "GitHub's answer could not be read."
            case .noAsset(let name): "The release has no file named \(name)."
            case .refusedURL(let host): "Refused to download from an unexpected address (\(host))."
            case .tooLarge: "The download is larger than 300 MB."
            case .checksum: "Checksum check failed: the download does not match the release's SHA-256."
            case .contents: "Archive check failed: it must contain exactly one Bratty.app."
            case .signature(let why): "Code signature check failed. \(why)"
            case .bundleID(let id): "Bundle identifier check failed: the download is \"\(id)\"."
            case .team: "Team ID check failed: the download is signed by a different team."
            case .sameVersion: "Version check failed: the download is the version already running."
            case .olderVersion: "Version check failed: the download is older than the running version."
            case .noTeam: "This copy of Bratty is a development or ad-hoc build (no Team ID), so it cannot update itself."
            case .translocated: "macOS is running Bratty from a temporary location. Move Bratty to Applications, reopen it, then try again."
            case .readOnly: "Bratty is on a read-only volume. Move it to Applications, then try again."
            case .notWritable: "The folder that holds Bratty is not writable."
            case .install(let why): "The update could not be installed. \(why)"
            case .stranded(let path): "The update failed and the old app could not be moved back. It is at \(path)."
            }
        }
    }

    typealias Progress = @Sendable (Double) -> Void

    /// The running app and every side effect, so the checks run offline.
    struct Environment {
        var bundle: URL
        var bundleID: String
        var version: String
        /// Downloads to a file; returns it with the HTTP status.
        var fetch: (URLRequest, Int, @escaping Progress) async throws -> (URL, Int)
        /// The bundle, and the running app's Team ID it must be signed by.
        var checkSignature: (URL, String) throws -> Void
        var runningTeam: () -> String?
        var team: (URL) -> String?
        var makeWorkDirectory: () throws -> URL
        var move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
        /// The host architecture; injectable so tests can cover a non-arm64 host.
        var architecture: String = {
            #if arch(arm64)
            "arm64"
            #else
            "x86_64"
            #endif
        }()
    }

    static func live() -> Environment {
        let bundle = Bundle.main.bundleURL
        return Environment(
            bundle: bundle,
            bundleID: Bundle.main.bundleIdentifier ?? "",
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            fetch: { request, maxBytes, progress in
                // The API is asked at one address: it may not redirect anywhere.
                let api = request.url?.host == "api.github.com"
                return try await Transfer(maxBytes: maxBytes, vet: api ? { _ in false } : allowed, progress: progress)
                    .run(request)
            },
            checkSignature: checkSignature,
            runningTeam: runningTeam,
            team: { staticCode($0).flatMap(teamID) },
            // On the bundle's volume, so the swap is two renames.
            makeWorkDirectory: {
                let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                      appropriateFor: bundle, create: true)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
                return dir
            })
    }

    // MARK: Check

    static func latestRequest() -> URLRequest {
        var r = request(URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.timeoutInterval = 15
        return r
    }

    private static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("bratty-updater", forHTTPHeaderField: "User-Agent")
        return r
    }

    static func parse(_ data: Data) throws -> Release {
        struct Asset: Decodable { let name: String, browser_download_url: String }
        struct Body: Decodable {
            let tag_name: String, body: String?, html_url: String?, draft: Bool?, prerelease: Bool?, assets: [Asset]
        }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw Failure.badResponse }
        if b.draft == true || b.prerelease == true { throw Failure.noReleases }
        guard let version = Version(b.tag_name) else { throw Failure.badResponse }
        let page = b.html_url.flatMap(URL.init(string:))
        var release = Release(version: version.text, notes: b.body ?? "",
                              page: page.flatMap { allowed($0) && $0.path.hasPrefix("/\(repository)/") ? $0 : nil }
                                  ?? releasesPage)
        func asset(_ name: String) -> URL? {
            b.assets.first { $0.name == name }.flatMap { URL(string: $0.browser_download_url) }
        }
        release.zip = asset(release.zipName)
        release.sums = asset(release.sumsName)
        return release
    }

    static func check(_ env: Environment) async throws -> Outcome {
        guard env.architecture == "arm64" else { throw Failure.unsupportedArchitecture }
        let (file, status) = try await fetch(latestRequest(), 5 << 20, env)
        defer { try? FileManager.default.removeItem(at: file) }
        switch status {
        case 200: break
        case 404: throw Failure.noReleases
        case 403, 429: throw Failure.rateLimited
        default: throw Failure.network("HTTP \(status).")
        }
        let release = try parse(Data(contentsOf: file))
        guard let running = Version(env.version), let new = Version(release.version) else { throw Failure.badResponse }
        return new > running ? .available(release) : .upToDate(env.version)
    }

    private static func fetch(_ request: URLRequest, _ maxBytes: Int, _ env: Environment,
                              _ progress: @escaping Progress = { _ in }) async throws -> (URL, Int) {
        do { return try await env.fetch(request, maxBytes, progress) }
        catch let e as URLError where e.code != .cancelled { throw Failure.network(e.localizedDescription) }
    }

    // MARK: Download and verify

    /// `https` on GitHub's download hosts, with no credentials or port.
    static func allowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil && url.port == nil
            && ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
                .contains(url.host?.lowercased() ?? "")
    }

    /// Why this copy of Bratty can't update itself; asked before anything is downloaded.
    static func preflight(_ env: Environment) throws {
        guard env.architecture == "arm64" else { throw Failure.unsupportedArchitecture }
        guard env.runningTeam().flatMap(requirement(team:)) != nil else { throw Failure.noTeam }
        if env.bundle.path.contains("/AppTranslocation/") { throw Failure.translocated }
        if (try? env.bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true {
            throw Failure.readOnly
        }
        guard FileManager.default.isWritableFile(atPath: env.bundle.deletingLastPathComponent().path) else {
            throw Failure.notWritable
        }
    }

    /// Download, verify, swap. Everything temporary is deleted, whether it worked or not.
    static func install(_ release: Release, _ env: Environment, progress: @escaping Progress = { _ in }) async throws {
        try preflight(env)
        guard let zip = release.zip else { throw Failure.noAsset(release.zipName) }
        guard let sums = release.sums else { throw Failure.noAsset(release.sumsName) }
        for url in [zip, sums] where !allowed(url) { throw Failure.refusedURL(url.host ?? url.absoluteString) }

        let work = try env.makeWorkDirectory()
        var keepWork = false
        defer { if !keepWork { try? FileManager.default.removeItem(at: work) } }

        func download(_ url: URL, _ name: String, _ maxBytes: Int, _ progress: @escaping Progress) async throws -> URL {
            let (file, status) = try await fetch(request(url), maxBytes, env, progress)
            let out = work.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: out)
            guard status == 200 else { throw Failure.network("HTTP \(status).") }
            return out
        }
        let sumsFile = try await download(sums, "sums", 1 << 20, { _ in })
        let zipFile = try await download(zip, "update.zip", maxDownload, progress)

        let app = try verify(zip: zipFile, named: release.zipName, sums: sumsFile, in: work, env)
        try Task.checkCancellation()
        do { try swap(app, into: env.bundle, aside: work.appendingPathComponent("previous.app"), move: env.move) }
        catch let e as Failure {
            if case .stranded = e { keepWork = true }
            throw e
        }
    }

    /// Checksum, archive layout, signature, bundle id, team, version: in that order, all required.
    static func verify(zip: URL, named name: String, sums: URL, in work: URL, _ env: Environment) throws -> URL {
        let expected = try String(contentsOf: sums, encoding: .utf8).split(whereSeparator: \.isNewline)
            .map { $0.split(separator: " ", maxSplits: 1) }
            .first { $0.count == 2 && $0[1].drop(while: { $0 == " " || $0 == "*" }) == name }?[0]
        guard let expected, try sha256(zip) == expected.lowercased() else { throw Failure.checksum }

        let out = work.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, out.path]
        try ditto.run()
        ditto.waitUntilExit()
        let app = out.appendingPathComponent("Bratty.app")
        guard ditto.terminationStatus == 0,
              try FileManager.default.contentsOfDirectory(atPath: out.path) == ["Bratty.app"],
              try FileManager.default.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw Failure.contents }

        guard let team = env.runningTeam(), !team.isEmpty else { throw Failure.noTeam }
        try env.checkSignature(app, team)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let id = info?["CFBundleIdentifier"] as? String ?? ""
        guard id == env.bundleID else { throw Failure.bundleID(id) }
        guard env.team(app) == team else { throw Failure.team }
        guard let new = (info?["CFBundleShortVersionString"] as? String).flatMap(Version.init),
              let running = Version(env.version), new >= running else { throw Failure.olderVersion }
        guard new > running else { throw Failure.sameVersion }
        return app
    }

    private static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// "Developer ID Application of `team`", chained to Apple. nil unless `team` is ten of A-Z0-9:
    /// it goes into the requirement's text.
    static func requirement(team: String) -> SecRequirement? {
        guard team.utf8.count == 10,
              team.utf8.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
                  || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
        else { return nil }
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        var requirement: SecRequirement?
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        return requirement
    }

    /// Strict validity of every architecture and nested binary, against that requirement.
    static func checkSignature(_ app: URL, team: String) throws {
        guard let requirement = requirement(team: team) else { throw Failure.noTeam }
        guard let code = staticCode(app) else { throw Failure.signature("It is not signed code.") }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw Failure.signature(SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status).")
        }
    }

    private static func staticCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        return code
    }

    private static func teamID(_ code: SecStaticCode) -> String? {
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func runningTeam() -> String? {
        var me: SecCode?
        var code: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code else { return nil }
        return teamID(code)
    }

    // MARK: Install and relaunch

    static func offerText(running: String, agents: Int = 0) -> String {
        let warn = agents > 0 ? "\(agents) agent\(agents == 1 ? " is" : "s are") running and will be interrupted. " : ""
        return warn + "You have \(running). The download is checked against the release's SHA-256 and this copy's "
            + "Developer ID team. Notarization is not checked."
    }

    static func swap(_ new: URL, into target: URL, aside: URL, move: (URL, URL) throws -> Void) throws {
        do { try move(target, aside) } catch { throw Failure.install(error.localizedDescription) }
        do { try move(new, target) } catch {
            do { try move(aside, target) } catch { throw Failure.stranded(aside.path) }
            throw Failure.install(error.localizedDescription)
        }
    }

    /// `/bin/sh` arguments: wait for `pid` to exit, then open `path`. The script is constant.
    static func relaunchArguments(pid: Int32, path: String) -> [String] {
        ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#,
         "bratty-relaunch", String(pid), path]
    }

    /// Fetches one URL into a temporary file, vetting every redirect and capping the size.
    final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let maxBytes: Int
        private let vet: (URL) -> Bool
        private let progress: Progress
        private var done: CheckedContinuation<(URL, Int), Error>?
        private var file: URL?
        private var failure: Failure?

        init(maxBytes: Int, vet: @escaping (URL) -> Bool, progress: @escaping Progress) {
            (self.maxBytes, self.vet, self.progress) = (maxBytes, vet, progress)
        }

        func run(_ request: URLRequest) async throws -> (URL, Int) {
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task = session.downloadTask(with: request)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { done = $0; task.resume() }
            } onCancel: { task.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let url = request.url, vet(url) { return completionHandler(request) }
            failure = .refusedURL(request.url?.host ?? "?")
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
            if max(written, expected) > maxBytes {
                failure = .tooLarge
                downloadTask.cancel()
            } else if expected > 0 {
                progress(Double(written) / Double(expected))
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-update-\(UUID().uuidString)")
            if (try? FileManager.default.moveItem(at: location, to: out)) != nil { file = out }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if let failure = failure ?? (error == nil && file == nil ? .network("Nothing was received.") : nil) {
                if let file { try? FileManager.default.removeItem(at: file) }
                done?.resume(throwing: failure)
            } else if let error {
                done?.resume(throwing: error)
            } else if let file {
                done?.resume(returning: (file, status))
            }
            done = nil
        }
    }
}

// MARK: - UI

extension BrattyController {
    private static var updating = false

    @objc func menuCheckForUpdates(_ sender: Any?) {
        guard !headless, !Self.updating else { return }
        Self.updating = true
        reopenWindow()
        Task { @MainActor in
            await checkForUpdates()
            Self.updating = false
        }
    }

    @MainActor
    private func checkForUpdates() async {
        let env = Updater.live()
        do {
            switch try await Updater.check(env) {
            case .upToDate(let version):
                _ = await updateAlert("Bratty is up to date", "Version \(version) is the newest release.", ["OK"])
            case .available(let release):
                try await offer(release, env)
            }
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            _ = await updateAlert("Update failed", error.localizedDescription, ["OK"])
        }
    }

    @MainActor
    private func offer(_ release: Updater.Release, _ env: Updater.Environment) async throws {
        var blocked: String?
        do { try Updater.preflight(env) } catch { blocked = error.localizedDescription }
        let running = model.workspaces.flatMap(\.panes).filter { $0.agent.state == .running }.count
        // The first button is the default: with agents running, a stray Return must not restart Bratty.
        let buttons = running > 0 && blocked == nil ? ["Later", "Install and Relaunch", "View Release"]
            : (blocked == nil ? ["Install and Relaunch"] : []) + ["View Release", "Later"]
        // Plain text: the notes are never rendered, and their links are not clickable.
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.string = String(release.notes.prefix(1500))
        }
        let pick = await updateAlert("Bratty \(release.version) is available",
                                     blocked ?? Updater.offerText(running: env.version, agents: running), buttons, accessory: scroll)
        switch buttons[pick] {
        case "View Release": NSWorkspace.shared.open(release.page)
        case "Install and Relaunch": try await installAndRelaunch(release, env)
        default: break
        }
    }

    @MainActor
    private func installAndRelaunch(_ release: Updater.Release, _ env: Updater.Environment) async throws {
        let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 300, height: 20))
        bar.isIndeterminate = false
        bar.maxValue = 1
        let sheet = NSAlert()
        sheet.messageText = "Downloading Bratty \(release.version)…"
        sheet.accessoryView = bar
        sheet.addButton(withTitle: "Cancel")
        let work = Task.detached {
            try await Updater.install(release, env) { p in DispatchQueue.main.async { bar.doubleValue = p } }
        }
        sheet.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { work.cancel() } }
        defer { window.endSheet(sheet.window, returnCode: .abort) }
        try await work.value

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = Updater.relaunchArguments(pid: getpid(), path: env.bundle.path)
        try helper.run()
        // After this task returns and the sheet is gone. `terminate` only returns if the quit was
        // cancelled: then nothing may relaunch Bratty at some later quit.
        DispatchQueue.main.async { [self] in
            NSApp.terminate(nil)
            helper.terminate()
            Task { @MainActor in
                _ = await updateAlert("Bratty \(release.version) is installed", "It starts the next time you open Bratty.", ["OK"])
            }
        }
    }

    /// A sheet; returns the index of the button.
    @MainActor
    private func updateAlert(_ title: String, _ info: String, _ buttons: [String], accessory: NSView? = nil) async -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.accessoryView = accessory
        for b in buttons { alert.addButton(withTitle: b) }
        let response = await alert.beginSheetModal(for: window)
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
