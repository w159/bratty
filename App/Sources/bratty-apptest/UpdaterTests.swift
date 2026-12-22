import CryptoKit
import Foundation
@testable import BrattyUI

// `bratty-apptest --updater`: "Check for Updates…" with a fake fetch, signature and team reader over
// real temp directories and `ditto`. Nothing here touches the network.

private let fm = FileManager.default

private func tmp(_ root: URL, _ name: String = UUID().uuidString) -> URL {
    let u = root.appendingPathComponent(name)
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// A minimal `name` bundle in `dir`.
@discardableResult
private func makeApp(_ dir: URL, _ name: String = "Bratty.app", version: String, id: String = "io.github.w159.bratty") -> URL {
    let app = dir.appendingPathComponent(name)
    try! fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    let plist = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: app.appendingPathComponent("Contents/Info.plist"))
    return app
}

private func zip(_ source: URL, to out: URL, keepParent: Bool) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-c", "-k"] + (keepParent ? ["--keepParent"] : []) + [source.path, out.path]
    try! p.run()
    p.waitUntilExit()
}

private func json(tag: String, draft: Bool = false, prerelease: Bool = false, assets: [String]) -> Data {
    let list = assets.map { ["name": $0, "browser_download_url": "https://github.com/w159/bratty/releases/download/\(tag)/\($0)"] }
    return try! JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": draft, "prerelease": prerelease, "body": "notes",
        "html_url": "https://github.com/w159/bratty/releases/tag/\(tag)", "assets": list,
    ] as [String: Any])
}

private func allAssets(_ v: String) -> [String] {
    ["bratty-arm64.dmg", "bratty-\(v)-arm64.dmg", "bratty-\(v)-arm64.zip", "bratty-\(v)-arm64.sha256.txt"]
}

private final class Log: @unchecked Sendable { var urls: [String] = [] }

/// A release of 0.3.1 whose zip is `payload`, offered to a running 0.3.0 in `root`.
private func world(_ root: URL, payload: URL, sha: String? = nil, log: Log = Log()) -> Updater.Environment {
    let dir = tmp(root)
    let installed = makeApp(tmp(dir, "Applications"), version: "0.3.0")
    let digest = sha ?? SHA256.hash(data: try! Data(contentsOf: payload)).map { String(format: "%02x", $0) }.joined()
    let sums = "\(String(repeating: "0", count: 64))  bratty-0.3.1-arm64.dmg\n\(digest)  bratty-0.3.1-arm64.zip\n"
    return Updater.Environment(
        bundle: installed, bundleID: "io.github.w159.bratty", version: "0.3.0",
        fetch: { request, _, _ in
            let url = request.url!.absoluteString
            log.urls.append(url)
            let out = dir.appendingPathComponent(UUID().uuidString)
            if url.hasSuffix(".zip") { try fm.copyItem(at: payload, to: out) }
            else if url.hasSuffix(".txt") { try Data(sums.utf8).write(to: out) }
            else { try json(tag: "v0.3.1", assets: allAssets("0.3.1")).write(to: out) }
            return (out, 200)
        },
        checkSignature: { _, _ in },
        runningTeam: { "TEAM123456" },
        team: { _ in "TEAM123456" },
        makeWorkDirectory: { tmp(dir, "work") })
}

private func installedVersion(_ env: Updater.Environment) -> String {
    let d = NSDictionary(contentsOf: env.bundle.appendingPathComponent("Contents/Info.plist"))
    return d?["CFBundleShortVersionString"] as? String ?? "gone"
}

private func failure(_ body: () async throws -> Void) async -> Updater.Failure? {
    do { try await body(); return nil } catch { return error as? Updater.Failure }
}

@MainActor
func runUpdater() async -> Int32 {
    let r = Report()
    r.section = "updater"
    let root = fm.temporaryDirectory.appendingPathComponent("updater-\(getpid())")
    try? fm.removeItem(at: root)
    defer { try? fm.removeItem(at: root) }

    // Versions.
    let v = { Updater.Version($0) }
    r.check("0.3.0 < 0.3.1 < 0.10.0", v("0.3.0")! < v("0.3.1")! && v("0.3.1")! < v("0.10.0")!)
    r.check("a v prefix is the same version", v("v0.3.1") != nil && v("v0.3.1") == v("0.3.1"))
    for bad in ["", "v", "1.2", "1.2.3.4", "v1.2.x", "1..3", "-1.0.0", "v1.2.3-rc1", "+1.2.3", "latest"] {
        r.check("malformed tag \"\(bad)\" is rejected", v(bad) == nil)
    }

    // Request and JSON.
    let request = Updater.latestRequest()
    r.check("the request is the fork's latest release",
            request.url?.absoluteString == "https://api.github.com/repos/w159/bratty/releases/latest",
            request.url?.absoluteString ?? "nil")
    r.check("headers, timeout and no token",
            request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json"
                && request.value(forHTTPHeaderField: "User-Agent") == "bratty-updater"
                && request.value(forHTTPHeaderField: "Authorization") == nil && request.timeoutInterval == 15)
    let parsed = try? Updater.parse(json(tag: "v0.3.1", assets: allAssets("0.3.1")))
    r.check("the zip and the sha256 assets are picked",
            parsed?.zip?.lastPathComponent == "bratty-0.3.1-arm64.zip"
                && parsed?.sums?.lastPathComponent == "bratty-0.3.1-arm64.sha256.txt")
    for (label, data) in [("draft", json(tag: "v0.3.1", draft: true, assets: allAssets("0.3.1"))),
                          ("prerelease", json(tag: "v0.3.1", prerelease: true, assets: allAssets("0.3.1")))] {
        r.check("a \(label) is ignored", await failure { _ = try Updater.parse(data) } == .noReleases)
    }
    let noZip = try! Updater.parse(json(tag: "v0.3.1", assets: ["bratty-arm64.dmg", "bratty-0.3.0-arm64.zip"]))
    let empty = tmp(root).appendingPathComponent("none")
    try! Data().write(to: empty)
    let noZipError = await failure { try await Updater.install(noZip, world(root, payload: empty)) }
    r.check("a release without the zip says so",
            noZipError == .noAsset("bratty-0.3.1-arm64.zip")
                && noZipError?.errorDescription?.contains("bratty-0.3.1-arm64.zip") == true)

    // Outcomes of the check.
    let release = parsed ?? noZip
    var env = world(root, payload: empty)
    r.check("a newer release is offered", (try? await Updater.check(env)) == .available(release))
    env.architecture = "arm64"
    r.check("arm64 proceeds", (try? await Updater.check(env)) == .available(release))
    env.architecture = "x86_64"
    r.check("x86_64 refuses to check", await failure { _ = try await Updater.check(env) } == .unsupportedArchitecture)
    r.check("x86_64 refuses to install",
            await failure { try await Updater.install(release, env) } == .unsupportedArchitecture)
    env.architecture = "arm64"
    env.version = "0.3.1"
    r.check("the same release is up to date", (try? await Updater.check(env)) == .upToDate("0.3.1"))
    for (status, expected) in [(404, Updater.Failure.noReleases), (403, .rateLimited), (429, .rateLimited)] {
        env.fetch = { _, _, _ in (tmp(root).appendingPathComponent("no-body"), status) }
        r.check("HTTP \(status) has its own message", await failure { _ = try await Updater.check(env) } == expected)
    }
    env.fetch = { _, _, _ in throw URLError(.notConnectedToInternet) }
    let offline = await failure { _ = try await Updater.check(env) }
    if case .network = offline { r.check("offline is a plain message", true) }
    else { r.check("offline is a plain message", false, "\(String(describing: offline))") }

    // URL vetting.
    for good in ["https://github.com/a", "https://objects.githubusercontent.com/a",
                 "https://release-assets.githubusercontent.com/a?sig=1"] {
        r.check("allowed: \(good)", Updater.allowed(URL(string: good)!))
    }
    for bad in ["http://github.com/a", "https://evil.test/a", "https://github.com.evil.test/a",
                "https://github.com@evil.test/", "https://user@github.com/a", "https://github.com:8443/a",
                "https://api.github.com/a", "file:///etc/passwd"] {
        r.check("refused: \(bad)", !Updater.allowed(URL(string: bad)!))
    }
    let guardian = Updater.Transfer(maxBytes: 10, vet: Updater.allowed, progress: { _ in })
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: URL(string: "https://github.com/a")!) // never resumed
    let response = HTTPURLResponse(url: URL(string: "https://github.com/a")!, statusCode: 302,
                                   httpVersion: nil, headerFields: nil)!
    for (to, follows) in [("https://release-assets.githubusercontent.com/x", true), ("https://evil.test/x", false),
                          ("http://github.com/x", false)] {
        var next: URLRequest?
        guardian.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: URL(string: to)!)) { next = $0 }
        r.check("redirect to \(to) \(follows ? "is followed" : "is refused")", (next != nil) == follows)
    }
    session.invalidateAndCancel()
    var evilAsset = release
    evilAsset.zip = URL(string: "https://evil.test/bratty-0.3.1-arm64.zip")
    let evilLog = Log()
    let evilEnv = world(root, payload: empty, log: evilLog)
    let evilError = await failure { try await Updater.install(evilAsset, evilEnv) }
    r.check("an asset on another host is never requested",
            evilError == .refusedURL("evil.test") && !evilLog.urls.contains { $0.contains("evil") })

    // Verification.
    let payloads = tmp(root)
    func payload(_ name: String, version: String = "0.3.1", id: String = "io.github.w159.bratty", app: String = "Bratty.app") -> URL {
        let out = payloads.appendingPathComponent("\(name).zip")
        zip(makeApp(tmp(payloads), app, version: version, id: id), to: out, keepParent: true)
        return out
    }
    let good = payload("good")
    func refuses(_ label: String, _ expected: (Updater.Failure) -> Bool, _ env: Updater.Environment) async {
        let got = await failure { try await Updater.install(release, env) }
        let work = env.bundle.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("work")
        r.check(label, got.map(expected) == true && installedVersion(env) == "0.3.0" && !fm.fileExists(atPath: work.path),
                "\(String(describing: got))")
    }
    await refuses("a SHA-256 mismatch refuses", { $0 == .checksum }, world(root, payload: good, sha: String(repeating: "a", count: 64)))
    let two = tmp(payloads)
    makeApp(two, version: "0.3.1")
    try! Data().write(to: two.appendingPathComponent("extra"))
    zip(two, to: payloads.appendingPathComponent("two.zip"), keepParent: false)
    await refuses("two top-level items refuse", { $0 == .contents }, world(root, payload: payloads.appendingPathComponent("two.zip")))
    await refuses("a different app name refuses", { $0 == .contents }, world(root, payload: payload("name", app: "other.app")))
    var bad = world(root, payload: good)
    bad.checkSignature = { _, _ in throw Updater.Failure.signature("broken") }
    await refuses("an invalid signature refuses", { $0 == .signature("broken") }, bad)
    await refuses("another bundle id refuses", { $0 == .bundleID("dev.evil") },
                  world(root, payload: payload("id", id: "dev.evil")))
    bad = world(root, payload: good)
    bad.team = { _ in "OTHER00000" }
    await refuses("another Team ID refuses", { $0 == .team }, bad)
    await refuses("the same version refuses", { $0 == .sameVersion }, world(root, payload: payload("same", version: "0.3.0")))
    await refuses("an older version refuses", { $0 == .olderVersion }, world(root, payload: payload("old", version: "0.2.9")))
    let messages: [Updater.Failure] = [.checksum, .contents, .signature("x"), .bundleID("x"), .team, .sameVersion, .olderVersion]
    r.check("each check has its own message", Set(messages.compactMap(\.errorDescription)).count == messages.count)

    // Preflight: nothing is downloaded.
    for (label, expected) in [("a running app without a Team ID", Updater.Failure.noTeam), ("an unwritable parent", .notWritable)] {
        let log = Log()
        var env = world(root, payload: good, log: log)
        if expected == .noTeam { env.runningTeam = { nil } }
        let parent = env.bundle.deletingLastPathComponent()
        if expected == .notWritable { try! fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path) }
        let got = await failure { try await Updater.install(release, env) }
        try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        r.check("\(label) refuses before any download", got == expected && log.urls.isEmpty, "\(String(describing: got))")
    }
    var moved = world(root, payload: good)
    moved.bundle = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/Bratty.app")
    r.check("a translocated app is told to move", await failure { try Updater.preflight(moved) } == .translocated)

    // The real signature and Team ID code, offline: nothing below is a seam.
    func isSignatureFailure(_ e: Updater.Failure?) -> Bool { if case .signature? = e { true } else { false } }
    let fake = "ABCDE12345"
    r.check("the Developer ID requirement for a team compiles", Updater.requirement(team: fake) != nil)
    let apple = await failure { try Updater.checkSignature(URL(fileURLWithPath: "/bin/ls"), team: fake) }
    r.check("a signed Apple binary fails another team's requirement", isSignatureFailure(apple), "\(String(describing: apple))")
    let unsigned = makeApp(tmp(root), version: "0.3.1")
    let macOS = tmp(unsigned.appendingPathComponent("Contents"), "MacOS")
    try! Data("#!/bin/sh\n".utf8).write(to: macOS.appendingPathComponent("bratty"))
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: macOS.appendingPathComponent("bratty").path)
    let unsignedError = await failure { try Updater.checkSignature(unsigned, team: fake) }
    r.check("an unsigned bundle fails validity", isSignatureFailure(unsignedError), "\(String(describing: unsignedError))")
    for malformed in ["A\" or anchor apple", "", "abcde12345", "ABCDE1234", "ABCDE12345\n"] {
        let log = Log()
        var env = world(root, payload: good, log: log)
        env.runningTeam = { malformed }
        env.team = { _ in malformed }
        let got = await failure { try await Updater.install(release, env) }
        r.check("Team ID \(malformed.debugDescription) is refused before any requirement or download",
                Updater.requirement(team: malformed) == nil && got == .noTeam && log.urls.isEmpty, "\(String(describing: got))")
    }
    let live = Updater.live()
    r.check("the ad-hoc test binary has no running Team ID", live.runningTeam() == nil, live.runningTeam() ?? "nil")
    r.check("an Apple platform binary has no Team ID", live.team(URL(fileURLWithPath: "/bin/ls")) == nil)
    r.check("the offer says what is checked and that notarization is not",
            Updater.offerText(running: "0.3.0").contains("Notarization is not checked"))
    let offer0 = Updater.offerText(running: "0.3.0", agents: 0)
    let offer1 = Updater.offerText(running: "0.3.0", agents: 1)
    let offer3 = Updater.offerText(running: "0.3.0", agents: 3)
    r.check("the offer names running agents: none with 0, singular with 1, plural with 3",
            !offer0.contains("running and will be interrupted") && offer0 == Updater.offerText(running: "0.3.0")
                && offer1.hasPrefix("1 agent is running and will be interrupted. ")
                && offer3.hasPrefix("3 agents are running and will be interrupted. ")
                && offer3.hasSuffix("Notarization is not checked."), "\(offer1) | \(offer3)")

    // Swap and the whole install.
    let ok = world(root, payload: good)
    let installError = await failure { try await Updater.install(release, ok) }
    r.check("a good update replaces the bundle and removes the temp files",
            installError == nil && installedVersion(ok) == "0.3.1"
                && !fm.fileExists(atPath: ok.bundle.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("work").path),
            "\(String(describing: installError)) \(installedVersion(ok))")
    var broken = world(root, payload: good)
    var moves = 0
    broken.move = { from, to in
        moves += 1
        if moves == 2 { throw CocoaError(.fileWriteUnknown) }
        try fm.moveItem(at: from, to: to)
    }
    let swapError = await failure { try await Updater.install(release, broken) }
    if case .install = swapError { r.check("a failed second move restores the old app", installedVersion(broken) == "0.3.0") }
    else { r.check("a failed second move restores the old app", false, "\(String(describing: swapError))") }

    // Relaunch.
    let nasty = "/Applications/a \"b\"; $(x)/Bratty.app"
    let a = Updater.relaunchArguments(pid: 41, path: nasty)
    let b = Updater.relaunchArguments(pid: 7, path: "/y")
    r.check("relaunch: constant script, pid and path as their own arguments",
            a.count == 5 && a[0] == "-c" && a[1] == b[1] && a[3] == "41" && a[4] == nasty
                && a[1].contains("\"$1\"") && a[1].contains("\"$2\""))

    // The source names one repository.
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("BrattyUI/Updater.swift")
    let text = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
    let repos = text.matches(of: #/[A-Za-z0-9_-]+/(?:bratty|cmux)\b/#).map { String($0.output) }
    r.check("Updater.swift names only w159/bratty", !repos.isEmpty && repos.allSatisfy { $0 == "w159/bratty" },
            repos.joined(separator: ","))

    print("\(r.passed)/\(r.passed + r.failed) passed")
    return r.failed == 0 ? 0 : 1
}
